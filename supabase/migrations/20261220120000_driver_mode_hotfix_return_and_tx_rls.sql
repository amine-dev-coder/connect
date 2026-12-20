-- ============================================================================
-- Migration: Driver Mode E2E Hotfix
-- Fixes:
--   1. process_return_transaction: guard v_existing_po access when p_pre_order_id IS NULL
--      (fixes SQLSTATE 55000: record "v_existing_po" is not assigned yet).
--   2. public.transactions RLS: drop "Staff can insert own transactions" so non-admins
--      cannot perform raw POST /rest/v1/transactions inserts bypassing atomic RPCs.
--   3. process_payment_allocation: add optional p_discount numeric DEFAULT 0 so
--      RecordPaymentDialog supports cash+discount and discount-only settlements
--      (amount == 0 when discount > 0) cleanly with zero cashbox touch on amount == 0.
-- ============================================================================

-- 1. Drop raw non-admin INSERT policy on public.transactions
DROP POLICY IF EXISTS "Staff can insert own transactions" ON public.transactions;

-- 2. Fix process_return_transaction (safe v_po_notes / v_po_old_status defaults)
CREATE OR REPLACE FUNCTION public.process_return_transaction(
    p_parent_transaction_id uuid,
    p_category text,
    p_party_id uuid,
    p_party_type text,
    p_driver_id uuid,
    p_register_id uuid,
    p_items jsonb,
    p_apply_to_debt boolean,
    p_pre_order_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx_id UUID;

    v_expected_role TEXT;
    v_expected_orig_category TEXT;
    v_avoir_type TEXT;
    v_avoir_prefix TEXT;

    v_return_tx_id UUID;
    v_return_item_id UUID;
    v_avoir_doc_id UUID;
    v_existing_po RECORD;
    v_po_notes TEXT := NULL;
    v_po_old_status TEXT := NULL;

    v_total_return_amount DECIMAL(15, 2) := 0;
    v_total_purchase_fifo_cost DECIMAL(15, 2) := 0;
    v_variance NUMERIC(15,2) := 0;

    v_item JSONB;
    v_orig_item_id UUID;
    v_product_id UUID;
    v_orig_qty DECIMAL(15, 2);
    v_orig_returned_qty DECIMAL(15, 2);
    v_orig_unit_price DECIMAL(15, 2);
    v_orig_disc_pct DECIMAL(15, 2);
    v_orig_total_price DECIMAL(15, 2);
    v_orig_cogs DECIMAL(15, 2);
    v_sum_lines NUMERIC(15, 2);
    v_header_ratio NUMERIC;
    v_net_unit_price DECIMAL(15, 2);

    v_return_qty DECIMAL(15, 2);
    v_return_price DECIMAL(15, 2);
    v_item_total DECIMAL(15, 2);
    v_return_cogs DECIMAL(15, 2);
    v_batch_unit_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_absorbed_total NUMERIC := 0;
    v_deficit_allocs JSONB := '[]'::jsonb;
    v_alloc_el JSONB;
    v_new_batch_id UUID;

    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;

    v_party_rec RECORD;
    v_current_debt DECIMAL(15, 2) := 0;
    v_new_debt DECIMAL(15, 2) := 0;
    v_original_tx_id UUID;
    v_orig_tx RECORD;
    v_parent_rec RECORD;
    v_alloc_share RECORD;
    v_open_unpaid NUMERIC(15,2);
    v_alloc_amt NUMERIC(15,2);
    v_prev_skip TEXT;

    v_reg_rec RECORD;
    v_final_notes TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_driver_id;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('tx_req:' || v_req_id));
        SELECT id INTO v_existing_tx_id
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            RETURN v_existing_tx_id;
        END IF;
    END IF;

    IF p_category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Catégorie de retour invalide : %', p_category;
    END IF;

    v_expected_role := CASE WHEN p_category = 'sale_return' THEN 'customer' ELSE 'supplier' END;
    v_expected_orig_category := CASE WHEN p_category = 'sale_return' THEN 'sale' ELSE 'purchase' END;
    v_avoir_type := CASE WHEN p_category = 'sale_return' THEN 'avoir_client' ELSE 'avoir_fournisseur' END;
    v_avoir_prefix := CASE WHEN p_category = 'sale_return' THEN '#AVR-' ELSE '#AVF-' END;

    IF p_party_id IS NULL OR v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Tiers et opérateur requis.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'L''avoir doit contenir au moins un article à retourner.';
    END IF;

    SELECT id, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_rec.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier violée : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;
    v_current_debt := v_party_rec.total_debt;

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT ti.product_id
        FROM public.transaction_items ti
        WHERE ti.id IN (
            SELECT (el->>'id')::UUID
            FROM jsonb_array_elements(p_items) el
            WHERE NULLIF(el->>'id', '') IS NOT NULL
        )
        AND ti.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    IF p_pre_order_id IS NOT NULL THEN
        SELECT * INTO v_existing_po
        FROM public.pre_orders
        WHERE id = p_pre_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Brouillon d''avoir introuvable.';
        END IF;
        IF v_existing_po.type IS DISTINCT FROM v_avoir_type THEN
            RAISE EXCEPTION 'Isolation métier : document de type "%" incompatible avec "%".', v_existing_po.type, p_category;
        END IF;
        IF v_existing_po.status = 'Validé' OR (v_existing_po.converted_transaction_id IS NOT NULL AND v_existing_po.status != 'Brouillon') THEN
            RAISE EXCEPTION 'Cet avoir a déjà été validé ou annulé.';
        END IF;
        v_po_notes := v_existing_po.notes;
        v_po_old_status := v_existing_po.status;
    END IF;

    IF NOT p_apply_to_debt THEN
        IF p_register_id IS NULL THEN
            RAISE EXCEPTION 'Une caisse ouverte est obligatoire pour un règlement en espèces.';
        END IF;
    END IF;

    v_final_notes := NULLIF(BTRIM(COALESCE(p_notes, v_po_notes, '')), '');

    INSERT INTO public.transactions (
        category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, parent_transaction_id,
        payment_method, cash_register_id, source, notes, client_request_id
    ) VALUES (
        p_category, p_party_id, v_expected_role, 0, 0,
        0, 0, v_actor_id, v_actor_id, p_parent_transaction_id,
        CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
        CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END,
        'return',
        v_final_notes,
        v_req_id
    ) RETURNING id INTO v_return_tx_id;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_orig_item_id := (v_item->>'id')::UUID;
        v_return_qty := ROUND((v_item->>'return_qty')::DECIMAL, 2);
        v_return_price := ROUND((v_item->>'unit_price')::DECIMAL, 2);
        v_item_total := ROUND(v_return_qty * v_return_price, 2);

        IF v_return_qty <= 0 OR v_return_qty != TRUNC(v_return_qty) THEN
            RAISE EXCEPTION 'La quantité retournée (%) doit être un entier positif.', v_return_qty;
        END IF;
        IF v_return_price < 0 THEN
            RAISE EXCEPTION 'Le prix unitaire de retour ne peut pas être négatif.';
        END IF;

        SELECT ti.product_id, ti.quantity, COALESCE(ti.returned_quantity, 0) AS returned_quantity,
               ti.unit_price, COALESCE(ti.discount_percent, 0) AS discount_percent,
               ti.total_price, COALESCE(ti.fifo_actual_cogs, 0) AS fifo_actual_cogs,
               ti.transaction_id AS real_tx_id
        INTO v_product_id, v_orig_qty, v_orig_returned_qty, v_orig_unit_price, v_orig_disc_pct, v_orig_total_price, v_orig_cogs, v_original_tx_id
        FROM public.transaction_items ti
        WHERE ti.id = v_orig_item_id
        FOR UPDATE;

        IF v_orig_qty IS NULL THEN
            RAISE EXCEPTION 'Ligne de facture d''origine introuvable (%).', v_item->>'id';
        END IF;

        SELECT id, category, party_id, COALESCE(is_cancelled, false) AS is_cancelled, COALESCE(discount, 0) AS discount
        INTO v_orig_tx
        FROM public.transactions
        WHERE id = v_original_tx_id
        FOR UPDATE;

        IF NOT FOUND OR v_orig_tx.is_cancelled THEN
            RAISE EXCEPTION 'Impossible de créer un avoir sur une transaction annulée ou introuvable.';
        END IF;
        IF v_orig_tx.party_id IS DISTINCT FROM p_party_id OR v_orig_tx.category IS DISTINCT FROM v_expected_orig_category THEN
            RAISE EXCEPTION 'Isolation métier : la facture d''origine ne correspond pas au tiers ou au sens du retour.';
        END IF;

        IF (v_orig_returned_qty + v_return_qty) > v_orig_qty THEN
            RAISE EXCEPTION 'Quantité demandée supérieure au disponible retournable pour "%".', COALESCE(v_item->>'product_name', '');
        END IF;

        SELECT COALESCE(SUM(COALESCE(li.total_price, li.quantity * li.unit_price)), 0)
        INTO v_sum_lines
        FROM public.transaction_items li
        WHERE li.transaction_id = v_original_tx_id;

        v_header_ratio := CASE
            WHEN v_orig_tx.discount > 0 AND v_sum_lines > 0
                THEN GREATEST(0, LEAST(1, (v_sum_lines - v_orig_tx.discount) / v_sum_lines))
            ELSE 1
        END;

        IF COALESCE(v_orig_total_price, 0) > 0 AND v_orig_qty > 0 THEN
            v_net_unit_price := ROUND((v_orig_total_price / v_orig_qty) * v_header_ratio, 2);
        ELSE
            v_net_unit_price := ROUND(v_orig_unit_price * (1.0 - v_orig_disc_pct / 100.0) * v_header_ratio, 2);
        END IF;

        IF v_return_price > v_net_unit_price + 0.01 THEN
            RAISE EXCEPTION 'Prix de retour (% DA) supérieur au prix net unitaire facturé (% DA) pour "%".',
                v_return_price, v_net_unit_price, COALESCE(v_item->>'product_name', '');
        END IF;

        UPDATE public.transaction_items
        SET returned_quantity = ROUND(returned_quantity + v_return_qty, 2)
        WHERE id = v_orig_item_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent,
            original_transaction_id, original_transaction_item_id
        ) VALUES (
            v_return_tx_id, v_product_id, v_item->>'product_name', v_item->>'product_brand', v_item->>'product_reference',
            v_return_qty, v_return_price, v_item_total, 0,
            v_original_tx_id, v_orig_item_id
        ) RETURNING id INTO v_return_item_id;

        IF p_category = 'sale_return' THEN
            IF v_orig_cogs > 0 AND v_orig_qty > 0 THEN
                v_return_cogs := ROUND((v_orig_cogs / v_orig_qty) * v_return_qty, 2);
                v_batch_unit_cost := ROUND(v_return_cogs / v_return_qty, 4);
            ELSE
                SELECT COALESCE(NULLIF(buying_price, 0), 0)
                INTO v_batch_unit_cost
                FROM public.products
                WHERE id = v_product_id;
                v_return_cogs := ROUND(v_batch_unit_cost * v_return_qty, 2);
            END IF;

            UPDATE public.transaction_items
            SET fifo_actual_cogs = v_return_cogs
            WHERE id = v_return_item_id;

            v_remaining_to_stock := v_return_qty;
            v_absorbed_total := 0;
            v_deficit_allocs := '[]'::jsonb;

            FOR v_neg_batch IN
                SELECT id, remaining_quantity
                FROM public.inventory_batches
                WHERE product_id = v_product_id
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
                v_absorbed_total := v_absorbed_total + v_absorb_qty;
                v_deficit_allocs := v_deficit_allocs || jsonb_build_array(
                    jsonb_build_object('batch_id', v_neg_batch.id, 'qty', v_absorb_qty)
                );
            END LOOP;

            INSERT INTO public.inventory_batches (
                product_id, transaction_item_id, original_quantity, remaining_quantity,
                absorbed_deficit_quantity, unit_cost, batch_timestamp
            ) VALUES (
                v_product_id, v_return_item_id, v_return_qty, v_remaining_to_stock,
                v_absorbed_total, v_batch_unit_cost, NOW()
            ) RETURNING id INTO v_new_batch_id;

            FOR v_alloc_el IN SELECT * FROM jsonb_array_elements(v_deficit_allocs)
            LOOP
                INSERT INTO public.return_deficit_absorptions (return_batch_id, deficit_batch_id, absorbed_qty)
                VALUES (
                    v_new_batch_id,
                    (v_alloc_el->>'batch_id')::UUID,
                    (v_alloc_el->>'qty')::NUMERIC
                );
            END LOOP;

        ELSIF p_category = 'purchase_return' THEN
            v_qty_to_deduct := v_return_qty;
            v_consumed_cost := 0;

            FOR v_batch_record IN
                SELECT id, remaining_quantity, unit_cost
                FROM public.inventory_batches
                WHERE product_id = v_product_id
                  AND remaining_quantity > 0
                ORDER BY (CASE WHEN transaction_item_id = v_orig_item_id THEN 0 ELSE 1 END) ASC,
                         batch_timestamp ASC, created_at ASC
                FOR UPDATE
            LOOP
                EXIT WHEN v_qty_to_deduct <= 0;

                v_consume_qty := LEAST(v_batch_record.remaining_quantity, v_qty_to_deduct);

                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity - v_consume_qty
                WHERE id = v_batch_record.id;

                INSERT INTO public.inventory_consumptions (
                    batch_id, transaction_item_id, quantity_consumed, unit_cost
                ) VALUES (
                    v_batch_record.id, v_return_item_id, v_consume_qty, v_batch_record.unit_cost
                );

                v_consumed_cost := v_consumed_cost + (v_consume_qty * v_batch_record.unit_cost);
                v_qty_to_deduct := v_qty_to_deduct - v_consume_qty;
            END LOOP;

            IF v_qty_to_deduct > 0 THEN
                RAISE EXCEPTION 'Stock insuffisant dans les lots FIFO pour le retour fournisseur de "%" (manquant : %).',
                    COALESCE(v_item->>'product_name', ''), v_qty_to_deduct;
            END IF;

            UPDATE public.transaction_items
            SET fifo_actual_cogs = ROUND(v_consumed_cost, 2)
            WHERE id = v_return_item_id;

            v_total_purchase_fifo_cost := ROUND(v_total_purchase_fifo_cost + v_consumed_cost, 2);
        END IF;

        v_total_return_amount := ROUND(v_total_return_amount + v_item_total, 2);
    END LOOP;

    IF p_category = 'purchase_return' THEN
        v_variance := ROUND(v_total_purchase_fifo_cost - v_total_return_amount, 2);
        IF ABS(v_variance) >= 0.01 THEN
            INSERT INTO public.transactions (
                category, party_id, party_type, total_amount, amount_paid,
                debt_before, debt_after, created_by, driver_id, parent_transaction_id,
                payment_method, source, notes
            ) VALUES (
                CASE WHEN v_variance > 0 THEN 'expense' ELSE 'income' END,
                NULL,
                'system',
                ABS(v_variance),
                0, 0, 0,
                v_actor_id, v_actor_id, v_return_tx_id,
                'none', 'return_variance',
                'Écart coût FIFO / Avoir fournisseur ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_return_tx_id::text, '-', ''), 8))
            );
        END IF;
    END IF;

    IF p_apply_to_debt THEN
        v_new_debt := ROUND(v_current_debt - v_total_return_amount, 2);

        v_prev_skip := current_setting('app.skip_debt_trigger', true);
        PERFORM set_config('app.skip_debt_trigger', 'true', true);

        FOR v_alloc_share IN
            SELECT original_transaction_id AS tx_id, ROUND(SUM(total_price), 2) AS share_amt
            FROM public.transaction_items
            WHERE transaction_id = v_return_tx_id
              AND original_transaction_id IS NOT NULL
            GROUP BY original_transaction_id
            ORDER BY original_transaction_id ASC
        LOOP
            SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
            INTO v_parent_rec
            FROM public.transactions
            WHERE id = v_alloc_share.tx_id
            FOR UPDATE;

            IF FOUND THEN
                v_open_unpaid := ROUND(GREATEST(0, v_parent_rec.total_amount - v_parent_rec.amount_paid), 2);
                v_alloc_amt := ROUND(LEAST(v_alloc_share.share_amt, v_open_unpaid), 2);
                IF v_alloc_amt > 0 THEN
                    UPDATE public.transactions
                    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_alloc_amt, 2)
                    WHERE id = v_parent_rec.id;

                    INSERT INTO public.transaction_logs (
                        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
                    ) VALUES (
                        v_parent_rec.id,
                        v_actor_id,
                        'AVOIR_SETTLEMENT',
                        'UNPAID_OR_PARTIAL',
                        'CREDITED_BY_AVOIR',
                        'Imputation Avoir ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_return_tx_id::text, '-', ''), 8)),
                        jsonb_build_object('return_tx_id', v_return_tx_id, 'allocated_amount', v_alloc_amt)
                    );
                END IF;
            END IF;
        END LOOP;

        PERFORM set_config('app.skip_debt_trigger', COALESCE(NULLIF(v_prev_skip, ''), 'false'), true);

        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            debt_before = v_current_debt,
            debt_after = v_new_debt
        WHERE id = v_return_tx_id;
    ELSE
        SELECT id, is_closed, COALESCE(status, 'open') AS status,
               ROUND(COALESCE(current_balance, 0), 2) AS current_balance, driver_id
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

        IF p_category = 'sale_return' THEN
            IF v_reg_rec.current_balance < v_total_return_amount THEN
                RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Remboursement : % DA).',
                    v_reg_rec.current_balance, v_total_return_amount;
            END IF;

            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Remboursement Avoir Client', v_total_return_amount, false, 'sale_return', 'sale_return'
            );
        ELSE
            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Remboursement Avoir Fournisseur', v_total_return_amount, true, 'purchase_return', 'purchase_return'
            );
        END IF;

        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            amount_paid = v_total_return_amount,
            debt_before = 0,
            debt_after = 0
        WHERE id = v_return_tx_id;
    END IF;

    IF p_pre_order_id IS NOT NULL THEN
        UPDATE public.pre_orders
        SET status = 'Validé',
            converted_transaction_id = v_return_tx_id,
            total_amount = v_total_return_amount,
            settlement_mode = CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            cash_register_id = CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END
        WHERE id = p_pre_order_id;
        v_avoir_doc_id := p_pre_order_id;
    ELSE
        v_avoir_doc_id := gen_random_uuid();
        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status, total_amount, discount,
            notes, converted_transaction_id, settlement_mode, cash_register_id,
            created_at, created_by
        ) VALUES (
            v_avoir_doc_id, v_avoir_type, p_party_id, v_expected_role, 'Validé',
            v_total_return_amount, 0, v_final_notes, v_return_tx_id,
            CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END,
            NOW(), v_actor_id
        );

        INSERT INTO public.pre_order_items (
            id, pre_order_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price,
            original_transaction_id, original_transaction_item_id, original_transaction_number
        )
        SELECT
            gen_random_uuid(),
            v_avoir_doc_id,
            ti.product_id,
            ti.product_name,
            ti.product_brand,
            ti.product_reference,
            ti.quantity,
            ti.unit_price,
            0,
            ti.total_price,
            ti.original_transaction_id,
            ti.original_transaction_item_id,
            (CASE WHEN p_category = 'sale_return' THEN '#FAC-' ELSE '#ACH-' END)
                || UPPER(LEFT(REPLACE(ti.original_transaction_id::text, '-', ''), 8))
        FROM public.transaction_items ti
        WHERE ti.transaction_id = v_return_tx_id;
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_return_tx_id,
        v_avoir_doc_id,
        v_actor_id,
        'VALIDATE_AVOIR',
        COALESCE(v_po_old_status, 'MOBILE_DIRECT'),
        'Validé',
        'Validation Avoir ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_avoir_doc_id::text, '-', ''), 8)),
        jsonb_build_object(
            'category', p_category,
            'total_amount', v_total_return_amount,
            'settlement_mode', CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            'register_id', CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END
        )
    );

    RETURN v_return_tx_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.process_return_transaction(uuid, text, uuid, text, uuid, uuid, jsonb, boolean, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_return_transaction(uuid, text, uuid, text, uuid, uuid, jsonb, boolean, uuid, text, text) TO authenticated, service_role;

-- 3. process_payment_allocation: add optional p_discount numeric DEFAULT 0 for discount-only & cash+discount settlements
DROP FUNCTION IF EXISTS public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid, text);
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
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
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
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$;

REVOKE ALL ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid, text, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid, text, numeric) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
