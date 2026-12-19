-- ============================================================================
-- Executive Direct Purchase Overhaul:
-- 1. Harden fifo_trigger_purchase_insert() for 100% discount & 0 DA bonus items.
-- 2. Add get_purchase_bootstrap() single-round-trip RPC (all suppliers w/ wilaya,
--    all active products w/ stock & FIFO avg cost, all open cash registers).
-- 3. Add process_purchase_transaction() ACID RPC locking profiles -> products ->
--    cash_registers in deterministic order, checking sufficient register funds
--    and non-negative amounts, inserting purchase + items + prorated FIFO batches
--    + cash outflow + optional selling-price updates in one transaction.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fifo_trigger_purchase_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_tx RECORD;
    v_line_total NUMERIC(15,2);
    v_gross_items_total NUMERIC(15,2);
    v_header_ratio NUMERIC := 1;
    v_real_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
BEGIN
    SELECT category, discount, total_amount, created_at
    INTO v_tx
    FROM public.transactions
    WHERE id = NEW.transaction_id
    LIMIT 1;

    IF v_tx.category IS NULL OR v_tx.category != 'purchase' THEN
        RETURN NEW;
    END IF;

    IF COALESCE(NEW.quantity, 0) <= 0 THEN
        RETURN NEW;
    END IF;

    -- Respect explicit 0 line total when unit_price is 0 or line discount is 100%
    IF NEW.total_price IS NOT NULL
       AND ROUND(NEW.total_price, 2) = 0
       AND (COALESCE(NEW.unit_price, 0) = 0 OR COALESCE(NEW.discount_percent, 0) >= 100) THEN
        v_line_total := 0;
    ELSE
        v_line_total := ROUND(COALESCE(NULLIF(NEW.total_price, 0), NEW.quantity * NEW.unit_price), 2);
    END IF;

    -- Prorate header-level purchase discount if present
    IF COALESCE(v_tx.discount, 0) > 0 AND COALESCE(v_tx.total_amount, 0) >= 0 THEN
        v_gross_items_total := v_tx.total_amount + v_tx.discount;
        IF v_gross_items_total > 0 THEN
            v_header_ratio := v_tx.total_amount / v_gross_items_total;
        END IF;
    END IF;

    v_real_cost := ROUND((v_line_total * v_header_ratio) / NEW.quantity, 4);
    v_remaining_to_stock := NEW.quantity;

    -- Absorb any prior negative deficit batches for this product in chronological order
    FOR v_neg_batch IN
        SELECT id, remaining_quantity
        FROM public.inventory_batches
        WHERE product_id = NEW.product_id
          AND remaining_quantity < 0
        ORDER BY batch_timestamp ASC, created_at ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining_to_stock <= 0;

        v_absorb_qty := LEAST(v_remaining_to_stock, ABS(v_neg_batch.remaining_quantity));

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_absorb_qty
        WHERE id = v_neg_batch.id;

        v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
    END LOOP;

    -- Record batch with original_quantity = purchased qty and remaining_quantity = unabsorbed remainder
    INSERT INTO public.inventory_batches (
        product_id, transaction_item_id, original_quantity, remaining_quantity,
        unit_cost, batch_timestamp
    ) VALUES (
        NEW.product_id,
        NEW.id,
        NEW.quantity,
        v_remaining_to_stock,
        v_real_cost,
        COALESCE(v_tx.created_at, NOW())
    );

    -- Preserve positive reference buying_price when logging 0 DA free bonus lots
    UPDATE public.products
    SET buying_price = CASE
        WHEN v_real_cost > 0 THEN ROUND(v_real_cost, 2)
        ELSE COALESCE(buying_price, 0)
    END
    WHERE id = NEW.product_id;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_purchase_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_suppliers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', p.name,
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'commune_id', p.commune_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'contact_name', p.contact_name,
            'rc', p.rc,
            'nif', p.nif
        )
        ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
    ), '[]'::jsonb)
    INTO v_suppliers
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    WHERE p.role = 'supplier';

    WITH batch_agg AS (
        SELECT
            ib.product_id,
            ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
            ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
        FROM public.inventory_batches ib
        GROUP BY ib.product_id
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', pr.id,
            'name', pr.name,
            'reference', pr.reference,
            'barcode', pr.barcode,
            'brand', pr.brand,
            'category_id', pr.category_id,
            'category_name', COALESCE(c.name, '-'),
            'pieces_per_carton', COALESCE(pr.pieces_per_carton, 1),
            'buying_price', ROUND(COALESCE(pr.buying_price, 0), 2),
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true),
            'fifo_avg_cost', CASE
                WHEN COALESCE(ba.fifo_qty, 0) > 0 THEN ROUND(ba.fifo_value / ba.fifo_qty, 2)
                ELSE ROUND(COALESCE(pr.buying_price, 0), 2)
            END
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
    ), '[]'::jsonb)
    INTO v_products
    FROM public.products pr
    LEFT JOIN public.categories c ON c.id = pr.category_id
    LEFT JOIN batch_agg ba ON ba.product_id = pr.id
    WHERE COALESCE(pr.is_active, true) = true;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open';

    RETURN jsonb_build_object(
        'suppliers', v_suppliers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap() TO service_role;

CREATE OR REPLACE FUNCTION public.process_purchase_transaction(
    p_supplier_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_purchase'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_actor_id UUID;
    v_tx_id UUID := gen_random_uuid();
    v_supplier RECORD;
    v_method TEXT;
    v_source TEXT;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
    v_update_prices BOOLEAN;
    v_retail_price NUMERIC(15,2);
    v_wholesale_price NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_debt_after NUMERIC(15,2);

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_locked_count INT := 0;
    v_expected_distinct INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role != 'admin' THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis pour enregistrer un achat.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_supplier_id IS NULL THEN
        RAISE EXCEPTION 'Fournisseur obligatoire pour enregistrer un achat.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier d''achat ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_purchase');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    -- Pre-validate item structures and accumulate server-side subtotal
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Article invalide dans le panier (product_id manquant).';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être supérieure à zéro.';
        END IF;

        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        IF v_unit_price < 0 THEN
            RAISE EXCEPTION 'Le prix d''achat unitaire ne peut pas être négatif.';
        END IF;

        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);

        IF COALESCE((v_item->>'update_selling_prices')::BOOLEAN, false) THEN
            IF (v_item ? 'retail_price') AND ROUND(COALESCE((v_item->>'retail_price')::NUMERIC, 0), 2) < 0 THEN
                RAISE EXCEPTION 'Le prix de vente détail ne peut pas être négatif.';
            END IF;
            IF (v_item ? 'wholesale_price') AND ROUND(COALESCE((v_item->>'wholesale_price')::NUMERIC, 0), 2) < 0 THEN
                RAISE EXCEPTION 'Le prix de vente gros ne peut pas être négatif.';
            END IF;
        END IF;

        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    v_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_discount < 0 OR v_discount > v_subtotal THEN
        RAISE EXCEPTION 'La remise globale (% DA) doit être comprise entre 0 et le sous-total (% DA).', v_discount, v_subtotal;
    END IF;

    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);
    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    -- Global Lock Hierarchy: 1. profiles -> 2. products -> 3. cash_registers
    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_supplier
    FROM public.profiles
    WHERE id = p_supplier_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fournisseur introuvable.';
    END IF;
    IF v_supplier.role != 'supplier' THEN
        RAISE EXCEPTION 'Le profil sélectionné n''est pas un fournisseur.';
    END IF;

    v_debt_before := v_supplier.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le total dû au fournisseur (% DA).', v_paid, v_remaining_debt;
    END IF;
    v_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);

    -- Lock referenced products in deterministic UUID order & confirm all exist
    SELECT COUNT(DISTINCT (el->>'product_id')::UUID)
    INTO v_expected_distinct
    FROM jsonb_array_elements(p_items) el;

    WITH locked AS (
        SELECT p.id
        FROM public.products p
        WHERE p.id IN (
            SELECT DISTINCT (el->>'product_id')::UUID
            FROM jsonb_array_elements(p_items) el
        )
        ORDER BY p.id ASC
        FOR UPDATE
    )
    SELECT COUNT(*) INTO v_locked_count FROM locked;

    IF v_locked_count != v_expected_distinct THEN
        RAISE EXCEPTION 'Un ou plusieurs produits du panier sont introuvables.';
    END IF;

    -- Lock target open cash register & enforce sufficient funds when cash outflow is required
    IF v_method IN ('Espèces', 'cash') AND v_paid > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
            INTO v_reg_closed, v_reg_status, v_reg_balance
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_cash_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour régler cet achat en espèces.';
            END IF;
        END IF;

        IF COALESCE(v_reg_balance, 0) < v_paid THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Montant demandé : % DA).', v_reg_balance, v_paid;
        END IF;
    END IF;

    -- Insert transaction header (fires trg_transactions_debt_update & trg_z_auto_cash_outflow_trigger)
    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, 'purchase', p_supplier_id, 'supplier',
        v_net_total, v_paid, v_debt_before, v_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    -- Insert line items (fires trg_fifo_purchase_insert_action per row) & optional selling prices
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference, price_per_unit, price_per_carton
        INTO v_prod
        FROM public.products
        WHERE id = v_prod_id;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        );

        v_update_prices := COALESCE((v_item->>'update_selling_prices')::BOOLEAN, false);
        IF v_update_prices THEN
            v_retail_price := ROUND(COALESCE((v_item->>'retail_price')::NUMERIC, COALESCE(v_prod.price_per_unit, 0)), 2);
            v_wholesale_price := ROUND(COALESCE((v_item->>'wholesale_price')::NUMERIC, COALESCE(v_prod.price_per_carton, 0)), 2);

            UPDATE public.products
            SET price_per_unit = v_retail_price,
                price_per_carton = v_wholesale_price,
                updated_at = NOW()
            WHERE id = v_prod_id;
        ELSE
            UPDATE public.products
            SET updated_at = NOW()
            WHERE id = v_prod_id;
        END IF;
    END LOOP;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', '#ACH-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8)),
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'debt_before', v_debt_before,
        'debt_after', v_debt_after,
        'items_count', jsonb_array_length(p_items)
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.process_purchase_transaction(uuid, jsonb, numeric, numeric, text, text, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.process_purchase_transaction(uuid, jsonb, numeric, numeric, text, text, uuid, text) TO service_role;
