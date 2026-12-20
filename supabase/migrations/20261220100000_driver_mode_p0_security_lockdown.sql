-- ============================================================================
-- Migration: Phase 1 (Driver Mode P0 Security, Cash & RPC Lockdown)
-- Fixes:
--   1. RPC Cash/Return/Order/Payment Authorization Hardening:
--      - process_cash_transfer: require _is_staff_caller() & source ownership
--      - _reverse_return_transaction_internal: enforce _require_admin_caller()
--      - confirm_order_delivery: require _is_staff_caller(), force driver auth.uid(),
--        verify assigned driver/status ('confirmed','delivering'), compute server-side
--        gross total from orders.items/total_amount, cap invoice paid & route excess FIFO
--      - add_cash_transaction: enforce register ownership + open check for non-admin
--      - register_customer_payment / register_supplier_payment / _allocate_excess_payment_fifo:
--        force actor = auth.uid() for non-admin, validate party role & register ownership
--      - get_today_sales_details / get_driver_timeframe_stats / get_user_cash_balance /
--        get_transfer_target_registers: enforce _is_staff_caller() & caller identity scope
--   2. RLS & Cost Table Lockdown:
--      - cash_registers & cash_transactions: drop raw driver INSERT policies
--      - transactions & transaction_items: drop customer INSERT & non-admin UPDATE/DELETE
--      - orders: restrict DELETE to Admin, guard mutations on delivered/cancelled orders
--      - inventory_batches, inventory_consumptions, purchase_deficit_absorptions:
--        replace staff SELECT with Admin-only _is_admin_caller()
--      - Mask buying_price/fifo_avg_cost for non-admin in get_purchase_bootstrap &
--        get_pre_orders_workspace; enforce creator ownership for driver pre-order edits/converts
-- ============================================================================

-- 1. process_cash_transfer: enforce caller role + source register ownership
CREATE OR REPLACE FUNCTION public.process_cash_transfer(
    arg_source_register_id uuid,
    arg_target_register_id uuid,
    arg_amount numeric,
    arg_source_title text,
    arg_target_title text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_clean_amount NUMERIC(15,2);
    v_source_reg RECORD;
    v_target_reg RECORD;
    v_out_id UUID := gen_random_uuid();
    v_in_id UUID := gen_random_uuid();
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
    ELSE
        v_is_admin := true;
    END IF;

    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du transfert doit être supérieur à zéro.';
    END IF;

    IF arg_source_register_id = arg_target_register_id THEN
        RAISE EXCEPTION 'Les caisses source et destination doivent être différentes.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_source_register_id, arg_target_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_source_reg FROM public.cash_registers WHERE id = arg_source_register_id;
    SELECT * INTO v_target_reg FROM public.cash_registers WHERE id = arg_target_register_id;

    IF v_source_reg.id IS NULL OR v_target_reg.id IS NULL THEN
        RAISE EXCEPTION 'Identifiant(s) de caisse invalide(s).';
    END IF;

    IF NOT v_is_admin AND (
        v_source_reg.driver_id IS DISTINCT FROM v_caller
        OR COALESCE(v_source_reg.type, 'driver') = 'admin'
    ) THEN
        RAISE EXCEPTION 'Accès refusé : vous ne pouvez transférer que depuis votre propre caisse.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse source est clôturée.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse cible est clôturée.';
    END IF;

    IF ROUND(COALESCE(v_source_reg.current_balance, 0), 2) < v_clean_amount THEN
        RAISE EXCEPTION 'Fonds insuffisants dans la caisse source (Solde: %, Demandé: %).', v_source_reg.current_balance, v_clean_amount;
    END IF;

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp
    ) VALUES (
        v_out_id, arg_source_register_id, COALESCE(NULLIF(arg_source_title, ''), 'Transfert Sortant'), v_clean_amount, false, 'transfer_out', 'transfer_out', NULL, NOW()
    );

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp
    ) VALUES (
        v_in_id, arg_target_register_id, COALESCE(NULLIF(arg_target_title, ''), 'Transfert Entrant'), v_clean_amount, true, 'transfer_in', 'transfer_in', v_out_id, NOW()
    );

    UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;

    RETURN TRUE;
END;
$function$;

REVOKE ALL ON FUNCTION public.process_cash_transfer(uuid, uuid, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_cash_transfer(uuid, uuid, numeric, text, text) TO authenticated, service_role;

-- 2. _reverse_return_transaction_internal: enforce Admin-only caller
CREATE OR REPLACE FUNCTION public._reverse_return_transaction_internal(
    p_return_transaction_id uuid,
    p_user_id uuid,
    p_target_pre_order_status text DEFAULT 'Annulé'::text,
    p_reason text DEFAULT 'Annulation Avoir'::text,
    p_pre_order_id uuid DEFAULT NULL::uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_actor_id UUID;

    v_return_tx RECORD;
    v_item RECORD;
    v_parent_item_id UUID;
    v_batch_record RECORD;
    v_consumption RECORD;
    v_total_return_amount DECIMAL(15, 2);
    v_cash_tx RECORD;
    v_cash_tx_id UUID := NULL;
    v_cash_register_id UUID := NULL;
    v_target_register_id UUID;
    v_target_reg_balance DECIMAL(15, 2) := 0;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_settlement_log RECORD;
    v_prev_skip TEXT;
    v_linked_po_id UUID;
    v_single_orig_tx_id UUID;
    v_distinct_orig_cnt INT;
    v_target_status TEXT;
BEGIN
    v_caller := public._require_admin_caller();
    v_actor_id := COALESCE(v_caller, p_user_id);

    v_target_status := CASE WHEN p_target_pre_order_status = 'Brouillon' THEN 'Brouillon' ELSE 'Annulé' END;

    -- Lock hierarchy 1: profiles
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_return_transaction_id)
    FOR UPDATE;

    -- Lock hierarchy 2: transactions
    SELECT * INTO v_return_tx
    FROM public.transactions
    WHERE id = p_return_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Avoir introuvable.';
    END IF;

    IF COALESCE(v_return_tx.is_cancelled, false) THEN
        RAISE EXCEPTION 'Cet avoir est déjà annulé.';
    END IF;

    IF v_return_tx.category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Transaction de catégorie invalide (%) pour annulation d''avoir.', v_return_tx.category;
    END IF;

    v_total_return_amount := ROUND(v_return_tx.total_amount, 2);

    FOR v_item IN
        SELECT * FROM public.transaction_items WHERE transaction_id = p_return_transaction_id FOR UPDATE
    LOOP
        IF v_return_tx.category = 'sale_return' THEN
            SELECT * INTO v_batch_record
            FROM public.inventory_batches
            WHERE transaction_item_id = v_item.id
            FOR UPDATE;

            IF FOUND THEN
                IF v_batch_record.remaining_quantity < GREATEST(0, v_batch_record.original_quantity - COALESCE(v_batch_record.absorbed_deficit_quantity, 0)) THEN
                    RAISE EXCEPTION 'Impossible d''annuler cet Avoir : Les articles retournés (%) ont déjà été revendus.', v_item.product_name;
                END IF;

                IF COALESCE(v_batch_record.absorbed_deficit_quantity, 0) > 0 THEN
                    INSERT INTO public.inventory_batches (
                        product_id, transaction_item_id, original_quantity, remaining_quantity,
                        unit_cost, batch_timestamp
                    ) VALUES (
                        v_batch_record.product_id,
                        NULL,
                        -v_batch_record.absorbed_deficit_quantity,
                        -v_batch_record.absorbed_deficit_quantity,
                        v_batch_record.unit_cost,
                        v_batch_record.batch_timestamp
                    );
                END IF;

                DELETE FROM public.inventory_batches WHERE id = v_batch_record.id;
            END IF;

        ELSIF v_return_tx.category = 'purchase_return' THEN
            FOR v_consumption IN
                SELECT batch_id, quantity_consumed
                FROM public.inventory_consumptions
                WHERE transaction_item_id = v_item.id
                FOR UPDATE
            LOOP
                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity + v_consumption.quantity_consumed
                WHERE id = v_consumption.batch_id;
            END LOOP;

            DELETE FROM public.inventory_consumptions
            WHERE transaction_item_id = v_item.id;
        END IF;

        v_parent_item_id := v_item.original_transaction_item_id;
        IF v_parent_item_id IS NULL THEN
            SELECT id INTO v_parent_item_id
            FROM public.transaction_items
            WHERE transaction_id = COALESCE(v_item.original_transaction_id, v_return_tx.parent_transaction_id)
              AND product_id = v_item.product_id
            LIMIT 1;
        END IF;

        IF v_parent_item_id IS NOT NULL THEN
            UPDATE public.transaction_items
            SET returned_quantity = GREATEST(0, ROUND(COALESCE(returned_quantity, 0) - v_item.quantity, 2))
            WHERE id = v_parent_item_id;
        END IF;
    END LOOP;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id
    WHERE parent_transaction_id = p_return_transaction_id
      AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false;

    v_prev_skip := current_setting('app.skip_debt_trigger', true);
    PERFORM set_config('app.skip_debt_trigger', 'true', true);

    FOR v_settlement_log IN
        SELECT transaction_id AS parent_tx_id,
               ROUND(COALESCE((metadata->>'allocated_amount')::NUMERIC, 0), 2) AS allocated_amount
        FROM public.transaction_logs
        WHERE action_type = 'AVOIR_SETTLEMENT'
          AND metadata->>'return_tx_id' = p_return_transaction_id::text
    LOOP
        IF v_settlement_log.parent_tx_id IS NOT NULL AND v_settlement_log.allocated_amount > 0 THEN
            UPDATE public.transactions
            SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_settlement_log.allocated_amount, 2))
            WHERE id = v_settlement_log.parent_tx_id;

            INSERT INTO public.transaction_logs (
                transaction_id, user_id, action_type, old_status, new_status, reason, metadata
            ) VALUES (
                v_settlement_log.parent_tx_id,
                v_actor_id,
                'AVOIR_SETTLEMENT_REVERSAL',
                'CREDITED_BY_AVOIR',
                'UNPAID_OR_PARTIAL',
                'Annulation imputation Avoir',
                jsonb_build_object('return_tx_id', p_return_transaction_id, 'reversed_amount', v_settlement_log.allocated_amount)
            );
        END IF;
    END LOOP;

    PERFORM set_config('app.skip_debt_trigger', COALESCE(NULLIF(v_prev_skip, ''), 'false'), true);

    IF COALESCE(v_return_tx.payment_method, 'debt') != 'debt' AND COALESCE(v_return_tx.amount_paid, 0) > 0 THEN
        SELECT * INTO v_cash_tx
        FROM public.cash_transactions
        WHERE transaction_id = p_return_transaction_id
        LIMIT 1;

        IF NOT FOUND THEN
            SELECT * INTO v_cash_tx
            FROM public.cash_transactions
            WHERE category = v_return_tx.category
              AND amount = v_total_return_amount
              AND ABS(EXTRACT(EPOCH FROM (created_at - v_return_tx.created_at))) < 10
            LIMIT 1;
        END IF;

        IF FOUND THEN
            v_cash_tx_id := v_cash_tx.id;
            v_cash_register_id := v_cash_tx.register_id;

            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
            INTO v_reg_closed, v_reg_status, v_target_reg_balance
            FROM public.cash_registers
            WHERE id = v_cash_register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_register_id;
            END IF;
        END IF;

        IF v_target_register_id IS NULL AND v_actor_id IS NOT NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_target_register_id, v_target_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_target_register_id, v_target_reg_balance
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour annuler le remboursement en espèces.';
        END IF;

        IF v_return_tx.category = 'purchase_return' AND v_target_reg_balance < v_total_return_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse (%) pour reverser l''encaissement Avoir Fournisseur (% DA).',
                v_target_reg_balance, v_total_return_amount;
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id,
            title, amount, is_inflow, category, type
        ) VALUES (
            v_target_register_id,
            p_return_transaction_id,
            v_cash_tx_id,
            'Annulation de Remboursement - Avoir',
            v_total_return_amount,
            (v_return_tx.category = 'purchase_return') IS FALSE,
            'reversal',
            'reversal'
        );
    END IF;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id,
        cancellation_reason = NULLIF(BTRIM(COALESCE(p_reason, '')), ''),
        amount_paid = 0,
        debt_after = debt_before
    WHERE id = p_return_transaction_id;

    IF p_pre_order_id IS NOT NULL THEN
        v_linked_po_id := p_pre_order_id;
    ELSE
        SELECT id INTO v_linked_po_id
        FROM public.pre_orders
        WHERE converted_transaction_id = p_return_transaction_id
          AND type IN ('avoir_client', 'avoir_fournisseur')
        LIMIT 1;
    END IF;

    IF v_linked_po_id IS NOT NULL THEN
        IF v_target_status = 'Brouillon' THEN
            SELECT COUNT(DISTINCT original_transaction_id), MAX(original_transaction_id::text)::uuid
            INTO v_distinct_orig_cnt, v_single_orig_tx_id
            FROM public.pre_order_items
            WHERE pre_order_id = v_linked_po_id
              AND original_transaction_id IS NOT NULL;

            UPDATE public.pre_orders
            SET status = 'Brouillon',
                converted_transaction_id = CASE WHEN v_distinct_orig_cnt = 1 THEN v_single_orig_tx_id ELSE NULL END
            WHERE id = v_linked_po_id
              AND type IN ('avoir_client', 'avoir_fournisseur');
        ELSE
            UPDATE public.pre_orders
            SET status = 'Annulé'
            WHERE id = v_linked_po_id
              AND type IN ('avoir_client', 'avoir_fournisseur');
        END IF;
    END IF;

    IF v_actor_id IS NOT NULL THEN
        INSERT INTO public.transaction_logs (
            transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
        ) VALUES (
            p_return_transaction_id,
            v_linked_po_id,
            v_actor_id,
            CASE WHEN v_target_status = 'Brouillon' THEN 'RETURNED_TO_BROUILLON' ELSE 'CANCEL_RETURN' END,
            'VALIDATED',
            CASE WHEN v_target_status = 'Brouillon' THEN 'BROUILLON' ELSE 'CANCELLED' END,
            COALESCE(NULLIF(BTRIM(COALESCE(p_reason, '')), ''), 'Annulation Avoir'),
            jsonb_build_object('amount_reversed', v_total_return_amount, 'category', v_return_tx.category)
        );
    END IF;

    RETURN TRUE;
END;
$function$;

REVOKE ALL ON FUNCTION public._reverse_return_transaction_internal(uuid, uuid, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._reverse_return_transaction_internal(uuid, uuid, text, text, uuid) TO authenticated, service_role;

-- 3. confirm_order_delivery: staff check, driver identity lock, status/ownership check,
--    server-side item/total derivation, and clean overpayment FIFO routing
CREATE OR REPLACE FUNCTION public.confirm_order_delivery(
    p_order_id uuid,
    p_paid_amount numeric,
    p_total_amount numeric,
    p_discount numeric DEFAULT 0,
    p_driver_id uuid DEFAULT NULL::uuid,
    p_customer_id uuid DEFAULT NULL::uuid,
    p_payment_method text DEFAULT 'cash'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_actor_id UUID;
    v_order RECORD;
    v_customer_id UUID;
    v_server_gross NUMERIC(15,2) := 0;
    v_gross_total NUMERIC(15,2);
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2) := 0;
    v_invoice_debt_after NUMERIC(15,2) := 0;
    v_final_debt_after NUMERIC(15,2) := 0;
    v_excess_tx_id UUID := NULL;
    v_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_method TEXT;
    v_register_id UUID := NULL;
    v_reg_balance NUMERIC(15,2) := 0;
    v_item JSONB;
    v_product_id UUID;
    v_qty INTEGER;
    v_item_total NUMERIC(15,2);
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
        v_actor_id := CASE WHEN v_is_admin THEN COALESCE(p_driver_id, v_caller) ELSE v_caller END;
    ELSE
        v_is_admin := true;
        v_actor_id := p_driver_id;
    END IF;

    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant opérateur manquant.';
    END IF;

    v_method := COALESCE(NULLIF(TRIM(p_payment_method), ''), 'cash');
    v_doc_ref := '#FAC-' || UPPER(LEFT(REPLACE(v_tx_id::text, '-', ''), 8));

    -- Global lock hierarchy:
    -- 1. profiles -> 2. products -> 3. orders / transactions -> 4. cash_registers
    SELECT o.customer_id
    INTO v_customer_id
    FROM public.orders o
    WHERE o.id = p_order_id;

    v_customer_id := COALESCE(v_customer_id, p_customer_id);

    IF v_customer_id IS NOT NULL THEN
        SELECT ROUND(COALESCE(total_debt, 0), 2)
        INTO v_debt_before
        FROM public.profiles
        WHERE id = v_customer_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Client introuvable : %', v_customer_id;
        END IF;
    END IF;

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT (elem->>'product_id')::UUID
        FROM public.orders o,
             LATERAL jsonb_array_elements(COALESCE(o.items, '[]'::jsonb)) elem
        WHERE o.id = p_order_id
          AND elem->>'product_id' IS NOT NULL
          AND elem->>'product_id' ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande introuvable : %', p_order_id;
    END IF;

    IF v_order.status = 'delivered' THEN
        RAISE EXCEPTION 'Commande déjà livrée — écriture déjà enregistrée.';
    END IF;

    IF v_order.status = 'cancelled' THEN
        RAISE EXCEPTION 'Impossible de livrer une commande annulée.';
    END IF;

    IF v_order.status NOT IN ('confirmed', 'delivering') THEN
        RAISE EXCEPTION 'Statut commande invalide (%) : confirmation préalable requise.', v_order.status;
    END IF;

    IF v_caller IS NOT NULL AND NOT v_is_admin AND v_order.driver_id IS NOT NULL AND v_order.driver_id IS DISTINCT FROM v_caller THEN
        RAISE EXCEPTION 'Accès refusé : cette commande est assignée à un autre livreur.';
    END IF;

    v_customer_id := COALESCE(v_order.customer_id, p_customer_id);
    IF v_customer_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant client requis.';
    END IF;

    -- Derive authoritative gross total server-side from order items / stored order total
    SELECT ROUND(COALESCE(SUM(COALESCE((elem->>'total_price')::NUMERIC, 0)), 0), 2)
    INTO v_server_gross
    FROM jsonb_array_elements(COALESCE(v_order.items, '[]'::jsonb)) elem;

    v_gross_total := COALESCE(NULLIF(v_server_gross, 0), ROUND(GREATEST(0, COALESCE(v_order.total_amount, 0)), 2));
    IF v_gross_total <= 0 AND COALESCE(p_total_amount, 0) > 0 AND v_is_admin THEN
        v_gross_total := ROUND(p_total_amount, 2);
    END IF;

    v_discount := ROUND(GREATEST(0, LEAST(COALESCE(p_discount, 0), v_gross_total)), 2);
    v_net_total := ROUND(GREATEST(0, v_gross_total - v_discount), 2);
    v_paid := ROUND(GREATEST(0, COALESCE(p_paid_amount, 0)), 2);

    IF v_paid > ROUND(v_debt_before + v_net_total, 2) THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).',
            v_paid, ROUND(v_debt_before + v_net_total, 2);
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);

    IF v_paid > 0 AND v_method IN ('cash', 'Espèces') THEN
        IF NOT v_is_admin THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE type = 'admin'
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour encaisser en espèces.';
        END IF;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        source, notes, discount, order_id, payment_method, created_at
    ) VALUES (
        v_tx_id, 'sale', v_customer_id, 'customer', v_net_total, v_invoice_paid,
        v_debt_before, v_invoice_debt_after, v_actor_id, v_actor_id, v_register_id,
        'order_delivery', 'Order Delivery #' || substring(p_order_id::text FROM 1 FOR 8),
        v_discount, p_order_id, v_method, NOW()
    );

    IF v_order.items IS NOT NULL AND jsonb_typeof(v_order.items) = 'array' THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(v_order.items)
        LOOP
            v_product_id := NULL;
            IF NULLIF(v_item->>'product_id', '') IS NOT NULL THEN
                v_product_id := (v_item->>'product_id')::UUID;
            END IF;

            v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INTEGER;
            v_item_total := ROUND(COALESCE((v_item->>'total_price')::NUMERIC, 0), 2);
            v_unit_price := ROUND(COALESCE(
                NULLIF((v_item->>'unit_price')::NUMERIC, 0),
                CASE WHEN v_qty > 0 THEN v_item_total / v_qty ELSE 0 END
            ), 2);
            v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);

            IF v_qty > 0 THEN
                INSERT INTO public.transaction_items (
                    transaction_id, product_id, product_name, quantity,
                    unit_price, discount_percent, total_price, product_brand, product_reference
                ) VALUES (
                    v_tx_id,
                    v_product_id,
                    COALESCE(NULLIF(v_item->>'product_name', ''), NULLIF(v_item->>'name', ''), 'Unknown'),
                    v_qty,
                    v_unit_price,
                    v_disc_pct,
                    v_item_total,
                    NULLIF(COALESCE(v_item->>'brand', v_item->>'product_brand'), ''),
                    NULLIF(COALESCE(v_item->>'reference', v_item->>'product_reference'), '')
                );
            END IF;
        END LOOP;
    END IF;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            v_customer_id, 'customer', v_excess_paid, v_method, v_actor_id,
            v_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    UPDATE public.orders
    SET status = 'delivered',
        paid_amount = v_paid,
        total_amount = v_gross_total,
        driver_id = COALESCE(v_order.driver_id, v_actor_id),
        delivered_at = NOW(),
        delivered_by = v_actor_id
    WHERE id = p_order_id;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'order_id', p_order_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'excess_payment_id', v_excess_tx_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.confirm_order_delivery(uuid, numeric, numeric, numeric, uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_order_delivery(uuid, numeric, numeric, numeric, uuid, uuid, text) TO authenticated, service_role;

-- 4. add_cash_transaction: enforce open register & ownership for non-admin, add optional force_null_type / expense_category_id
DROP FUNCTION IF EXISTS public.add_cash_transaction(uuid, numeric, boolean, text, text, uuid);
CREATE OR REPLACE FUNCTION public.add_cash_transaction(
    arg_register_id uuid,
    arg_amount numeric,
    arg_is_inflow boolean,
    arg_title text,
    arg_category text,
    arg_order_id uuid DEFAULT NULL::uuid,
    arg_force_null_type boolean DEFAULT false,
    arg_expense_category_id uuid DEFAULT NULL::uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
#variable_conflict use_column
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_reg RECORD;
    v_clean_amount NUMERIC(15,2);
    v_txn_id UUID;
    v_type TEXT;
    v_category TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
    ELSE
        v_is_admin := true;
    END IF;

    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant de l''opération de caisse doit être supérieur à zéro.';
    END IF;

    SELECT id, driver_id, COALESCE(type, 'driver') AS reg_type, COALESCE(is_closed, false) AS is_closed, COALESCE(status, 'open') AS status
    INTO v_reg
    FROM public.cash_registers
    WHERE id = arg_register_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Caisse introuvable.';
    END IF;

    IF v_reg.is_closed OR v_reg.status != 'open' THEN
        RAISE EXCEPTION 'La caisse sélectionnée est clôturée.';
    END IF;

    IF v_caller IS NOT NULL AND NOT v_is_admin THEN
        IF v_reg.driver_id IS DISTINCT FROM v_caller OR v_reg.reg_type = 'admin' THEN
            RAISE EXCEPTION 'Accès refusé : vous ne pouvez agir que sur votre propre caisse ouverte.';
        END IF;
    END IF;

    IF COALESCE(arg_force_null_type, false) THEN
        v_type := NULL;
        v_category := NULLIF(BTRIM(COALESCE(arg_category, '')), '');
    ELSE
        v_category := arg_category;
        IF arg_category IN (
            'sale', 'delivery', 'expense', 'food', 'money income',
            'transfer_out', 'transfer_in', 'purchase', 'supplier_payment',
            'customer_payment', 'sale_return', 'purchase_return', 'fuel'
        ) THEN
            v_type := arg_category;
        ELSE
            v_type := NULL;
        END IF;
    END IF;

    INSERT INTO public.cash_transactions (
        register_id, title, amount, is_inflow, type, category, timestamp, order_id, expense_category_id
    ) VALUES (
        arg_register_id,
        COALESCE(NULLIF(arg_title, ''), 'Opération de caisse'),
        v_clean_amount,
        arg_is_inflow,
        v_type,
        v_category,
        NOW(),
        arg_order_id,
        arg_expense_category_id
    ) RETURNING id INTO v_txn_id;

    RETURN v_txn_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.add_cash_transaction(uuid, numeric, boolean, text, text, uuid, boolean, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_cash_transaction(uuid, numeric, boolean, text, text, uuid, boolean, uuid) TO authenticated, service_role;

-- 5. register_customer_payment / register_supplier_payment / _allocate_excess_payment_fifo:
--    force actor = auth.uid() for non-admin, validate party role & register ownership
CREATE OR REPLACE FUNCTION public.register_customer_payment(
    p_customer_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_actor_id UUID;
    v_clean_amount NUMERIC(15,2);
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_party_role TEXT;
    v_transaction_id UUID := gen_random_uuid();
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
        v_actor_id := CASE WHEN v_is_admin THEN COALESCE(p_user_id, v_caller) ELSE v_caller END;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du paiement doit être supérieur à zéro.';
    END IF;

    SELECT ROUND(COALESCE(total_debt, 0), 2), role
    INTO v_current_debt, v_party_role
    FROM public.profiles
    WHERE id = p_customer_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_role IS DISTINCT FROM 'customer' THEN
        RAISE EXCEPTION 'Client introuvable ou rôle invalide : %', p_customer_id;
    END IF;

    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, payment_method, notes, created_by, driver_id, created_at
    ) VALUES (
        v_transaction_id, 'customer_payment', p_customer_id, 'customer',
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        p_method, p_notes, v_actor_id, v_actor_id, NOW()
    );

    RETURN v_transaction_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.register_customer_payment(uuid, numeric, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_customer_payment(uuid, numeric, text, text, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.register_supplier_payment(
    p_supplier_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_actor_id UUID;
    v_clean_amount NUMERIC(15,2);
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_party_role TEXT;
    v_transaction_id UUID := gen_random_uuid();
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
        v_actor_id := CASE WHEN v_is_admin THEN COALESCE(p_user_id, v_caller) ELSE v_caller END;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du paiement doit être supérieur à zéro.';
    END IF;

    SELECT ROUND(COALESCE(total_debt, 0), 2), role
    INTO v_current_debt, v_party_role
    FROM public.profiles
    WHERE id = p_supplier_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_role IS DISTINCT FROM 'supplier' THEN
        RAISE EXCEPTION 'Fournisseur introuvable ou rôle invalide : %', p_supplier_id;
    END IF;

    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, payment_method, notes, created_by, driver_id, created_at
    ) VALUES (
        v_transaction_id, 'supplier_payment', p_supplier_id, 'supplier',
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        p_method, p_notes, v_actor_id, v_actor_id, NOW()
    );

    RETURN v_transaction_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.register_supplier_payment(uuid, numeric, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_supplier_payment(uuid, numeric, text, text, uuid) TO authenticated, service_role;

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
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_actor_id UUID;
    v_reg_driver UUID;
    v_reg_type TEXT;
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
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
        v_actor_id := CASE WHEN v_is_admin THEN COALESCE(p_actor_id, v_caller) ELSE v_caller END;
        IF NOT v_is_admin AND p_register_id IS NOT NULL THEN
            SELECT driver_id, COALESCE(type, 'driver')
            INTO v_reg_driver, v_reg_type
            FROM public.cash_registers
            WHERE id = p_register_id;
            IF NOT FOUND OR v_reg_driver IS DISTINCT FROM v_caller OR v_reg_type = 'admin' THEN
                RAISE EXCEPTION 'Accès refusé : caisse non autorisée.';
            END IF;
        END IF;
    ELSE
        v_actor_id := p_actor_id;
    END IF;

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
            v_actor_id,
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

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, cash_register_id,
        parent_transaction_id, source, notes, payment_method, created_at
    ) VALUES (
        v_pay_tx_id, v_pay_cat, p_party_id, p_party_type,
        v_excess, v_excess, v_cur_debt, v_new_debt,
        v_actor_id, v_actor_id, p_register_id,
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

REVOKE ALL ON FUNCTION public._allocate_excess_payment_fifo(uuid, text, numeric, text, uuid, uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._allocate_excess_payment_fifo(uuid, text, numeric, text, uuid, uuid, uuid, text) TO authenticated, service_role;

-- 6. Identity-scoped Read RPCs
CREATE OR REPLACE FUNCTION public.get_today_sales_details(
    p_driver_id uuid,
    p_target_date date
)
RETURNS TABLE(id uuid, type text, reference text, customer_name text, total_amount numeric, amount_paid numeric, remaining_debt numeric, created_at timestamp with time zone)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        IF NOT public._is_admin_caller() AND p_driver_id IS DISTINCT FROM v_caller THEN
            RAISE EXCEPTION 'Accès refusé : consultation des ventes d''un autre livreur interdite.';
        END IF;
    END IF;

    RETURN QUERY
    SELECT
        tgr.id,
        tgr.category AS type,
        LEFT(tgr.id::TEXT, 8) AS reference,
        COALESCE(p.name, 'Client Inconnu') AS customer_name,
        ROUND(tgr.gross_revenue, 2)::NUMERIC AS total_amount,
        ROUND(COALESCE(tgr.amount_paid, 0), 2)::NUMERIC AS amount_paid,
        ROUND(COALESCE(tgr.debt_after, 0), 2)::NUMERIC AS remaining_debt,
        tgr.created_at
    FROM public.transaction_gross_revenue tgr
    LEFT JOIN public.profiles p ON tgr.party_id = p.id AND tgr.party_type = 'customer'
    WHERE (tgr.created_by = p_driver_id OR tgr.driver_id = p_driver_id)
      AND (tgr.created_at AT TIME ZONE 'Africa/Algiers')::DATE = p_target_date
    ORDER BY tgr.created_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_today_sales_details(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_today_sales_details(uuid, date) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_driver_timeframe_stats(
    p_driver_id uuid,
    p_timeframe text,
    p_local_now timestamp with time zone
)
RETURNS TABLE(total_sales_value numeric, order_count bigint, average_order_value numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_start_date TIMESTAMPTZ;
    v_local_tz TEXT := 'Africa/Algiers';
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        IF NOT public._is_admin_caller() AND p_driver_id IS DISTINCT FROM v_caller THEN
            RAISE EXCEPTION 'Accès refusé : statistiques d''un autre livreur interdites.';
        END IF;
    END IF;

    IF p_timeframe = 'daily' THEN
        v_start_date := date_trunc('day', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz;
    ELSIF p_timeframe = 'weekly' THEN
        v_start_date := date_trunc('day', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz
                        - ((EXTRACT(DOW FROM p_local_now AT TIME ZONE v_local_tz)::int + 1) % 7) * INTERVAL '1 day';
    ELSIF p_timeframe = 'monthly' THEN
        v_start_date := date_trunc('month', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz;
    ELSE
        RAISE EXCEPTION 'Invalid timeframe: %', p_timeframe;
    END IF;

    RETURN QUERY
    SELECT
        ROUND(COALESCE(SUM(tgr.gross_revenue), 0), 2)::NUMERIC AS total_sales_value,
        COUNT(*) FILTER (WHERE tgr.category = 'sale')::BIGINT AS order_count,
        CASE
            WHEN COUNT(*) FILTER (WHERE tgr.category = 'sale') > 0
                THEN ROUND(SUM(tgr.gross_revenue) / COUNT(*) FILTER (WHERE tgr.category = 'sale'), 2)::NUMERIC
            ELSE 0::NUMERIC
        END AS average_order_value
    FROM public.transaction_gross_revenue tgr
    WHERE (tgr.created_by = p_driver_id OR tgr.driver_id = p_driver_id)
      AND tgr.created_at >= v_start_date
      AND tgr.created_at <= p_local_now;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_driver_timeframe_stats(uuid, text, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_driver_timeframe_stats(uuid, text, timestamp with time zone) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_user_cash_balance(arg_user_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_role TEXT;
    v_total NUMERIC(15,2) := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
        END IF;
        IF NOT public._is_admin_caller() AND arg_user_id IS DISTINCT FROM v_caller THEN
            RAISE EXCEPTION 'Accès refusé : consultation du solde d''un autre utilisateur interdite.';
        END IF;
    END IF;

    SELECT role INTO v_role FROM public.profiles WHERE id = arg_user_id;

    IF v_role = 'admin' THEN
        SELECT ROUND(
            COALESCE(r.opening_balance, 0) +
            COALESCE((
                SELECT SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END)
                FROM public.cash_transactions t
                WHERE t.register_id = r.id
            ), 0),
            2
        )
        INTO v_total
        FROM public.cash_registers r
        WHERE r.type = 'admin'
          AND r.is_closed = false
        ORDER BY r.created_at ASC
        LIMIT 1;

        RETURN COALESCE(v_total, 0.00);
    END IF;

    SELECT ROUND(COALESCE(SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END), 0), 2)
    INTO v_total
    FROM public.cash_transactions t
    JOIN public.cash_registers r ON t.register_id = r.id
    WHERE r.driver_id = arg_user_id;

    RETURN COALESCE(v_total, 0.00);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_user_cash_balance(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_user_cash_balance(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_transfer_target_registers()
RETURNS TABLE(register_id uuid, driver_id uuid, driver_name text, driver_role text, register_date date)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
BEGIN
    IF v_caller_id IS NULL OR NOT public._is_staff_caller() THEN
        RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
    END IF;

    RETURN QUERY
    SELECT
        r.id AS register_id,
        r.driver_id,
        p.name AS driver_name,
        p.role AS driver_role,
        r.date AS register_date
    FROM public.cash_registers r
    JOIN public.profiles p ON p.id = r.driver_id
    WHERE r.is_closed = false
      AND COALESCE(r.status, 'open') = 'open'
      AND r.driver_id IS DISTINCT FROM v_caller_id
    ORDER BY (CASE WHEN p.role = 'admin' THEN 0 ELSE 1 END), p.name;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_transfer_target_registers() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_transfer_target_registers() TO authenticated, service_role;

-- 7. RLS Lockdown on cash_registers, cash_transactions, transactions, transaction_items, orders, cost tables
DROP POLICY IF EXISTS "Drivers can create their own open driver registers" ON public.cash_registers;
DROP POLICY IF EXISTS "Drivers can insert cash transactions into own open registers" ON public.cash_transactions;

-- Transactions & transaction_items: drop customer writes and all non-admin UPDATE/DELETE
DROP POLICY IF EXISTS "Users can insert own transactions" ON public.transactions;
DROP POLICY IF EXISTS "Users can update own transactions" ON public.transactions;
DROP POLICY IF EXISTS "Drivers can update their own transactions" ON public.transactions;
DROP POLICY IF EXISTS "Drivers can insert their own transactions" ON public.transactions;
CREATE POLICY "Staff can insert own transactions"
    ON public.transactions FOR INSERT
    TO authenticated
    WITH CHECK (public._is_staff_caller() AND created_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Users can insert items for own transactions" ON public.transaction_items;
DROP POLICY IF EXISTS "Drivers can update their own transaction items" ON public.transaction_items;
DROP POLICY IF EXISTS "Drivers can insert their own transaction items" ON public.transaction_items;
CREATE POLICY "Staff can insert items for own transactions"
    ON public.transaction_items FOR INSERT
    TO authenticated
    WITH CHECK (
        public._is_staff_caller()
        AND EXISTS (
            SELECT 1 FROM public.transactions t
            WHERE t.id = transaction_items.transaction_id
              AND t.created_by = (SELECT auth.uid())
        )
    );

-- Orders: lock DELETE to Admin only, restrict INSERT to customer own pending or staff,
-- and enforce server-side guard on UPDATE so drivers/customers cannot alter delivered/cancelled orders
DROP POLICY IF EXISTS "Users can create own orders" ON public.orders;
DROP POLICY IF EXISTS "Users can update own orders" ON public.orders;
DROP POLICY IF EXISTS "Admins can delete orders" ON public.orders;

CREATE POLICY "Authenticated create own or staff orders"
    ON public.orders FOR INSERT
    TO authenticated
    WITH CHECK (
        public._is_admin_caller()
        OR (public._is_staff_caller() AND (seller_id = (SELECT auth.uid()) OR driver_id = (SELECT auth.uid())))
        OR (customer_id = (SELECT auth.uid()) AND COALESCE(status, 'pending') = 'pending' AND driver_id IS NULL)
    );

CREATE POLICY "Staff or owner update non-final orders"
    ON public.orders FOR UPDATE
    TO authenticated
    USING (
        public._is_admin_caller()
        OR (
            COALESCE(status, 'pending') NOT IN ('delivered', 'cancelled')
            AND (
                customer_id = (SELECT auth.uid())
                OR driver_id = (SELECT auth.uid())
                OR seller_id = (SELECT auth.uid())
            )
        )
    )
    WITH CHECK (
        public._is_admin_caller()
        OR (
            customer_id = (SELECT auth.uid())
            OR driver_id = (SELECT auth.uid())
            OR seller_id = (SELECT auth.uid())
        )
    );

CREATE POLICY "Admins can delete orders"
    ON public.orders FOR DELETE
    TO authenticated
    USING (public._is_admin_caller());

CREATE OR REPLACE FUNCTION public.trg_protect_orders_mutation_fn()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
BEGIN
    IF current_user IN ('authenticated', 'anon') AND NOT public._is_admin_caller() THEN
        IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent supprimer des commandes.';
        ELSIF TG_OP = 'UPDATE' THEN
            IF OLD.status IN ('delivered', 'cancelled') THEN
                RAISE EXCEPTION 'Modification interdite : commande déjà finalisée (%).', OLD.status;
            END IF;
            IF NEW.status IS DISTINCT FROM OLD.status AND NOT public._is_staff_caller() THEN
                IF NOT (OLD.customer_id = (SELECT auth.uid()) AND OLD.status = 'pending' AND NEW.status = 'cancelled') THEN
                    RAISE EXCEPTION 'Accès refusé : transition de statut non autorisée.';
                END IF;
            END IF;
            IF NEW.delivered_at IS DISTINCT FROM OLD.delivered_at OR NEW.delivered_by IS DISTINCT FROM OLD.delivered_by THEN
                RAISE EXCEPTION 'Accès refusé : utilisez la validation atomique de livraison.';
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_protect_orders_mutation ON public.orders;
CREATE TRIGGER trg_protect_orders_mutation
    BEFORE UPDATE OR DELETE ON public.orders
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_protect_orders_mutation_fn();

-- Cost tables: Admin-only SELECT (remove driver read access to FIFO batch unit costs)
DROP POLICY IF EXISTS "Staff and admins can view inventory batches" ON public.inventory_batches;
CREATE POLICY "Admins can view inventory batches"
    ON public.inventory_batches FOR SELECT
    TO authenticated
    USING (public._is_admin_caller());

DROP POLICY IF EXISTS "Staff and admins can view inventory consumptions" ON public.inventory_consumptions;
CREATE POLICY "Admins can view inventory consumptions"
    ON public.inventory_consumptions FOR SELECT
    TO authenticated
    USING (public._is_admin_caller());

DROP POLICY IF EXISTS "Staff read purchase deficit absorptions" ON public.purchase_deficit_absorptions;
CREATE POLICY "Admins read purchase deficit absorptions"
    ON public.purchase_deficit_absorptions FOR SELECT
    TO authenticated
    USING (public._is_admin_caller());

-- 8. Pre-orders ownership enforcement + cost masking for non-admin
CREATE OR REPLACE FUNCTION public.can_user_access_pre_order(
    p_type text,
    p_created_by uuid,
    p_visible_to_drivers boolean DEFAULT false,
    p_action text DEFAULT 'SELECT'::text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
    v_action TEXT := UPPER(COALESCE(BTRIM(p_action), 'SELECT'));
    v_type TEXT := LOWER(COALESCE(BTRIM(p_type), ''));
    v_global_driver_view BOOLEAN := false;
    v_creator_is_admin BOOLEAN := false;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        RETURN false;
    END IF;

    SELECT role INTO v_role
    FROM public.profiles
    WHERE id = v_uid
      AND COALESCE(is_active, true) = true;

    IF v_role = 'admin' THEN
        RETURN true;
    END IF;

    IF v_role IS DISTINCT FROM 'driver' THEN
        RETURN false;
    END IF;

    IF v_type = 'bon_commande' THEN
        IF v_action IN ('INSERT', 'UPDATE', 'DELETE') THEN
            RETURN (p_created_by = v_uid OR (v_action = 'INSERT' AND p_created_by IS NULL));
        END IF;
        RETURN (p_created_by = v_uid);
    END IF;

    IF v_type = 'devis' THEN
        IF v_action = 'INSERT' THEN
            RETURN (p_created_by IS NULL OR p_created_by = v_uid);
        END IF;

        IF v_action IN ('UPDATE', 'DELETE') THEN
            RETURN (p_created_by = v_uid);
        END IF;

        IF p_created_by = v_uid THEN
            RETURN true;
        END IF;

        IF p_created_by IS NULL THEN
            v_creator_is_admin := true;
        ELSE
            SELECT EXISTS (
                SELECT 1 FROM public.profiles cr
                WHERE cr.id = p_created_by AND cr.role = 'admin'
            ) INTO v_creator_is_admin;
        END IF;

        IF NOT v_creator_is_admin THEN
            RETURN false;
        END IF;

        IF COALESCE(p_visible_to_drivers, false) THEN
            RETURN true;
        END IF;

        SELECT EXISTS (
            SELECT 1 FROM public.company_settings cs
            WHERE COALESCE(cs.drivers_can_view_admin_proformas, false) = true
        ) INTO v_global_driver_view;

        RETURN v_global_driver_view;
    END IF;

    RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION public.can_user_access_pre_order(text, uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_user_access_pre_order(text, uuid, boolean, text) TO authenticated, service_role;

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
        IF NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'UPDATE') THEN
            RAISE EXCEPTION 'Accès refusé : vous ne pouvez convertir que vos propres documents.';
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

REVOKE ALL ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) TO authenticated, service_role;

-- Mask buying_price / fifo_avg_cost for non-admin in get_purchase_bootstrap
CREATE OR REPLACE FUNCTION public.get_purchase_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_suppliers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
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
            'buying_price', CASE WHEN v_is_admin THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE 0 END,
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true),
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
      AND COALESCE(cr.status, 'open') = 'open'
      AND (v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'suppliers', v_suppliers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_purchase_bootstrap() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap() TO authenticated, service_role;

-- Mask buying_price + enforce driver creator ownership in get_pre_orders_workspace
CREATE OR REPLACE FUNCTION public.get_pre_orders_workspace(
    p_type text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50,
    p_include_lookups boolean DEFAULT true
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
    v_global_driver_view BOOLEAN := false;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_tx_prefix TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_today_dz DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_status TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_include_lookups BOOLEAN := COALESCE(p_include_lookups, true);

    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_parties JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller;

        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    SELECT COALESCE(bool_or(COALESCE(drivers_can_view_admin_proformas, false)), false)
    INTO v_global_driver_view
    FROM public.company_settings;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type de document invalide : %. Attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            po.id,
            po.type,
            po.party_id,
            po.party_type,
            po.status,
            ROUND(COALESCE(po.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(po.discount, 0), 2) AS discount,
            po.notes,
            po.valid_until,
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            COALESCE(po.visible_to_drivers, false) AS visible_to_drivers,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            COALESCE(cb.role, 'admin') AS created_by_role,
            (
                v_is_admin
                OR (po.created_by = v_caller AND po.status IS DISTINCT FROM 'Converti')
            ) AS can_edit,
            (
                v_is_admin
                OR (po.created_by = v_caller AND po.status IS DISTINCT FROM 'Converti')
            ) AS can_delete,
            CASE
                WHEN po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            ROUND(COALESCE(tx.amount_paid, 0), 2) AS converted_amount_paid,
            COALESCE(tx.is_cancelled, false) AS converted_is_cancelled,
            (
                po.valid_until IS NOT NULL
                AND (po.valid_until AT TIME ZONE 'Africa/Algiers')::DATE < v_today_dz
                AND po.status IN ('Brouillon', 'Envoyé', 'Confirmé')
            ) AS is_expired,
            COALESCE((
                SELECT COUNT(*)::INT
                FROM public.pre_order_items cnt_i
                WHERE cnt_i.pre_order_id = po.id
            ), 0) AS items_count
        FROM public.pre_orders po
        JOIN public.profiles p ON p.id = po.party_id AND p.role = v_expected_role
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        LEFT JOIN public.transactions tx ON tx.id = po.converted_transaction_id
        WHERE po.type = v_type
          AND po.party_type = v_expected_role
          AND (
              v_caller IS NULL
              OR v_is_admin
              OR public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'SELECT')
          )
          AND (v_utc_start IS NULL OR po.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR po.created_at < v_utc_end)
          AND (p_party_id IS NULL OR po.party_id = p_party_id)
          AND (
              v_search IS NULL
              OR po.id::text ILIKE '%' || v_search || '%'
              OR (v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#' || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous'
           OR (v_status = 'Expirés' AND bf.is_expired)
           OR (v_status = 'En attente' AND bf.status IN ('Brouillon', 'Envoyé', 'Confirmé'))
           OR bf.status = v_status
    ),
    paged AS (
        SELECT *
        FROM status_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_count', COUNT(*),
                'open_count', COUNT(*) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')),
                'open_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')), 0), 2),
                'confirmed_count', COUNT(*) FILTER (WHERE status = 'Confirmé'),
                'confirmed_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Confirmé'), 0), 2),
                'converted_count', COUNT(*) FILTER (WHERE status = 'Converti'),
                'converted_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Converti'), 0), 2),
                'expired_count', COUNT(*) FILTER (WHERE is_expired),
                'cancelled_refused_count', COUNT(*) FILTER (WHERE status IN ('Refusé', 'Annulé')),
                'conversion_rate', CASE
                    WHEN COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')) > 0 THEN
                        ROUND(
                            (COUNT(*) FILTER (WHERE status = 'Converti')::NUMERIC * 100.0)
                            / COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')),
                            1
                        )
                    ELSE 0
                END
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM status_filtered),
        ROUND(COALESCE((SELECT SUM(total_amount) FROM status_filtered), 0), 2),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'type', p.type,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'status', p.status,
                    'total_amount', p.total_amount,
                    'discount', p.discount,
                    'notes', p.notes,
                    'valid_until', p.valid_until,
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'visible_to_drivers', p.visible_to_drivers,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'created_by_role', p.created_by_role,
                    'can_edit', p.can_edit,
                    'can_delete', p.can_delete,
                    'converted_doc_ref', p.converted_doc_ref,
                    'converted_amount_paid', p.converted_amount_paid,
                    'converted_is_cancelled', p.converted_is_cancelled,
                    'is_expired', p.is_expired,
                    'items_count', p.items_count,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', poi.id,
                                'pre_order_id', poi.pre_order_id,
                                'product_id', poi.product_id,
                                'product_name', poi.product_name,
                                'product_brand', poi.product_brand,
                                'product_reference', poi.product_reference,
                                'quantity', poi.quantity,
                                'unit_price', ROUND(COALESCE(poi.unit_price, 0), 2),
                                'discount_percent', ROUND(COALESCE(poi.discount_percent, 0), 2),
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2)
                            )
                            ORDER BY poi.id ASC
                        )
                        FROM public.pre_order_items poi
                        WHERE poi.pre_order_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    IF v_include_lookups THEN
        SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
                'id', p.id,
                'name', COALESCE(p.name, p.email, 'Tiers'),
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
                'role', p.role
            )
            ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
        ), '[]'::jsonb)
        INTO v_parties
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        WHERE p.role = v_expected_role;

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
                'buying_price', CASE WHEN v_is_admin THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE 0 END,
                'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
                'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
                'stock_actuel', COALESCE(pr.stock_actuel, 0),
                'stock_minimum', COALESCE(pr.stock_minimum, 10),
                'is_active', COALESCE(pr.is_active, true)
            )
            ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
        ), '[]'::jsonb)
        INTO v_products
        FROM public.products pr
        LEFT JOIN public.categories c ON c.id = pr.category_id
        WHERE COALESCE(pr.is_active, true) = true;
    END IF;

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
      AND (v_caller IS NULL OR v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'drivers_can_view_admin_proformas', v_global_driver_view,
        'items', v_items,
        'parties', v_parties,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer, boolean) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
