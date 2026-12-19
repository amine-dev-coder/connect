-- ============================================================================
-- Parity Fix: Safe Retour en Brouillon & Cancellation for Avoirs
-- 1. Extract shared _reverse_return_transaction_internal(...) used by BOTH
--    cancel_return_transaction (status -> 'Annulé') and
--    execute_retour_en_brouillon (status -> 'Brouillon' for sale_return/purchase_return).
-- 2. Enforce cash register balance check on purchase_return cash reversal.
-- 3. Restore single parent original_transaction_id onto pre_orders when returning
--    to Brouillon so origin doc ref (#FAC- / #ACH-) stays intact cleanly.
-- 4. Update get_avoirs_workspace origin_doc_ref for single-origin Brouillons.
-- ============================================================================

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
    v_caller_role TEXT := 'admin';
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
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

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

    -- Reversal of FIFO batches / consumptions & parent returned_quantity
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

    -- Cancel any associated supplier return_variance P&L entry
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id
    WHERE parent_transaction_id = p_return_transaction_id
      AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false;

    -- Reverse any parent invoice amount_paid allocations logged by AVOIR_SETTLEMENT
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

    -- Cash reversal (if settled in cash)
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

    -- Mark return transaction cancelled (trg_update_profile_debt reverts debt once)
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id,
        cancellation_reason = NULLIF(BTRIM(COALESCE(p_reason, '')), ''),
        amount_paid = 0,
        debt_after = debt_before
    WHERE id = p_return_transaction_id;

    -- Locate linked pre_order row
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

REVOKE ALL ON FUNCTION public._reverse_return_transaction_internal(uuid, uuid, text, text, uuid) FROM PUBLIC;

-- Public cancel_return_transaction now delegates cleanly to shared helper -> 'Annulé'
CREATE OR REPLACE FUNCTION public.cancel_return_transaction(
    p_return_transaction_id uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RETURN public._reverse_return_transaction_internal(
        p_return_transaction_id,
        p_user_id,
        'Annulé',
        'Annulation Avoir',
        NULL
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.cancel_return_transaction(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_return_transaction(uuid, uuid) TO service_role;

-- Update execute_retour_en_brouillon to support sale_return & purchase_return atomically!
CREATE OR REPLACE FUNCTION public.execute_retour_en_brouillon(
    p_pre_order_id uuid,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_pre_order RECORD;
    v_transaction RECORD;
    v_item RECORD;
    v_consumption RECORD;
    v_batch_count INT;
    v_caller UUID;
    v_caller_role TEXT;
    v_actor_id UUID;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RETURN json_build_object('success', false, 'message', 'Accès refusé.');
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    SELECT * INTO v_pre_order
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Document introuvable.');
    END IF;

    IF v_pre_order.converted_transaction_id IS NULL THEN
        RETURN json_build_object('success', false, 'message', 'Ce document n''a pas de transaction validée.');
    END IF;

    IF v_pre_order.type IN ('avoir_client', 'avoir_fournisseur') AND v_pre_order.status IS DISTINCT FROM 'Validé' THEN
        RETURN json_build_object('success', false, 'message', 'Seul un avoir validé peut être retourné en brouillon.');
    END IF;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = v_pre_order.converted_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Transaction liée introuvable.');
    END IF;

    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction liée est déjà annulée.');
    END IF;

    -- Full atomic reversal for Avoirs (supports both debt and cash returns!)
    IF v_transaction.category IN ('sale_return', 'purchase_return') THEN
        BEGIN
            PERFORM public._reverse_return_transaction_internal(
                v_transaction.id,
                v_actor_id,
                'Brouillon',
                COALESCE(NULLIF(BTRIM(COALESCE(p_reason, '')), ''), 'Retourné en brouillon manuellement'),
                p_pre_order_id
            );
            RETURN json_build_object('success', true, 'message', 'Avoir annulé et retourné en brouillon avec succès.');
        EXCEPTION WHEN OTHERS THEN
            RETURN json_build_object('success', false, 'message', SQLERRM);
        END;
    END IF;

    -- Existing sale / purchase (Proforma / Bon de Commande) reversal
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = v_transaction.party_id
    FOR UPDATE;

    IF COALESCE(v_transaction.amount_paid, 0) > 0 THEN
        RETURN json_build_object('success', false, 'message', 'La transaction a des paiements actifs. Annulez-les d''abord.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.transaction_items
        WHERE transaction_id = v_transaction.id AND COALESCE(returned_quantity, 0) > 0
    ) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction possède des retours (Avoirs) actifs. Annulez-les d''abord.');
    END IF;

    IF v_transaction.category = 'sale' THEN
        SELECT COUNT(*) INTO v_batch_count
        FROM public.inventory_consumptions ic
        JOIN public.inventory_batches ib ON ic.batch_id = ib.id
        WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id)
          AND (ib.remaining_quantity + ic.quantity_consumed) < ib.original_quantity;

        IF v_batch_count > 0 THEN
            RETURN json_build_object('success', false, 'message', 'Impossible de retourner en brouillon : certains lots consommés ont été modifiés ultérieurement.');
        END IF;

        FOR v_item IN
            SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id FOR UPDATE
        LOOP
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

            DELETE FROM public.inventory_consumptions WHERE transaction_item_id = v_item.id;
            DELETE FROM public.inventory_batches WHERE transaction_item_id = v_item.id AND original_quantity < 0;
        END LOOP;

    ELSIF v_transaction.category = 'purchase' THEN
        SELECT COUNT(*) INTO v_batch_count
        FROM public.inventory_batches
        WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id)
          AND remaining_quantity < original_quantity;

        IF v_batch_count > 0 THEN
            RETURN json_build_object('success', false, 'message', 'Impossible de retourner en brouillon : des produits de cet achat ont déjà été consommés.');
        END IF;

        FOR v_item IN
            SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id FOR UPDATE
        LOOP
            DELETE FROM public.inventory_batches WHERE transaction_item_id = v_item.id;
        END LOOP;
    END IF;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id,
        cancellation_reason = p_reason,
        notes = COALESCE(notes, '') || E'\n[Annulé et Retourné en Brouillon] Raison: ' || COALESCE(p_reason, ''),
        amount_paid = 0,
        debt_after = debt_before
    WHERE id = v_transaction.id;

    UPDATE public.pre_orders
    SET status = 'Brouillon',
        converted_transaction_id = NULL
    WHERE id = p_pre_order_id;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_transaction.id, p_pre_order_id, v_actor_id,
        'RETURNED_TO_BROUILLON', 'CONVERTED', 'CANCELLED', p_reason,
        json_build_object('amount_reversed', v_transaction.total_amount, 'category', v_transaction.category)
    );

    RETURN json_build_object('success', true, 'message', 'Retour en brouillon exécuté avec succès.');
END;
$function$;

GRANT EXECUTE ON FUNCTION public.execute_retour_en_brouillon(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.execute_retour_en_brouillon(uuid, uuid, text) TO service_role;

-- Minor refinement in get_avoirs_workspace: show #FAC- / #ACH- cleanly when single origin item exists
CREATE OR REPLACE FUNCTION public.get_avoirs_workspace(
    p_type text DEFAULT 'avoir_client'::text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_tx_prefix TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_status TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count BIGINT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_parties JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'avoir_client'));
    IF v_type NOT IN ('avoir_client', 'avoir_fournisseur') THEN
        RAISE EXCEPTION 'Type d''avoir invalide (%).', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'avoir_client' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'avoir_client' THEN '#AVR-' ELSE '#AVF-' END;
    v_tx_prefix := CASE WHEN v_type = 'avoir_client' THEN '#FAC-' ELSE '#ACH-' END;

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
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            COALESCE(
                NULLIF(po.settlement_mode, ''),
                CASE WHEN tx.payment_method = 'cash' THEN 'cash' ELSE 'debt' END,
                'debt'
            ) AS settlement_mode,
            COALESCE(po.cash_register_id, tx.cash_register_id) AS cash_register_id,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            CASE
                WHEN po.status = 'Brouillon' AND po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                WHEN tx.parent_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(tx.parent_transaction_id::text, '-', ''), 8))
                WHEN (
                    SELECT COUNT(DISTINCT oi.original_transaction_id)
                    FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) = 1 THEN (
                    SELECT v_tx_prefix || UPPER(LEFT(REPLACE(MAX(oi.original_transaction_id::text), '-', ''), 8))
                    FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                )
                WHEN EXISTS (
                    SELECT 1 FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) THEN 'Multiples (' || (
                    SELECT COUNT(DISTINCT oi.original_transaction_id)::text
                    FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) || ')'
                ELSE 'Multiples'
            END AS origin_doc_ref,
            CASE
                WHEN po.status IN ('Validé', 'Annulé') AND po.converted_transaction_id IS NOT NULL
                    THEN v_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            COALESCE((
                SELECT COUNT(*)::INT FROM public.pre_order_items cnt_i WHERE cnt_i.pre_order_id = po.id
            ), 0) AS items_count
        FROM public.pre_orders po
        JOIN public.profiles p ON p.id = po.party_id AND p.role = v_expected_role
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        LEFT JOIN public.transactions tx ON tx.id = po.converted_transaction_id
        WHERE po.type = v_type
          AND po.party_type = v_expected_role
          AND (v_utc_start IS NULL OR po.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR po.created_at < v_utc_end)
          AND (p_party_id IS NULL OR po.party_id = p_party_id)
          AND (
              v_search IS NULL
              OR po.id::text ILIKE '%' || v_search || '%'
              OR (v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(po.converted_transaction_id::text, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.original_transaction_number, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous' OR bf.status = v_status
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
                'draft_count', COUNT(*) FILTER (WHERE status = 'Brouillon'),
                'draft_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Brouillon'), 0), 2),
                'validated_count', COUNT(*) FILTER (WHERE status = 'Validé'),
                'validated_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé'), 0), 2),
                'debt_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'debt'), 0), 2),
                'cash_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'cash'), 0), 2),
                'cancelled_count', COUNT(*) FILTER (WHERE status = 'Annulé')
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
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'settlement_mode', p.settlement_mode,
                    'cash_register_id', p.cash_register_id,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'origin_doc_ref', p.origin_doc_ref,
                    'converted_doc_ref', p.converted_doc_ref,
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
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2),
                                'original_transaction_id', poi.original_transaction_id,
                                'original_transaction_item_id', poi.original_transaction_item_id,
                                'original_transaction_number', poi.original_transaction_number,
                                'original_transaction_date', poi.original_transaction_date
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

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', COALESCE(p.name, p.email, 'Tiers'),
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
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
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'parties', v_parties,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO service_role;
