-- Bottleneck #2 (Concurrency Lock Timeouts) & Bottleneck #3 (Bootstrap Delta Sync)
-- 1. Add SET LOCAL lock_timeout = '4s' inside high-contention write RPCs so lock queues fail fast with SQLSTATE 55P03.
-- 2. Re-raise SQLSTATE 55P03 (alongside 42501) inside process_payment_allocation after resetting session GUCs.
-- 3. Add optional p_since timestamptz delta mode to get_pos_bootstrap & get_purchase_bootstrap.

-- ============================================================
-- A. Write RPCs: SET LOCAL lock_timeout = '4s'
-- ============================================================

CREATE OR REPLACE FUNCTION public.create_customer_order(
    p_items jsonb,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_is_active BOOLEAN := false;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing public.orders%ROWTYPE;
    v_order_id UUID := gen_random_uuid();
    v_created_at TIMESTAMPTZ := NOW();
    v_normalized_items JSONB := '[]'::jsonb;
    v_total_amount NUMERIC(15,2) := 0;
    v_raw_item RECORD;
    v_prod RECORD;
    v_qty INTEGER;
    v_unit_price NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
BEGIN
    SET LOCAL lock_timeout = '4s';

    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT COALESCE(p.is_active, true)
    INTO v_is_active
    FROM public.profiles p
    WHERE p.id = v_caller;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profil utilisateur introuvable.';
    END IF;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'Ce compte a été désactivé par l''administrateur.';
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('cust_ord:' || v_caller::text || ':' || v_req_id));
        SELECT *
        INTO v_existing
        FROM public.orders o
        WHERE o.client_request_id = v_req_id
        LIMIT 1;

        IF FOUND THEN
            IF v_existing.customer_id IS DISTINCT FROM v_caller THEN
                RAISE EXCEPTION 'Accès refusé : identifiant de requête invalide.';
            END IF;
            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'id', v_existing.id,
                'customer_id', v_existing.customer_id,
                'total_amount', ROUND(COALESCE(v_existing.total_amount, 0), 2),
                'paid_amount', ROUND(COALESCE(v_existing.paid_amount, 0), 2),
                'status', COALESCE(v_existing.status, 'pending'),
                'items', COALESCE(v_existing.items, '[]'::jsonb),
                'created_at', v_existing.created_at
            );
        END IF;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'La commande doit contenir au moins un article.';
    END IF;

    IF jsonb_array_length(p_items) > 500 THEN
        RAISE EXCEPTION 'Nombre maximum d''articles par commande dépassé (500).';
    END IF;

    FOR v_raw_item IN
        SELECT
            elem->>'product_id' AS raw_product_id,
            COALESCE((elem->>'quantity')::NUMERIC, 0) AS raw_qty
        FROM jsonb_array_elements(p_items) WITH ORDINALITY AS t(elem, ord)
        ORDER BY t.ord
    LOOP
        IF v_raw_item.raw_product_id IS NULL
           OR v_raw_item.raw_product_id !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN
            RAISE EXCEPTION 'Identifiant produit invalide dans la commande.';
        END IF;

        v_qty := FLOOR(v_raw_item.raw_qty)::INTEGER;
        IF v_qty <= 0 OR v_qty::NUMERIC <> v_raw_item.raw_qty THEN
            RAISE EXCEPTION 'La quantité doit être un entier positif (>= 1).';
        END IF;

        SELECT
            p.id,
            p.name,
            p.brand,
            p.reference,
            COALESCE(p.pieces_per_carton, 0) AS pieces_per_carton,
            ROUND(COALESCE(p.price_per_unit, 0), 2) AS price_per_unit,
            ROUND(COALESCE(p.price_per_carton, p.price_per_unit, 0), 2) AS price_per_carton,
            COALESCE(p.is_active, true) AS is_active
        INTO v_prod
        FROM public.products p
        WHERE p.id = v_raw_item.raw_product_id::UUID;

        IF NOT FOUND OR NOT v_prod.is_active THEN
            RAISE EXCEPTION 'Produit introuvable ou inactif (%).', v_raw_item.raw_product_id;
        END IF;

        IF v_prod.pieces_per_carton > 0 AND v_qty >= v_prod.pieces_per_carton AND v_prod.price_per_carton > 0 THEN
            v_unit_price := v_prod.price_per_carton;
        ELSE
            v_unit_price := v_prod.price_per_unit;
        END IF;

        v_line_total := ROUND(v_unit_price * v_qty, 2);
        v_total_amount := ROUND(v_total_amount + v_line_total, 2);

        v_normalized_items := v_normalized_items || jsonb_build_array(
            jsonb_build_object(
                'product_id', v_prod.id,
                'product_name', v_prod.name,
                'quantity', v_qty,
                'unit_price', v_unit_price,
                'total_price', v_line_total,
                'discount_percent', 0,
                'brand', COALESCE(v_prod.brand, ''),
                'reference', COALESCE(v_prod.reference, '')
            )
        );
    END LOOP;

    IF v_total_amount <= 0 THEN
        RAISE EXCEPTION 'Montant de commande invalide.';
    END IF;

    INSERT INTO public.orders (
        id, customer_id, driver_id, seller_id,
        total_amount, paid_amount, status, items,
        client_request_id, created_at
    ) VALUES (
        v_order_id, v_caller, NULL, NULL,
        v_total_amount, 0.0, 'pending', v_normalized_items,
        v_req_id, v_created_at
    );

    RETURN jsonb_build_object(
        'success', true,
        'idempotent_replay', false,
        'id', v_order_id,
        'customer_id', v_caller,
        'total_amount', v_total_amount,
        'paid_amount', 0.0,
        'status', 'pending',
        'items', v_normalized_items,
        'created_at', v_created_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_pre_order_atomic(
    p_pre_order_id uuid DEFAULT NULL::uuid,
    p_type text DEFAULT 'devis'::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_discount numeric DEFAULT 0,
    p_valid_until date DEFAULT NULL::date,
    p_notes text DEFAULT NULL::text,
    p_items jsonb DEFAULT '[]'::jsonb,
    p_status text DEFAULT NULL::text,
    p_visible_to_drivers boolean DEFAULT NULL::boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;

    v_party RECORD;
    v_existing RECORD;
    v_doc_id UUID;
    v_old_status TEXT := 'NEW';
    v_final_status TEXT;
    v_valid_ts TIMESTAMPTZ := NULL;
    v_notes TEXT;
    v_visible_flag BOOLEAN := false;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_action TEXT;
BEGIN
    SET LOCAL lock_timeout = '4s';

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

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type invalide (%) : attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Veuillez sélectionner un %.', CASE WHEN v_type = 'devis' THEN 'client' ELSE 'fournisseur' END;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le document doit contenir au moins un article.';
    END IF;

    SELECT id, name, role
    INTO v_party
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tiers introuvable.';
    END IF;
    IF v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : le profil "%" (%) ne correspond pas à ce module (% requis).',
            COALESCE(v_party.name, ''), v_party.role, v_expected_role;
    END IF;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Ligne invalide : product_id manquant.';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être un entier positif.';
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
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    IF p_valid_until IS NOT NULL THEN
        v_valid_ts := (p_valid_until::TIMESTAMP AT TIME ZONE 'Africa/Algiers');
    END IF;

    IF p_pre_order_id IS NOT NULL THEN
        SELECT * INTO v_existing
        FROM public.pre_orders
        WHERE id = p_pre_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Document introuvable pour mise à jour.';
        END IF;
        IF v_existing.type IS DISTINCT FROM v_type THEN
            RAISE EXCEPTION 'Isolation métier : impossible de modifier un document "%" depuis ce module "%".', v_existing.type, v_type;
        END IF;
        IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
            IF NOT public.can_user_access_pre_order(v_existing.type, v_existing.created_by, v_existing.visible_to_drivers, 'UPDATE') THEN
                RAISE EXCEPTION 'Accès refusé : vous ne pouvez pas modifier une Facture Proforma créée par un administrateur ou un autre livreur.';
            END IF;
        END IF;
        IF v_existing.status = 'Converti' OR v_existing.converted_transaction_id IS NOT NULL THEN
            RAISE EXCEPTION 'Un document déjà converti ne peut pas être modifié directement. Utilisez Retour en Brouillon.';
        END IF;

        v_old_status := COALESCE(v_existing.status, 'Brouillon');
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), v_existing.status, 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé') THEN
            RAISE EXCEPTION 'Statut non autorisé lors de l''édition : %.', v_final_status;
        END IF;

        v_visible_flag := CASE
            WHEN v_type = 'devis' AND v_caller_role = 'admin' THEN COALESCE(p_visible_to_drivers, v_existing.visible_to_drivers, false)
            ELSE COALESCE(v_existing.visible_to_drivers, false)
        END;

        UPDATE public.pre_orders
        SET party_id = p_party_id,
            party_type = v_expected_role,
            status = v_final_status,
            total_amount = v_net_total,
            discount = v_discount,
            notes = v_notes,
            valid_until = v_valid_ts,
            visible_to_drivers = v_visible_flag
        WHERE id = p_pre_order_id;

        DELETE FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id;

        v_doc_id := p_pre_order_id;
        v_action := 'UPDATED';
    ELSE
        v_doc_id := gen_random_uuid();
        v_old_status := 'NEW';
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé') THEN
            v_final_status := 'Brouillon';
        END IF;

        v_visible_flag := CASE
            WHEN v_type = 'devis' AND v_caller_role = 'admin' THEN COALESCE(p_visible_to_drivers, false)
            ELSE false
        END;

        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status,
            total_amount, discount, notes, valid_until, visible_to_drivers,
            created_at, created_by
        ) VALUES (
            v_doc_id, v_type, p_party_id, v_expected_role, v_final_status,
            v_net_total, v_discount, v_notes, v_valid_ts, v_visible_flag,
            NOW(), v_actor_id
        );

        v_action := 'CREATED';
    END IF;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_prod_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.pre_order_items (
            id, pre_order_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price
        ) VALUES (
            gen_random_uuid(),
            v_doc_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total
        );
    END LOOP;

    INSERT INTO public.transaction_logs (
        pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_doc_id,
        v_actor_id,
        v_action,
        v_old_status,
        v_final_status,
        'Enregistrement document ' || v_type,
        jsonb_build_object(
            'total_amount', v_net_total,
            'discount', v_discount,
            'items_count', jsonb_array_length(p_items),
            'visible_to_drivers', v_visible_flag
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'id', v_doc_id,
        'doc_ref', v_prefix || UPPER(LEFT(REPLACE(v_doc_id::text, '-', ''), 8)),
        'type', v_type,
        'status', v_final_status,
        'total_amount', v_net_total,
        'discount', v_discount,
        'visible_to_drivers', v_visible_flag
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_payment_allocation(
    p_party_id uuid,
    p_party_type text,
    p_amount numeric,
    p_payment_method text,
    p_notes text,
    p_driver_id uuid,
    p_register_id uuid DEFAULT NULL::uuid,
    p_client_request_id text DEFAULT NULL::text,
    p_discount numeric DEFAULT 0
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;

    v_transaction_category TEXT;
    v_invoice_category TEXT;
    v_clean_amount NUMERIC(15,2);
    v_clean_discount NUMERIC(15,2);
    v_total_settled NUMERIC(15,2);
    v_party_rec RECORD;
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_remaining_amount NUMERIC(15,2);
    v_invoice RECORD;
    v_allocate_amount NUMERIC(15,2);
    v_new_amount_paid NUMERIC(15,2);
    v_old_status TEXT;
    v_new_status TEXT;
    v_transaction_id UUID := gen_random_uuid();
    v_target_register_id UUID := NULL;
    v_reg_rec RECORD;
    v_final_notes TEXT;
BEGIN
    SET LOCAL lock_timeout = '4s';

    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        IF v_caller_role IS DISTINCT FROM 'admin' THEN
            IF p_party_type = 'customer' THEN
                PERFORM public._require_driver_permission('debts.collect_customer');
            ELSIF p_party_type = 'supplier' THEN
                PERFORM public._require_driver_permission('debts.pay_supplier');
            END IF;
            IF ROUND(COALESCE(p_discount, 0), 2) > 0 THEN
                PERFORM public._require_driver_permission('debts.apply_discount');
            END IF;
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_driver_id;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('tx_req:' || v_req_id));
        SELECT * INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            RETURN json_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'old_debt', ROUND(COALESCE(v_existing_tx.debt_before, 0), 2),
                'new_debt', ROUND(COALESCE(v_existing_tx.debt_after, 0), 2),
                'amount_allocated', ROUND(COALESCE(v_existing_tx.total_amount, 0), 2),
                'discount_applied', ROUND(COALESCE(v_existing_tx.discount, 0), 2),
                'unallocated_credit', 0,
                'register_id', v_existing_tx.cash_register_id
            );
        END IF;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    v_clean_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_clean_amount < 0 OR v_clean_discount < 0 THEN
        RAISE EXCEPTION 'Le montant payé et la remise ne peuvent pas être négatifs.';
    END IF;
    IF v_clean_amount <= 0 AND v_clean_discount <= 0 THEN
        RAISE EXCEPTION 'Le montant payé ou la remise doit être supérieur à zéro.';
    END IF;

    v_total_settled := ROUND(v_clean_amount + v_clean_discount, 2);

    IF p_party_id IS NULL OR v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Tiers et opérateur requis.';
    END IF;

    IF p_party_type = 'customer' THEN
        v_transaction_category := 'customer_payment';
        v_invoice_category := 'sale';
    ELSIF p_party_type = 'supplier' THEN
        v_transaction_category := 'supplier_payment';
        v_invoice_category := 'purchase';
    ELSE
        RAISE EXCEPTION 'Type de tiers invalide (customer ou supplier requis).';
    END IF;

    SELECT id, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_rec.role IS DISTINCT FROM p_party_type THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incompatible (% requis).', p_party_type;
    END IF;

    v_current_debt := v_party_rec.total_debt;
    v_remaining_amount := v_total_settled;
    v_new_debt := ROUND(v_current_debt - v_total_settled, 2);

    IF p_payment_method IN ('Espèces', 'cash') AND v_clean_amount > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT id, driver_id, is_closed, COALESCE(status, 'open') AS status,
                   ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_rec.is_closed, false) OR v_reg_rec.status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_rec.driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut utiliser que sa propre caisse ouverte.';
            END IF;
            v_target_register_id := v_reg_rec.id;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF FOUND THEN
                v_target_register_id := v_reg_rec.id;
            ELSIF v_caller_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
                INTO v_reg_rec
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
                IF FOUND THEN
                    v_target_register_id := v_reg_rec.id;
                END IF;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer ce règlement en espèces.';
        END IF;

        IF p_party_type = 'supplier' AND v_reg_rec.current_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants en caisse (Solde actuel : % DA, Montant demandé : % DA).',
                v_reg_rec.current_balance, v_clean_amount;
        END IF;
    END IF;

    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);

    FOR v_invoice IN
        SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
        FROM public.transactions
        WHERE party_id = p_party_id
          AND category = v_invoice_category
          AND COALESCE(is_cancelled, false) = false
          AND COALESCE(amount_paid, 0) < total_amount
        ORDER BY created_at ASC, id ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining_amount <= 0;

        v_allocate_amount := ROUND(
            LEAST(v_remaining_amount, v_invoice.total_amount - v_invoice.amount_paid),
            2
        );

        IF v_allocate_amount <= 0 THEN
            CONTINUE;
        END IF;

        v_new_amount_paid := ROUND(v_invoice.amount_paid + v_allocate_amount, 2);

        IF v_invoice.amount_paid = 0 THEN
            v_old_status := 'Non payée';
        ELSIF v_invoice.amount_paid < v_invoice.total_amount THEN
            v_old_status := 'Partiellement payée';
        ELSE
            v_old_status := 'Payée';
        END IF;

        IF v_new_amount_paid >= v_invoice.total_amount THEN
            v_new_status := 'Payée';
        ELSE
            v_new_status := 'Partiellement payée';
        END IF;

        UPDATE public.transactions
        SET amount_paid = v_new_amount_paid
        WHERE id = v_invoice.id;

        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason, metadata
        ) VALUES (
            v_invoice.id,
            v_actor_id,
            'FIFO_ALLOCATION',
            v_old_status,
            v_new_status,
            CASE WHEN v_clean_discount > 0 AND v_clean_amount = 0
                 THEN 'Remise de règlement FIFO (process_payment_allocation)'
                 ELSE 'Allocation FIFO (process_payment_allocation)' END,
            json_build_object(
                'payment_id', v_transaction_id,
                'allocated_amount', v_allocate_amount,
                'discount_applied', v_clean_discount,
                'previous_paid', v_invoice.amount_paid,
                'new_paid', v_new_amount_paid
            )
        );

        v_remaining_amount := ROUND(v_remaining_amount - v_allocate_amount, 2);
    END LOOP;

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    v_final_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');
    IF v_clean_discount > 0 THEN
        v_final_notes := CASE
            WHEN v_final_notes IS NOT NULL THEN v_final_notes || ' (Remise: ' || v_clean_discount || ' DA)'
            ELSE 'Remise de règlement: ' || v_clean_discount || ' DA'
        END;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid, discount,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        source, notes, payment_method, client_request_id, created_at
    ) VALUES (
        v_transaction_id, v_transaction_category, p_party_id, p_party_type,
        v_total_settled, v_clean_amount, v_clean_discount, v_current_debt, v_new_debt,
        v_actor_id, v_actor_id, v_target_register_id,
        CASE WHEN v_clean_amount = 0 AND v_clean_discount > 0 THEN 'settlement_discount' ELSE 'manual_payment' END,
        v_final_notes,
        CASE WHEN v_clean_amount = 0 AND v_clean_discount > 0 THEN 'Remise' ELSE p_payment_method END,
        v_req_id, NOW()
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_transaction_id,
        'old_debt', v_current_debt,
        'new_debt', v_new_debt,
        'amount_allocated', ROUND(v_total_settled - v_remaining_amount, 2),
        'discount_applied', v_clean_discount,
        'total_settled', v_total_settled,
        'unallocated_credit', v_remaining_amount,
        'register_id', v_target_register_id
    );
EXCEPTION WHEN SQLSTATE '42501' OR SQLSTATE '55P03' THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE;
WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_sale_transaction(
    p_customer_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_sale'::text,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;
    v_existing_cogs NUMERIC(15,2) := 0;
    v_existing_excess_id UUID := NULL;
    v_existing_excess_paid NUMERIC(15,2) := 0;

    v_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_customer RECORD;
    v_method TEXT;
    v_source TEXT;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_price NUMERIC(15,2);
    v_prod_carton_price NUMERIC(15,2);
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
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    SET LOCAL lock_timeout = '4s';

    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        IF NOT v_is_admin THEN
            PERFORM public._require_driver_permission('sales.pos');
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('tx_req:' || v_req_id));
        SELECT * INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            SELECT ROUND(COALESCE(SUM(COALESCE(fifo_actual_cogs, 0)), 0), 2)
            INTO v_existing_cogs
            FROM public.transaction_items
            WHERE transaction_id = v_existing_tx.id;

            SELECT t_ex.id, ROUND(COALESCE(t_ex.total_amount, 0), 2)
            INTO v_existing_excess_id, v_existing_excess_paid
            FROM public.transactions t_ex
            WHERE t_ex.party_id = v_existing_tx.party_id
              AND t_ex.category = 'customer_payment'
              AND t_ex.source = 'manual_payment'
              AND COALESCE(t_ex.is_cancelled, false) = false
              AND t_ex.notes = 'Règlement excédent lors de #FAC-' || UPPER(SUBSTRING(v_existing_tx.id::text FROM 1 FOR 8)) || ' (imputation FIFO)'
            ORDER BY t_ex.created_at DESC
            LIMIT 1;

            v_existing_excess_paid := COALESCE(v_existing_excess_paid, 0);

            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'doc_ref', '#FAC-' || UPPER(SUBSTRING(v_existing_tx.id::text FROM 1 FOR 8)),
                'subtotal', ROUND(COALESCE(v_existing_tx.total_amount, 0) + COALESCE(v_existing_tx.discount, 0), 2),
                'discount', ROUND(COALESCE(v_existing_tx.discount, 0), 2),
                'total_amount', ROUND(COALESCE(v_existing_tx.total_amount, 0), 2),
                'amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0) + v_existing_excess_paid, 2),
                'invoice_amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0), 2),
                'excess_fifo_paid', v_existing_excess_paid,
                'excess_payment_id', v_existing_excess_id,
                'debt_before', ROUND(COALESCE(v_existing_tx.debt_before, 0), 2),
                'debt_after', ROUND(COALESCE(v_existing_tx.debt_after, 0) - v_existing_excess_paid, 2),
                'total_fifo_cogs', CASE WHEN v_is_admin THEN v_existing_cogs ELSE 0 END,
                'estimated_margin', CASE WHEN v_is_admin THEN ROUND(COALESCE(v_existing_tx.total_amount, 0) - v_existing_cogs, 2) ELSE 0 END
            );
        END IF;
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

        IF v_caller IS NOT NULL AND NOT v_is_admin THEN
            IF v_disc_pct > 0 THEN
                PERFORM public._require_driver_permission('sales.custom_discount');
            END IF;

            SELECT ROUND(COALESCE(price_per_unit, 0), 2), ROUND(COALESCE(price_per_carton, 0), 2)
            INTO v_prod_price, v_prod_carton_price
            FROM public.products
            WHERE id = (v_item->>'product_id')::UUID;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Produit introuvable (%).', (v_item->>'product_id');
            END IF;

            IF ABS(v_unit_price - v_prod_price) > 0.01
               AND (v_prod_carton_price <= 0 OR ABS(v_unit_price - v_prod_carton_price) > 0.01) THEN
                PERFORM public._require_driver_permission('sales.custom_discount');
            END IF;
        END IF;

        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    v_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_discount < 0 OR v_discount > v_subtotal THEN
        RAISE EXCEPTION 'La remise globale (% DA) doit être comprise entre 0 et le sous-total (% DA).', v_discount, v_subtotal;
    END IF;
    IF v_caller IS NOT NULL AND NOT v_is_admin AND v_discount > 0 THEN
        PERFORM public._require_driver_permission('sales.custom_discount');
    END IF;

    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);
    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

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
            SELECT driver_id, is_closed, COALESCE(status, 'open')
            INTO v_reg_driver_id, v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF NOT v_is_admin AND v_reg_driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un vendeur/livreur ne peut encaisser que dans sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id INTO v_cash_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL AND v_is_admin THEN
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
        payment_method, cash_register_id, client_request_id, created_at
    ) VALUES (
        v_tx_id, 'sale', p_customer_id, 'customer',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, v_req_id, NOW()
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
        'total_fifo_cogs', CASE WHEN v_is_admin THEN v_total_cogs ELSE 0 END,
        'estimated_margin', CASE WHEN v_is_admin THEN ROUND(v_net_total - v_total_cogs, 2) ELSE 0 END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_purchase_transaction(
    p_supplier_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_purchase'::text,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;
    v_existing_items_count INT := 0;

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
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_expected_distinct INT := 0;
    v_locked_count INT := 0;
BEGIN
    SET LOCAL lock_timeout = '4s';

    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        IF NOT v_is_admin THEN
            PERFORM public._require_driver_permission('purchases.create');
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('tx_req:' || v_req_id));
        SELECT * INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            SELECT COUNT(*) INTO v_existing_items_count
            FROM public.transaction_items
            WHERE transaction_id = v_existing_tx.id;

            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'doc_ref', '#ACH-' || UPPER(SUBSTRING(v_existing_tx.id::text FROM 1 FOR 8)),
                'subtotal', ROUND(COALESCE(v_existing_tx.total_amount, 0) + COALESCE(v_existing_tx.discount, 0), 2),
                'discount', ROUND(COALESCE(v_existing_tx.discount, 0), 2),
                'total_amount', ROUND(COALESCE(v_existing_tx.total_amount, 0), 2),
                'amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0), 2),
                'invoice_amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0), 2),
                'excess_fifo_paid', 0,
                'excess_payment_id', NULL,
                'debt_before', ROUND(COALESCE(v_existing_tx.debt_before, 0), 2),
                'debt_after', ROUND(COALESCE(v_existing_tx.debt_after, 0), 2),
                'items_count', v_existing_items_count
            );
        END IF;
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
            SELECT driver_id, is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
            INTO v_reg_driver_id, v_reg_closed, v_reg_status, v_reg_balance
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF NOT v_is_admin AND v_reg_driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un vendeur/livreur ne peut décaisser que depuis sa propre caisse ouverte.';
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

            IF v_cash_register_id IS NULL AND v_is_admin THEN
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
        payment_method, cash_register_id, client_request_id, created_at
    ) VALUES (
        v_tx_id, 'purchase', p_supplier_id, 'supplier',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, v_req_id, NOW()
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

        v_update_prices := v_is_admin AND COALESCE((v_item->>'update_selling_prices')::BOOLEAN, false);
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

-- ============================================================
-- B. Bootstrap RPCs with optional p_since timestamptz delta
-- ============================================================

DROP FUNCTION IF EXISTS public.get_pos_bootstrap();

CREATE OR REPLACE FUNCTION public.get_pos_bootstrap(p_since timestamptz DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_caller_active BOOLEAN := true;
    v_is_admin BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_server_ts TIMESTAMPTZ := NOW();
    v_perms_changed BOOLEAN := false;
    v_parties_changed BOOLEAN := false;
    v_products_changed BOOLEAN := false;
    v_regs_changed BOOLEAN := false;
    v_permissions JSONB;
    v_customers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role, COALESCE(is_active, true)
        INTO v_caller_role, v_caller_active
        FROM public.profiles
        WHERE id = v_caller;

        IF NOT COALESCE(v_caller_active, false) OR v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.'
                USING ERRCODE = '42501';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_can_view_buying := v_is_admin OR public._driver_has_permission('products.view_buying_price');
    END IF;

    IF p_since IS NOT NULL THEN
        v_perms_changed := (v_caller IS NOT NULL AND NOT v_is_admin AND EXISTS (
            SELECT 1 FROM public.driver_permissions dp
            WHERE dp.driver_id = v_caller AND dp.updated_at > p_since
        ));
        v_parties_changed := EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.role = 'customer' AND p.updated_at > p_since
        );
        v_products_changed := EXISTS (
            SELECT 1 FROM public.products pr
            WHERE pr.updated_at > p_since
        ) OR EXISTS (
            SELECT 1 FROM public.categories c
            WHERE c.created_at > p_since
        ) OR (
            v_is_admin AND EXISTS (
                SELECT 1 FROM public.inventory_batches ib
                WHERE ib.created_at > p_since
            )
        );
        v_regs_changed := EXISTS (
            SELECT 1 FROM public.cash_registers cr
            WHERE (v_is_admin OR cr.driver_id = v_caller)
              AND (
                  cr.created_at > p_since
                  OR cr.closed_at > p_since
                  OR cr.reopened_at > p_since
              )
        ) OR EXISTS (
            SELECT 1 FROM public.cash_transactions ct
            JOIN public.cash_registers cr ON cr.id = ct.register_id
            WHERE (v_is_admin OR cr.driver_id = v_caller)
              AND ct.created_at > p_since
        );

        IF NOT v_perms_changed AND NOT v_parties_changed AND NOT v_products_changed AND NOT v_regs_changed THEN
            RETURN jsonb_build_object(
                'unchanged', true,
                'delta', true,
                'server_ts', v_server_ts
            );
        END IF;
    ELSE
        v_perms_changed := true;
        v_parties_changed := true;
        v_products_changed := true;
        v_regs_changed := true;
    END IF;

    v_permissions := public.get_my_driver_permissions();

    IF v_parties_changed THEN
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
                'nif', p.nif,
                'is_active', COALESCE(p.is_active, true),
                'updated_at', p.updated_at
            )
            ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
        ), '[]'::jsonb)
        INTO v_customers
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        WHERE p.role = 'customer'
          AND (p_since IS NULL OR p.updated_at > p_since);
    END IF;

    IF p_since IS NULL OR v_perms_changed OR v_products_changed THEN
        WITH changed_batch_prods AS (
            SELECT DISTINCT ib.product_id
            FROM public.inventory_batches ib
            WHERE p_since IS NOT NULL AND v_is_admin AND ib.created_at > p_since
        ),
        batch_agg AS (
            SELECT
                ib.product_id,
                ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
                ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
            FROM public.inventory_batches ib
            WHERE v_is_admin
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
                'buying_price', CASE WHEN v_can_view_buying THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE NULL END,
                'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
                'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
                'stock_actuel', COALESCE(pr.stock_actuel, 0),
                'stock_minimum', COALESCE(pr.stock_minimum, 10),
                'is_active', COALESCE(pr.is_active, true),
                'updated_at', pr.updated_at,
                'fifo_avg_cost', CASE
                    WHEN NOT v_is_admin THEN 0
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
        WHERE (
            (p_since IS NULL OR v_perms_changed)
            AND COALESCE(pr.is_active, true) = true
        ) OR (
            p_since IS NOT NULL AND NOT v_perms_changed
            AND (
                pr.updated_at > p_since
                OR c.created_at > p_since
                OR EXISTS (SELECT 1 FROM changed_batch_prods cbp WHERE cbp.product_id = pr.id)
            )
        );
    END IF;

    IF v_regs_changed THEN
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
          AND COALESCE(cr.status, 'open') = 'open'
          AND (v_is_admin OR cr.driver_id = v_caller);
    END IF;

    RETURN jsonb_build_object(
        'unchanged', false,
        'delta', (p_since IS NOT NULL),
        'full_products', (p_since IS NULL OR v_perms_changed),
        'regs_changed', v_regs_changed,
        'server_ts', v_server_ts,
        'permissions', v_permissions,
        'customers', v_customers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_pos_bootstrap(timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pos_bootstrap(timestamptz) TO authenticated, service_role;

DROP FUNCTION IF EXISTS public.get_purchase_bootstrap();

CREATE OR REPLACE FUNCTION public.get_purchase_bootstrap(p_since timestamptz DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_caller_active BOOLEAN := true;
    v_is_admin BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_server_ts TIMESTAMPTZ := NOW();
    v_perms_changed BOOLEAN := false;
    v_parties_changed BOOLEAN := false;
    v_products_changed BOOLEAN := false;
    v_regs_changed BOOLEAN := false;
    v_permissions JSONB;
    v_suppliers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role, COALESCE(is_active, true)
        INTO v_caller_role, v_caller_active
        FROM public.profiles
        WHERE id = v_caller;

        IF NOT COALESCE(v_caller_active, false) OR v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.'
                USING ERRCODE = '42501';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_can_view_buying := v_is_admin OR public._driver_has_permission('products.view_buying_price');
    END IF;

    IF p_since IS NOT NULL THEN
        v_perms_changed := (v_caller IS NOT NULL AND NOT v_is_admin AND EXISTS (
            SELECT 1 FROM public.driver_permissions dp
            WHERE dp.driver_id = v_caller AND dp.updated_at > p_since
        ));
        v_parties_changed := EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.role = 'supplier' AND p.updated_at > p_since
        );
        v_products_changed := EXISTS (
            SELECT 1 FROM public.products pr
            WHERE pr.updated_at > p_since
        ) OR EXISTS (
            SELECT 1 FROM public.categories c
            WHERE c.created_at > p_since
        ) OR (
            v_is_admin AND EXISTS (
                SELECT 1 FROM public.inventory_batches ib
                WHERE ib.created_at > p_since
            )
        );
        v_regs_changed := EXISTS (
            SELECT 1 FROM public.cash_registers cr
            WHERE (v_is_admin OR cr.driver_id = v_caller)
              AND (
                  cr.created_at > p_since
                  OR cr.closed_at > p_since
                  OR cr.reopened_at > p_since
              )
        ) OR EXISTS (
            SELECT 1 FROM public.cash_transactions ct
            JOIN public.cash_registers cr ON cr.id = ct.register_id
            WHERE (v_is_admin OR cr.driver_id = v_caller)
              AND ct.created_at > p_since
        );

        IF NOT v_perms_changed AND NOT v_parties_changed AND NOT v_products_changed AND NOT v_regs_changed THEN
            RETURN jsonb_build_object(
                'unchanged', true,
                'delta', true,
                'server_ts', v_server_ts
            );
        END IF;
    ELSE
        v_perms_changed := true;
        v_parties_changed := true;
        v_products_changed := true;
        v_regs_changed := true;
    END IF;

    v_permissions := public.get_my_driver_permissions();

    IF v_parties_changed THEN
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
                'nif', p.nif,
                'is_active', COALESCE(p.is_active, true),
                'updated_at', p.updated_at
            )
            ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
        ), '[]'::jsonb)
        INTO v_suppliers
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        WHERE p.role = 'supplier'
          AND (p_since IS NULL OR p.updated_at > p_since);
    END IF;

    IF p_since IS NULL OR v_perms_changed OR v_products_changed THEN
        WITH changed_batch_prods AS (
            SELECT DISTINCT ib.product_id
            FROM public.inventory_batches ib
            WHERE p_since IS NOT NULL AND v_is_admin AND ib.created_at > p_since
        ),
        batch_agg AS (
            SELECT
                ib.product_id,
                ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
                ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
            FROM public.inventory_batches ib
            WHERE v_is_admin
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
                'buying_price', CASE WHEN v_can_view_buying THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE NULL END,
                'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
                'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
                'stock_actuel', COALESCE(pr.stock_actuel, 0),
                'stock_minimum', COALESCE(pr.stock_minimum, 10),
                'is_active', COALESCE(pr.is_active, true),
                'updated_at', pr.updated_at,
                'fifo_avg_cost', CASE
                    WHEN NOT v_is_admin THEN 0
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
        WHERE (
            (p_since IS NULL OR v_perms_changed)
            AND COALESCE(pr.is_active, true) = true
        ) OR (
            p_since IS NOT NULL AND NOT v_perms_changed
            AND (
                pr.updated_at > p_since
                OR c.created_at > p_since
                OR EXISTS (SELECT 1 FROM changed_batch_prods cbp WHERE cbp.product_id = pr.id)
            )
        );
    END IF;

    IF v_regs_changed THEN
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
          AND COALESCE(cr.status, 'open') = 'open'
          AND (v_is_admin OR cr.driver_id = v_caller);
    END IF;

    RETURN jsonb_build_object(
        'unchanged', false,
        'delta', (p_since IS NOT NULL),
        'full_products', (p_since IS NULL OR v_perms_changed),
        'regs_changed', v_regs_changed,
        'server_ts', v_server_ts,
        'permissions', v_permissions,
        'suppliers', v_suppliers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_purchase_bootstrap(timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap(timestamptz) TO authenticated, service_role;
