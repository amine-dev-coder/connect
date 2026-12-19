-- ==============================================================================
-- Migration: 20261217120000_repair_fac_eeb8ca2c_ghost_avoir.sql
-- Purpose:
--   Safely repair legacy unreversed AVOIR_SETTLEMENT drift on #FAC-EEB8CA2C
--   (eeb8ca2c-5144-4f2c-8581-356435e90ada) from two pre-fix
--   RETURNED_TO_BROUILLON returns (196edda1: 50.00 / 2u, 2220ee34: 25.00 / 1u).
--   Active Avoirs on #FAC-EEB8CA2C (#AVR-A1782369: 25.00 / 1u and
--   #AVR-71799CAA: 50.00 / 2u) total 75.00 DA and 3 units.
--   Skip trg_update_profile_debt so aabir walide.total_debt stays 675.00 DA,
--   reconciling 100% with open invoices (#FAC-10356595: 500 + #FAC-EEB8CA2C: 175).
-- ==============================================================================

DO $$
DECLARE
    v_tx_id          CONSTANT UUID := 'eeb8ca2c-5144-4f2c-8581-356435e90ada';
    v_item_id        CONSTANT UUID := '2162784a-55ce-452d-a81c-2372e9840064';
    v_active_credit  NUMERIC(15,2) := 0;
    v_active_qty     NUMERIC(15,2) := 0;
    v_current_paid   NUMERIC(15,2);
    v_current_ret    NUMERIC(15,2);
    v_actor_id       UUID;
BEGIN
    SELECT amount_paid INTO v_current_paid
    FROM public.transactions
    WHERE id = v_tx_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    SELECT COALESCE(SUM(t.total_amount), 0)
    INTO v_active_credit
    FROM public.transactions t
    WHERE t.parent_transaction_id = v_tx_id
      AND t.category = 'sale_return'
      AND COALESCE(t.is_cancelled, false) = false
      AND LOWER(COALESCE(t.payment_method, '')) IN ('debt', 'dette');

    SELECT COALESCE(SUM(ti.quantity), 0)
    INTO v_active_qty
    FROM public.transaction_items ti
    JOIN public.transactions t ON t.id = ti.transaction_id
    WHERE ti.original_transaction_id = v_tx_id
      AND t.category = 'sale_return'
      AND COALESCE(t.is_cancelled, false) = false;

    SELECT returned_quantity INTO v_current_ret
    FROM public.transaction_items
    WHERE id = v_item_id
    FOR UPDATE;

    IF ROUND(COALESCE(v_current_paid, 0), 2) = 150.00
       AND ROUND(v_active_credit, 2) = 75.00
       AND ROUND(COALESCE(v_current_ret, 0), 2) = 6.00
       AND ROUND(v_active_qty, 2) = 3.00 THEN

        PERFORM set_config('app.skip_debt_trigger', 'true', true);
        PERFORM set_config('app.skip_fifo_trigger', 'true', true);

        UPDATE public.transactions
        SET amount_paid = 75.00
        WHERE id = v_tx_id;

        UPDATE public.transaction_items
        SET returned_quantity = 3
        WHERE id = v_item_id;

        SELECT created_by INTO v_actor_id
        FROM public.transactions
        WHERE id = v_tx_id;

        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason, metadata
        ) VALUES (
            v_tx_id,
            v_actor_id,
            'DATA_REPAIR',
            'PAID_150_RET_6',
            'PAID_75_RET_3',
            'Régularisation retour brouillon hérité (#FAC-EEB8CA2C)',
            json_build_object(
                'old_amount_paid', 150.00,
                'new_amount_paid', 75.00,
                'old_returned_quantity', 6,
                'new_returned_quantity', 3,
                'active_avoirs_total', v_active_credit,
                'orphaned_returns', ARRAY['196edda1-9485-41c1-b452-0d4f41b4268f', '2220ee34-8ebe-47aa-bba4-a935263ec9a3']
            )
        );

        PERFORM set_config('app.skip_debt_trigger', 'false', true);
        PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    END IF;
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE;
END $$;
