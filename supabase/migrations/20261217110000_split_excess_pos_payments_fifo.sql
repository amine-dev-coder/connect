-- ============================================================================
-- Split Excess Checkout Payments via FIFO + Repair #FAC-DD63171F + Devis Source
--   1. Allow app.skip_cashbox_trigger on trg_auto_cash_inflow / outflow so
--      controlled ledger repairs never double-insert cash movements.
--   2. Add shared helper _allocate_excess_payment_fifo(...) used cleanly by
--      process_sale_transaction, process_purchase_transaction, and
--      convert_pre_order_atomic whenever amount_paid > net_total.
--   3. Extend get_sales_history_workspace source filter for 'Facture Proforma'.
--   4. Safe one-time data fix splitting 25,000.00 DA excess off #FAC-DD63171F
--      into a customer_payment allocated onto #FAC-10356595.
-- ============================================================================

-- 1. Trigger safety guard for controlled ledger migrations
CREATE OR REPLACE FUNCTION public.trg_auto_cash_inflow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    active_register_id uuid;
    v_amt NUMERIC(15,2);
    v_actor_id uuid;
    v_actor_role text;
BEGIN
    IF current_setting('app.skip_cashbox_trigger', true) = 'true' THEN
        RETURN NEW;
    END IF;

    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    v_actor_id := COALESCE(NEW.created_by, NEW.driver_id);

    IF NEW.payment_method IN ('Espèces', 'cash')
       AND v_amt > 0
       AND NEW.category IN ('sale', 'customer_payment', 'income')
       AND COALESCE(NEW.source, '') != 'return'
       AND COALESCE(NEW.is_cancelled, false) = false
    THEN
        IF NEW.cash_register_id IS NOT NULL THEN
            SELECT id INTO active_register_id
            FROM public.cash_registers
            WHERE id = NEW.cash_register_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            FOR UPDATE;
        END IF;

        IF active_register_id IS NULL THEN
            SELECT id INTO active_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF active_register_id IS NULL THEN
            SELECT role INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
            IF v_actor_role = 'admin' THEN
                SELECT id INTO active_register_id
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF active_register_id IS NULL THEN
            RAISE EXCEPTION 'Opération impossible : Aucune caisse ouverte n''a été trouvée. Veuillez ouvrir une caisse avant d''encaisser des espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, title, amount, is_inflow, type, category, order_id, timestamp, created_at
        ) VALUES (
            active_register_id, NEW.id, 'Encaissement (' || NEW.category || ')',
            v_amt, true, 'INFLOW', NEW.category, NEW.order_id, NOW(), NOW()
        );
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_auto_cash_outflow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    active_register RECORD;
    v_amt NUMERIC(15,2);
    v_actor_id uuid;
    v_actor_role text;
BEGIN
    IF current_setting('app.skip_cashbox_trigger', true) = 'true' THEN
        RETURN NEW;
    END IF;

    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    v_actor_id := COALESCE(NEW.created_by, NEW.driver_id);

    IF NEW.payment_method IN ('Espèces', 'cash')
       AND v_amt > 0
       AND NEW.category IN ('purchase', 'supplier_payment', 'refund')
       AND COALESCE(NEW.source, '') != 'return'
       AND COALESCE(NEW.is_cancelled, false) = false
    THEN
        IF NEW.cash_register_id IS NOT NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO active_register
            FROM public.cash_registers
            WHERE id = NEW.cash_register_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            FOR UPDATE;
        END IF;

        IF active_register.id IS NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO active_register
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF active_register.id IS NULL THEN
            SELECT role INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
            IF v_actor_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
                INTO active_register
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF active_register.id IS NULL THEN
            RAISE EXCEPTION 'Opération impossible : Aucune caisse ouverte trouvée pour effectuer cette sortie d''espèces. Veuillez ouvrir une caisse.';
        END IF;

        IF active_register.current_balance < v_amt THEN
            RAISE EXCEPTION 'Fonds insuffisants : La caisse ne contient pas assez d''espèces pour cette opération (Solde actuel: %, Montant demandé: %).', active_register.current_balance, v_amt;
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, title, amount, is_inflow, type, category, timestamp, created_at
        ) VALUES (
            active_register.id, NEW.id, 'Décaissement (' || NEW.category || ')',
            v_amt, false, 'OUTFLOW', NEW.category, NOW(), NOW()
        );
    END IF;

    RETURN NEW;
END;
$function$;


-- 2. Shared helper: allocate excess payment via FIFO across older unpaid invoices
--    Caller MUST already hold FOR UPDATE lock on p_party_id in profiles and cash register (if cash).
CREATE OR REPLACE FUNCTION public._allocate_excess_payment_fifo(
    p_party_id uuid,
    p_party_type text,
    p_excess_amount numeric,
    p_payment_method text,
    p_actor_id uuid,
    p_register_id uuid,
    p_origin_tx_id uuid,
    p_origin_doc_ref text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_excess NUMERIC(15,2) := ROUND(COALESCE(p_excess_amount, 0), 2);
    v_pay_tx_id UUID := gen_random_uuid();
    v_invoice_cat TEXT;
    v_pay_cat TEXT;
    v_cur_debt NUMERIC(15,2) := 0;
    v_new_debt NUMERIC(15,2) := 0;
    v_remaining NUMERIC(15,2);
    v_inv RECORD;
    v_alloc NUMERIC(15,2);
    v_new_paid NUMERIC(15,2);
    v_old_status TEXT;
    v_new_status TEXT;
BEGIN
    IF v_excess <= 0 OR p_party_id IS NULL THEN
        RETURN NULL;
    END IF;

    v_invoice_cat := CASE WHEN p_party_type = 'customer' THEN 'sale' ELSE 'purchase' END;
    v_pay_cat := CASE WHEN p_party_type = 'customer' THEN 'customer_payment' ELSE 'supplier_payment' END;

    SELECT ROUND(COALESCE(total_debt, 0), 2)
    INTO v_cur_debt
    FROM public.profiles
    WHERE id = p_party_id;

    v_cur_debt := COALESCE(v_cur_debt, 0);
    v_new_debt := ROUND(v_cur_debt - v_excess, 2);
    v_remaining := v_excess;

    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);

    FOR v_inv IN
        SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
        FROM public.transactions
        WHERE party_id = p_party_id
          AND category = v_invoice_cat
          AND COALESCE(is_cancelled, false) = false
          AND id <> p_origin_tx_id
          AND ROUND(COALESCE(amount_paid, 0), 2) < ROUND(COALESCE(total_amount, 0), 2)
        ORDER BY created_at ASC, id ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining <= 0;

        v_alloc := ROUND(LEAST(v_remaining, v_inv.total_amount - v_inv.amount_paid), 2);
        IF v_alloc <= 0 THEN
            CONTINUE;
        END IF;

        v_new_paid := ROUND(v_inv.amount_paid + v_alloc, 2);
        v_old_status := CASE WHEN v_inv.amount_paid = 0 THEN 'Non payée' ELSE 'Partiellement payée' END;
        v_new_status := CASE WHEN v_new_paid >= v_inv.total_amount THEN 'Payée' ELSE 'Partiellement payée' END;

        UPDATE public.transactions
        SET amount_paid = v_new_paid
        WHERE id = v_inv.id;

        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason, metadata
        ) VALUES (
            v_inv.id,
            p_actor_id,
            'FIFO_ALLOCATION',
            v_old_status,
            v_new_status,
            'Allocation FIFO excédent (' || p_origin_doc_ref || ')',
            json_build_object(
                'payment_id', v_pay_tx_id,
                'origin_tx_id', p_origin_tx_id,
                'allocated_amount', v_alloc,
                'previous_paid', v_inv.amount_paid,
                'new_paid', v_new_paid
            )
        );

        v_remaining := ROUND(v_remaining - v_alloc, 2);
    END LOOP;

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    -- parent_transaction_id stays NULL so FIFO cancellation & origin invoice
    -- cancellation remain cleanly decoupled; origin reference is preserved in notes & logs.
    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, cash_register_id,
        parent_transaction_id, source, notes, payment_method, created_at
    ) VALUES (
        v_pay_tx_id, v_pay_cat, p_party_id, p_party_type,
        v_excess, v_excess, v_cur_debt, v_new_debt,
        p_actor_id, p_actor_id, p_register_id,
        NULL, 'manual_payment',
        'Règlement excédent lors de ' || p_origin_doc_ref || ' (imputation FIFO)',
        p_payment_method, NOW() + INTERVAL '1 millisecond'
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    RETURN v_pay_tx_id;
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE;
END;
$function$;


-- 3A. process_sale_transaction: cap invoice amount_paid at net_total & FIFO-allocate excess
CREATE OR REPLACE FUNCTION public.process_sale_transaction(
    p_customer_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_sale'::text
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
    v_doc_ref TEXT;
    v_customer RECORD;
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
    v_item_cogs NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;
    v_total_cogs NUMERIC(15,2) := 0;

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_customer_id IS NULL THEN
        RAISE EXCEPTION 'Client obligatoire pour enregistrer une vente.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_sale');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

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
            RAISE EXCEPTION 'Le prix unitaire ne peut pas être négatif.';
        END IF;

        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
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

    -- Lock hierarchy: 1. profiles -> 2. products -> 3. cash_registers
    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_customer
    FROM public.profiles
    WHERE id = p_customer_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Client introuvable.';
    END IF;
    IF v_customer.role != 'customer' THEN
        RAISE EXCEPTION 'Le profil sélectionné n''est pas un client.';
    END IF;

    v_debt_before := v_customer.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_doc_ref := '#FAC-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8));

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT (el->>'product_id')::UUID
        FROM jsonb_array_elements(p_items) el
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    IF v_method IN ('Espèces', 'cash') AND v_paid > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id INTO v_cash_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL THEN
                SELECT id INTO v_cash_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour encaisser les espèces.';
            END IF;
        END IF;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, 'sale', p_customer_id, 'customer',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference INTO v_prod FROM public.products WHERE id = v_prod_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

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
        )
        RETURNING COALESCE(fifo_actual_cogs, 0) INTO v_item_cogs;

        v_total_cogs := ROUND(v_total_cogs + COALESCE(v_item_cogs, 0), 2);
    END LOOP;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            p_customer_id, 'customer', v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_ref,
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'total_fifo_cogs', v_total_cogs,
        'estimated_margin', ROUND(v_net_total - v_total_cogs, 2)
    );
END;
$function$;


-- 3B. process_purchase_transaction: cap invoice amount_paid at net_total & FIFO-allocate excess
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
    v_doc_ref TEXT;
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
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_expected_distinct INT := 0;
    v_locked_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_supplier_id IS NULL THEN
        RAISE EXCEPTION 'Fournisseur obligatoire pour enregistrer un achat.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_purchase');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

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

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_doc_ref := '#ACH-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8));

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

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, 'purchase', p_supplier_id, 'supplier',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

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

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            p_supplier_id, 'supplier', v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_ref,
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'items_count', jsonb_array_length(p_items)
    );
END;
$function$;


-- 3C. convert_pre_order_atomic: cap converted invoice amount_paid at net_total & FIFO-allocate excess
CREATE OR REPLACE FUNCTION public.convert_pre_order_atomic(
    p_pre_order_id uuid,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_allow_refused_or_cancelled boolean DEFAULT false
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
    v_po RECORD;
    v_party RECORD;
    v_expected_role TEXT;
    v_tx_category TEXT;
    v_doc_prefix TEXT;
    v_tx_prefix TEXT;
    v_tx_id UUID := gen_random_uuid();
    v_tx_doc_ref TEXT;

    v_item RECORD;
    v_prod RECORD;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_method TEXT;
    v_final_notes TEXT;

    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_reg_driver UUID;
    v_items_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_pre_order_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant document requis.';
    END IF;

    SELECT * INTO v_po
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Document introuvable.';
    END IF;

    IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
        IF NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'SELECT') THEN
            RAISE EXCEPTION 'Accès refusé : vous n''êtes pas autorisé à convertir ce document.';
        END IF;
    END IF;

    IF v_po.type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Ce module ne convertit que des Factures Proforma ou Bons de Commande (reçu: %).', v_po.type;
    END IF;

    IF v_po.status = 'Converti' OR v_po.converted_transaction_id IS NOT NULL THEN
        RAISE EXCEPTION 'Ce document a déjà été converti.';
    END IF;

    IF v_po.status IN ('Refusé', 'Annulé') AND NOT COALESCE(p_allow_refused_or_cancelled, false) THEN
        RAISE EXCEPTION 'Document au statut "%" : confirmation explicite requise avant conversion.', v_po.status;
    END IF;

    v_expected_role := CASE WHEN v_po.type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_tx_category := CASE WHEN v_po.type = 'devis' THEN 'sale' ELSE 'purchase' END;
    v_doc_prefix := CASE WHEN v_po.type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_po.type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party
    FROM public.profiles
    WHERE id = v_po.party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT poi.product_id
        FROM public.pre_order_items poi
        WHERE poi.pre_order_id = p_pre_order_id
          AND poi.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        v_items_count := v_items_count + 1;
        IF v_item.product_id IS NULL THEN
            RAISE EXCEPTION 'Ligne "%" sans produit lié : impossible de convertir.', COALESCE(v_item.product_name, '');
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'Quantité invalide pour "%".', COALESCE(v_item.product_name, '');
        END IF;

        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    IF v_items_count = 0 THEN
        RAISE EXCEPTION 'Impossible de convertir un document vide (aucun article).';
    END IF;

    v_discount := ROUND(GREATEST(0, LEAST(COALESCE(v_po.discount, 0), v_subtotal)), 2);
    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);

    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    v_debt_before := v_party.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_tx_doc_ref := v_tx_prefix || UPPER(LEFT(REPLACE(v_tx_id::text, '-', ''), 8));

    v_method := CASE
        WHEN v_paid <= 0 THEN COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Non spécifié')
        ELSE COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces')
    END;

    IF v_paid > 0 AND v_method IN ('Espèces', 'cash') THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2), driver_id
            INTO v_reg_closed, v_reg_status, v_reg_balance, v_reg_driver
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_driver IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut encaisser ou décaisser que sur sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            IF v_caller_role = 'driver' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse livreur ouverte trouvée. Veuillez ouvrir votre caisse pour régler/encaisser en espèces (ou saisissez 0 DA pour un règlement à crédit).';
                END IF;
            ELSE
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse Admin ouverte trouvée pour régler/encaisser en espèces.';
                END IF;
            END IF;
        END IF;

        IF v_tx_category = 'purchase' AND COALESCE(v_reg_balance, 0) < v_paid THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Montant demandé : % DA).', v_reg_balance, v_paid;
        END IF;
    END IF;

    v_final_notes := CONCAT_WS(
        E'\n',
        'Converti depuis ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        NULLIF(BTRIM(COALESCE(p_notes, '')), ''),
        NULLIF(BTRIM(COALESCE(v_po.notes, '')), '')
    );

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, v_tx_category, v_po.party_id, v_expected_role,
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_po.type, v_final_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_item.product_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_item.product_id;
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod.id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        );
    END LOOP;

    UPDATE public.pre_orders
    SET status = 'Converti',
        converted_transaction_id = v_tx_id,
        total_amount = v_net_total,
        discount = v_discount
    WHERE id = p_pre_order_id;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            v_po.party_id, v_expected_role, v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_tx_doc_ref
        );
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_tx_id,
        p_pre_order_id,
        v_actor_id,
        CASE WHEN v_po.type = 'devis' THEN 'CONVERTED_TO_SALE' ELSE 'CONVERTED_TO_PURCHASE' END,
        v_po.status,
        'Converti',
        'Conversion atomique ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        jsonb_build_object(
            'tx_category', v_tx_category,
            'total_amount', v_net_total,
            'discount', v_discount,
            'amount_paid', v_paid,
            'invoice_amount_paid', v_invoice_paid,
            'excess_fifo_paid', v_excess_paid,
            'excess_payment_id', v_excess_tx_id,
            'payment_method', v_method,
            'register_id', v_cash_register_id
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_prefix || UPPER(LEFT(REPLACE(p_pre_order_id::text, '-', ''), 8)),
        'tx_doc_ref', v_tx_doc_ref,
        'category', v_tx_category,
        'total_amount', v_net_total,
        'discount', v_discount,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after
    );
END;
$function$;


-- 4. Update get_sales_history_workspace to match source = 'Facture Proforma' ('devis')
CREATE OR REPLACE FUNCTION public.get_sales_history_workspace(
    p_category text DEFAULT 'sale'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_driver_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_drivers JSONB := '[]'::jsonb;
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

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'sale')) IN ('sale', 'sale_return', 'customer_payment')
            THEN LOWER(p_category)
        ELSE 'sale'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            t.source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            CASE
                WHEN t.parent_transaction_id IS NOT NULL AND t.category = 'customer_payment'
                    THEN '#FAC-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                WHEN t.parent_transaction_id IS NOT NULL
                    THEN '#AVR-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS parent_doc_ref,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'sale_return' THEN 'Validé'
                WHEN t.category = 'customer_payment' THEN 'Encaissé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (p_driver_id IS NULL OR t.driver_id = p_driver_id)
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Vente Bureau (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_sale')
              OR (v_source = 'Vente Directe Mobile' AND LOWER(COALESCE(t.source, '')) = 'direct_sale')
              OR (v_source = 'Commande Mobile' AND LOWER(COALESCE(t.source, '')) IN ('order', 'mobile_order'))
              OR (v_source = 'Facture Proforma' AND LOWER(COALESCE(t.source, '')) = 'devis')
              OR (v_source IN ('Encaissement Manuel', 'FIFO (Automatique)') AND LOWER(COALESCE(t.source, '')) = 'manual_payment')
              OR (v_source IN ('Paiement Exclusif (PE)', 'Exclusif (PE)') AND LOWER(COALESCE(t.source, '')) = 'exclusive_payment')
              OR (v_source = 'Avoir / Retour' AND (LOWER(COALESCE(t.source, '')) LIKE '%avoir%' OR LOWER(COALESCE(t.source, '')) LIKE '%return%'))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#FAC-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AV-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AVR-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAI-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR (t.parent_transaction_id IS NOT NULL AND ('#FAC-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))) ILIKE '%' || v_search || '%')
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'net_ca', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0)
                          - COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'sales_collected_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'sales_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND NOT is_cancelled),
                'cancelled_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND is_cancelled),
                'cancelled_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'parent_doc_ref', p.parent_doc_ref,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'fifo_actual_cogs', ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2),
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', dr.id, 'name', COALESCE(dr.name, dr.email, 'Livreur'))
        ORDER BY COALESCE(dr.name, dr.email)
    ), '[]'::jsonb)
    INTO v_drivers
    FROM public.profiles dr
    WHERE dr.role IN ('driver', 'admin')
      AND (
          dr.role = 'driver'
          OR EXISTS (
              SELECT 1 FROM public.transactions t_d
              WHERE t_d.driver_id = dr.id
                AND t_d.category IN ('sale', 'sale_return', 'customer_payment')
          )
      );

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'drivers', v_drivers
    );
END;
$function$;


-- 5. Safe one-time data repair on #FAC-DD63171F (25,000.00 DA excess -> #FAC-10356595)
DO $$
DECLARE
    v_dd RECORD;
    v_old RECORD;
    v_excess_tx_id UUID := gen_random_uuid();
    v_alloc NUMERIC(15,2) := 0;
BEGIN
    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);
    PERFORM set_config('app.skip_cashbox_trigger', 'true', true);

    SELECT * INTO v_dd
    FROM public.transactions
    WHERE id = 'dd63171f-d7c7-4b2d-9ae8-e0ea6622a60f'
    FOR UPDATE;

    IF FOUND
       AND COALESCE(v_dd.is_cancelled, false) = false
       AND ROUND(COALESCE(v_dd.total_amount, 0), 2) = 7000.00
       AND ROUND(COALESCE(v_dd.amount_paid, 0), 2) = 32000.00 THEN

        UPDATE public.transactions
        SET amount_paid = 7000.00,
            debt_after = 25500.00
        WHERE id = v_dd.id;

        SELECT * INTO v_old
        FROM public.transactions
        WHERE id = '10356595-b43f-4d0c-aa73-b5d444a36479'
        FOR UPDATE;

        IF FOUND AND COALESCE(v_old.is_cancelled, false) = false THEN
            v_alloc := ROUND(LEAST(25000.00, GREATEST(0, v_old.total_amount - COALESCE(v_old.amount_paid, 0))), 2);
            IF v_alloc > 0 THEN
                UPDATE public.transactions
                SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_alloc, 2)
                WHERE id = v_old.id;
            END IF;
        END IF;

        INSERT INTO public.transactions (
            id, category, party_id, party_type,
            total_amount, amount_paid, debt_before, debt_after,
            created_by, driver_id, cash_register_id,
            parent_transaction_id, source, notes, payment_method, created_at
        ) VALUES (
            v_excess_tx_id,
            'customer_payment',
            v_dd.party_id,
            COALESCE(v_dd.party_type, 'customer'),
            25000.00,
            25000.00,
            25500.00,
            500.00,
            v_dd.created_by,
            v_dd.driver_id,
            '7decc764-09b1-4353-90de-9a7b218a7f83',
            NULL,
            'manual_payment',
            'Régularisation excédent caisse #FAC-DD63171F imputé FIFO sur #FAC-10356595',
            COALESCE(v_dd.payment_method, 'Espèces'),
            v_dd.created_at + INTERVAL '1 millisecond'
        );

        IF v_alloc > 0 THEN
            INSERT INTO public.transaction_logs (
                transaction_id, user_id, action_type, old_status, new_status, reason, metadata
            ) VALUES (
                v_old.id,
                COALESCE(v_dd.created_by, v_dd.driver_id),
                'FIFO_ALLOCATION',
                'Non payée',
                CASE WHEN ROUND(COALESCE(v_old.amount_paid, 0) + v_alloc, 2) >= v_old.total_amount THEN 'Payée' ELSE 'Partiellement payée' END,
                'Régularisation excédent caisse #FAC-DD63171F',
                json_build_object(
                    'payment_id', v_excess_tx_id,
                    'origin_tx_id', v_dd.id,
                    'allocated_amount', v_alloc,
                    'previous_paid', COALESCE(v_old.amount_paid, 0),
                    'new_paid', ROUND(COALESCE(v_old.amount_paid, 0) + v_alloc, 2)
                )
            );
        END IF;
    END IF;

    PERFORM set_config('app.skip_cashbox_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_cashbox_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RAISE;
END $$;
