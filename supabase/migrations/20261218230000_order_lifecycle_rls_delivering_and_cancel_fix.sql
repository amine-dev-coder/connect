-- ============================================================================
-- Migration: Order Lifecycle RLS Visibility, Delivering Transition & Cancel Guard
-- Fixes:
--   1. Allow authenticated Drivers (for unassigned/own orders) and Admins
--      to SELECT from public.orders (fixes Driver Home count & Realtime alerts).
--   2. Add atomic RPC start_order_delivery_atomic(p_order_id) for confirmed -> delivering.
--   3. Fix cancel_sale_transaction batch restoration invariant (> usable original qty
--      instead of < original_quantity, which blocked cancelling partial-batch sales).
-- ============================================================================

-- 1. Driver/Admin SELECT RLS policy on public.orders (keeps customer rows private)
DROP POLICY IF EXISTS "Drivers and admins can read unassigned or own orders" ON public.orders;
CREATE POLICY "Drivers and admins can read unassigned or own orders"
ON public.orders
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.profiles p
        WHERE p.id = auth.uid()
          AND p.role IN ('admin', 'driver')
          AND (
              p.role = 'admin'
              OR orders.driver_id IS NULL
              OR orders.driver_id = auth.uid()
          )
    )
);

-- 2. Atomic RPC: confirmed -> delivering
CREATE OR REPLACE FUNCTION public.start_order_delivery_atomic(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_role TEXT;
    v_order RECORD;
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT role INTO v_role FROM public.profiles WHERE id = v_caller;
    IF v_role IS NULL OR v_role NOT IN ('admin', 'driver') THEN
        RAISE EXCEPTION 'Accès refusé : rôle vendeur ou administrateur requis.';
    END IF;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande introuvable.';
    END IF;

    IF v_order.status IS DISTINCT FROM 'confirmed' THEN
        RAISE EXCEPTION 'Transition invalide : la commande doit être confirmée (statut actuel : %).', v_order.status;
    END IF;

    IF v_order.driver_id IS NOT NULL AND v_order.driver_id IS DISTINCT FROM v_caller AND v_role <> 'admin' THEN
        RAISE EXCEPTION 'Cette commande est assignée à un autre vendeur.';
    END IF;

    UPDATE public.orders
    SET driver_id = COALESCE(v_order.driver_id, v_caller),
        status = 'delivering'
    WHERE id = p_order_id;

    RETURN jsonb_build_object(
        'success', true,
        'order_id', p_order_id,
        'customer_id', v_order.customer_id,
        'driver_id', COALESCE(v_order.driver_id, v_caller),
        'status', 'delivering'
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.start_order_delivery_atomic(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_order_delivery_atomic(uuid) TO authenticated, service_role;

-- 3. Fix cancel_sale_transaction batch restoration upper-bound check
CREATE OR REPLACE FUNCTION public.cancel_sale_transaction(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
    v_abs RECORD;
    v_src_batch RECORD;
    v_pe RECORD;
    v_cash_tx RECORD;
    v_batch_count INT;
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    -- Lock involved product rows in deterministic order before reading/restoring batches
    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT ti.product_id
        FROM public.transaction_items ti
        WHERE ti.transaction_id = p_transaction_id AND ti.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Transaction introuvable.');
    END IF;
    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction est déjà annulée.');
    END IF;
    IF v_transaction.category != 'sale' THEN
        RETURN json_build_object('success', false, 'message', 'Cette procédure est réservée aux ventes.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.transaction_items
        WHERE transaction_id = p_transaction_id AND COALESCE(returned_quantity, 0) > 0
    ) THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente car des articles ont déjà fait l''objet d''un Avoir. Annulez d''abord les avoirs associés.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.return_deficit_absorptions rda
        JOIN public.inventory_batches db ON db.id = rda.deficit_batch_id
        WHERE db.transaction_item_id IN (
            SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id
        )
    ) THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente : son déficit FIFO a déjà été absorbé par un Avoir Client. Annulez d''abord l''avoir associé.';
    END IF;

    -- Block only if restoring this sale would exceed usable batch original quantity
    SELECT COUNT(*) INTO v_batch_count
    FROM (
        SELECT
            ib.id,
            ib.remaining_quantity,
            ib.original_quantity,
            ib.absorbed_deficit_quantity,
            SUM(ic.quantity_consumed) AS restore_qty
        FROM public.inventory_consumptions ic
        JOIN public.inventory_batches ib ON ic.batch_id = ib.id
        WHERE ic.transaction_item_id IN (
            SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id
        )
        GROUP BY ib.id, ib.remaining_quantity, ib.original_quantity, ib.absorbed_deficit_quantity
    ) batch_chk
    WHERE (batch_chk.remaining_quantity + batch_chk.restore_qty)
        > (COALESCE(batch_chk.original_quantity, 0) - COALESCE(batch_chk.absorbed_deficit_quantity, 0) + 0.001);

    IF v_batch_count > 0 THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente car les produits proviennent de lots qui ont été altérés par la suite. Veuillez utiliser un Avoir Client.';
    END IF;

    -- Restore any deficit units previously absorbed by purchases or stock additions
    FOR v_abs IN
        SELECT *
        FROM public.purchase_deficit_absorptions
        WHERE deficit_transaction_item_id IN (
            SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id
        )
        FOR UPDATE
    LOOP
        SELECT id, original_quantity, remaining_quantity
        INTO v_src_batch
        FROM public.inventory_batches
        WHERE id = v_abs.source_batch_id
        FOR UPDATE;

        IF NOT FOUND OR (v_src_batch.remaining_quantity + v_abs.absorbed_qty) > (v_src_batch.original_quantity + 0.001) THEN
            RAISE EXCEPTION 'Impossible d''annuler cette vente : le lot d''achat ou d''ajustement ayant comblé le déficit a déjà été consommé ou supprimé.';
        END IF;

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_abs.absorbed_qty,
            absorbed_deficit_quantity = GREATEST(0, COALESCE(absorbed_deficit_quantity, 0) - v_abs.absorbed_qty)
        WHERE id = v_abs.source_batch_id;

        IF v_abs.variance_tx_id IS NOT NULL THEN
            UPDATE public.transactions
            SET is_cancelled = true,
                cancelled_at = NOW(),
                cancelled_by = p_user_id,
                cancellation_reason = 'Annulation vente déficit d''origine: ' || COALESCE(p_reason, '')
            WHERE id = v_abs.variance_tx_id
              AND COALESCE(is_cancelled, false) = false;
        END IF;

        DELETE FROM public.purchase_deficit_absorptions WHERE id = v_abs.id;
    END LOOP;

    -- Auto-reverse any linked active exclusive_payment children on this sale
    FOR v_pe IN
        SELECT * FROM public.transactions
        WHERE parent_transaction_id = p_transaction_id
          AND category = 'customer_payment'
          AND COALESCE(is_cancelled, false) = false
        FOR UPDATE
    LOOP
        PERFORM set_config('app.skip_debt_trigger', 'true', true);
        UPDATE public.transactions
        SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - COALESCE(v_pe.total_amount, 0), 2))
        WHERE id = p_transaction_id;
        PERFORM set_config('app.skip_debt_trigger', 'false', true);

        FOR v_cash_tx IN
            SELECT * FROM public.cash_transactions
            WHERE transaction_id = v_pe.id
              AND COALESCE(type, '') NOT IN ('reversal', 'refund')
            FOR UPDATE
        LOOP
            IF EXISTS (
                SELECT 1 FROM public.cash_transactions r
                WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
            ) THEN
                CONTINUE;
            END IF;

            v_target_register_id := NULL;
            IF v_cash_tx.register_id IS NOT NULL THEN
                SELECT is_closed, COALESCE(status, 'open')
                INTO v_reg_closed, v_reg_status
                FROM public.cash_registers
                WHERE id = v_cash_tx.register_id
                FOR UPDATE;

                IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                    v_target_register_id := v_cash_tx.register_id;
                END IF;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour rembourser le paiement exclusif lié.';
            END IF;

            INSERT INTO public.cash_transactions (
                register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category, timestamp
            ) VALUES (
                v_target_register_id,
                v_pe.id,
                v_cash_tx.id,
                'Remboursement PE suite à annulation Vente',
                ROUND(v_cash_tx.amount, 2),
                NOT v_cash_tx.is_inflow,
                'refund',
                'refund',
                NOW()
            );
        END LOOP;

        UPDATE public.transactions
        SET is_cancelled = true,
            cancelled_at = NOW(),
            cancelled_by = p_user_id,
            cancellation_reason = 'Annulation facture parente: ' || COALESCE(p_reason, '')
        WHERE id = v_pe.id;

        INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
        VALUES (v_pe.id, p_user_id, 'CANCEL_PAYMENT', 'PAID', 'PAYMENT_CANCELLED', 'Annulation facture parente');
    END LOOP;

    -- Restore FIFO consumptions and delete residual negative deficit batches
    FOR v_item IN
        SELECT ic.id AS consumption_id, ic.batch_id, ic.quantity_consumed
        FROM public.inventory_consumptions ic
        WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
        FOR UPDATE
    LOOP
        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_item.quantity_consumed
        WHERE id = v_item.batch_id;
    END LOOP;

    DELETE FROM public.inventory_consumptions
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id);

    DELETE FROM public.inventory_batches
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND original_quantity < 0;

    FOR v_cash_tx IN
        SELECT * FROM public.cash_transactions
        WHERE transaction_id = p_transaction_id
          AND COALESCE(type, '') NOT IN ('reversal', 'refund')
        FOR UPDATE
    LOOP
        IF EXISTS (
            SELECT 1 FROM public.cash_transactions r
            WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
        ) THEN
            CONTINUE;
        END IF;

        v_target_register_id := NULL;
        IF v_cash_tx.register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = v_cash_tx.register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_tx.register_id;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer le remboursement en espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category
        ) VALUES (
            v_target_register_id,
            p_transaction_id,
            v_cash_tx.id,
            'Remboursement suite à annulation de Vente',
            ROUND(v_cash_tx.amount, 2),
            NOT v_cash_tx.is_inflow,
            'refund',
            'refund'
        );
    END LOOP;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = p_user_id,
        cancellation_reason = p_reason
    WHERE id = p_transaction_id;

    INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
    VALUES (p_transaction_id, p_user_id, 'CANCEL_SALE', 'VALIDATED', 'CANCELLED', p_reason);

    RETURN json_build_object('success', true, 'message', 'Vente annulée avec succès, stocks restitués et paiements remboursés.');
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RAISE EXCEPTION 'Erreur lors de l''annulation de la vente: %', SQLERRM;
END;
$function$;
