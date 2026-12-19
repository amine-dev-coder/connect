-- ============================================================================
-- Migration: Stock Adjustment Hardening, Cancellation, Audit Logs & BI Parity
-- Fixes:
--   1. process_stock_adjustment:
--      - Enforce Admin-only access via _require_admin_caller() + REVOKE anon/PUBLIC.
--      - Enforce integer p_adjustment_qty (matches products.stock_actuel & transaction_items.quantity).
--      - Reject blank reasons and negative p_unit_cost.
--      - Preserve 4-decimal unit cost consistency across inventory_batches & transaction_items.
--      - Initialize products.buying_price when <= 0 and positive adjustment cost > 0.
--      - Log STOCK_ADJUSTMENT into public.transaction_logs.
--   2. cancel_stock_adjustment_atomic:
--      - Safe Admin-only atomic reversal for #AJU- stock adjustments (blocks if + batch already consumed).
--   3. get_monthly_kpi_history:
--      - Include source = 'cogs_variance' in monthly COGS and exclude it from other_inc.
--   4. get_analytics_inventory:
--      - Support brand filtering on variance_deltas via parent_transaction_id.
--   5. get_inventory_value_breakdown:
--      - Return brand & reference, include 0/deficit active products, prevent div-by-zero.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.process_stock_adjustment(
    p_product_id uuid,
    p_adjustment_qty numeric,
    p_unit_cost numeric,
    p_reason text,
    p_driver_id uuid,
    p_register_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_tx_id UUID;
    v_tx_item_id UUID;
    v_product_name TEXT;
    v_product_brand TEXT;
    v_product_ref TEXT;
    v_old_stock INTEGER := 0;
    v_new_stock INTEGER := 0;
    v_buying_price NUMERIC(15,2) := 0;
    v_clean_qty INTEGER;
    v_clean_cost NUMERIC(15,4) := 0;
    v_clean_reason TEXT;
    v_total_amount NUMERIC(15,2) := 0;
    v_remaining_to_stock NUMERIC;
    v_absorbed_total NUMERIC := 0;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_var_amount NUMERIC(15,2);
    v_var_tx_id UUID;
    v_new_batch_id UUID;
    v_abs_records JSONB[] := '{}'::JSONB[];
    v_abs_item JSONB;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;
    v_total_cogs NUMERIC := 0;
    v_caller UUID;
    v_actor UUID;
BEGIN
    v_caller := public._require_admin_caller();
    v_actor := COALESCE(v_caller, p_driver_id);

    IF p_adjustment_qty IS NULL OR p_adjustment_qty = 0 THEN
        RAISE EXCEPTION 'La quantité d''ajustement ne peut pas être zéro.';
    END IF;

    IF p_adjustment_qty != TRUNC(p_adjustment_qty) THEN
        RAISE EXCEPTION 'La quantité d''ajustement doit être un nombre entier.';
    END IF;

    v_clean_reason := NULLIF(BTRIM(COALESCE(p_reason, '')), '');
    IF v_clean_reason IS NULL THEN
        RAISE EXCEPTION 'Le motif de l''ajustement est obligatoire.';
    END IF;

    v_clean_qty := p_adjustment_qty::INTEGER;

    SELECT name, brand, reference, COALESCE(stock_actuel, 0), COALESCE(buying_price, 0)
    INTO v_product_name, v_product_brand, v_product_ref, v_old_stock, v_buying_price
    FROM public.products
    WHERE id = p_product_id
    FOR UPDATE;

    IF v_product_name IS NULL THEN
        RAISE EXCEPTION 'Produit introuvable.';
    END IF;

    IF v_clean_qty > 0 THEN
        IF p_unit_cost IS NOT NULL AND p_unit_cost < 0 THEN
            RAISE EXCEPTION 'Le coût unitaire ne peut pas être négatif.';
        END IF;

        v_clean_cost := ROUND(COALESCE(p_unit_cost, 0), 4);
        v_total_amount := ROUND(v_clean_qty * v_clean_cost, 2);

        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'income', 'system', v_total_amount, 0,
            0, 0, v_actor, v_actor, 'none', 'inventory', 'Stock Add: ' || v_clean_reason
        ) RETURNING id INTO v_tx_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent
        ) VALUES (
            v_tx_id, p_product_id, v_product_name, v_product_brand, v_product_ref,
            v_clean_qty, v_clean_cost, v_total_amount, 0
        ) RETURNING id INTO v_tx_item_id;

        v_remaining_to_stock := v_clean_qty;

        FOR v_neg_batch IN
            SELECT id, transaction_item_id, remaining_quantity, unit_cost
            FROM public.inventory_batches
            WHERE product_id = p_product_id
              AND remaining_quantity < 0
            ORDER BY batch_timestamp ASC, created_at ASC
            FOR UPDATE
        LOOP
            EXIT WHEN v_remaining_to_stock <= 0;

            v_absorb_qty := LEAST(v_remaining_to_stock, ABS(v_neg_batch.remaining_quantity));

            UPDATE public.inventory_batches
            SET remaining_quantity = remaining_quantity + v_absorb_qty
            WHERE id = v_neg_batch.id;

            v_var_tx_id := NULL;
            v_var_amount := ROUND((v_clean_cost - COALESCE(v_neg_batch.unit_cost, 0)) * v_absorb_qty, 2);
            IF ABS(v_var_amount) >= 0.01 THEN
                INSERT INTO public.transactions (
                    category, party_id, party_type, total_amount, amount_paid,
                    debt_before, debt_after, created_by, driver_id,
                    parent_transaction_id, payment_method, source, notes
                ) VALUES (
                    CASE WHEN v_var_amount > 0 THEN 'expense' ELSE 'income' END,
                    NULL,
                    'system',
                    ABS(v_var_amount),
                    0, 0, 0,
                    v_actor, v_actor,
                    v_tx_id,
                    'none',
                    'cogs_variance',
                    'Ajustement COGS FIFO (stock add): ' || v_product_name
                        || ' (' || v_absorb_qty || ' u, provisoire ' || ROUND(COALESCE(v_neg_batch.unit_cost, 0), 2)
                        || ' -> coût ' || ROUND(v_clean_cost, 2) || ' DA)'
                ) RETURNING id INTO v_var_tx_id;
            END IF;

            v_abs_records := array_append(v_abs_records, jsonb_build_object(
                'deficit_batch_id', v_neg_batch.id,
                'deficit_tx_item_id', v_neg_batch.transaction_item_id,
                'absorbed_qty', v_absorb_qty,
                'fallback_cost', COALESCE(v_neg_batch.unit_cost, 0),
                'variance_tx_id', v_var_tx_id
            ));

            v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
            v_absorbed_total := v_absorbed_total + v_absorb_qty;
        END LOOP;

        INSERT INTO public.inventory_batches (
            product_id, transaction_item_id, original_quantity, remaining_quantity,
            absorbed_deficit_quantity, unit_cost, batch_timestamp
        ) VALUES (
            p_product_id, v_tx_item_id, v_clean_qty, v_remaining_to_stock,
            v_absorbed_total, v_clean_cost, NOW()
        ) RETURNING id INTO v_new_batch_id;

        FOREACH v_abs_item IN ARRAY v_abs_records
        LOOP
            INSERT INTO public.purchase_deficit_absorptions (
                source_batch_id, deficit_batch_id, deficit_transaction_item_id,
                absorbed_qty, fallback_unit_cost, replenishment_unit_cost, variance_tx_id
            ) VALUES (
                v_new_batch_id,
                (v_abs_item->>'deficit_batch_id')::UUID,
                NULLIF(v_abs_item->>'deficit_tx_item_id', '')::UUID,
                (v_abs_item->>'absorbed_qty')::NUMERIC,
                (v_abs_item->>'fallback_cost')::NUMERIC,
                v_clean_cost,
                NULLIF(v_abs_item->>'variance_tx_id', '')::UUID
            );
        END LOOP;

        -- Initialize catalog buying_price when product has never been priced yet
        IF COALESCE(v_buying_price, 0) <= 0 AND v_clean_cost > 0 THEN
            UPDATE public.products
            SET buying_price = ROUND(v_clean_cost, 2)
            WHERE id = p_product_id;
        END IF;

    ELSE
        v_qty_to_deduct := ABS(v_clean_qty);

        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'expense', 'system', 0, 0,
            0, 0, v_actor, v_actor, 'none', 'inventory', 'Stock Loss: ' || v_clean_reason
        ) RETURNING id INTO v_tx_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent
        ) VALUES (
            v_tx_id, p_product_id, v_product_name, v_product_brand, v_product_ref,
            v_qty_to_deduct::INTEGER, 0, 0, 0
        ) RETURNING id INTO v_tx_item_id;

        FOR v_batch_record IN
            SELECT id, remaining_quantity, unit_cost
            FROM public.inventory_batches
            WHERE product_id = p_product_id AND remaining_quantity > 0
            ORDER BY batch_timestamp ASC, created_at ASC
            FOR UPDATE
        LOOP
            EXIT WHEN v_qty_to_deduct <= 0;

            v_consume_qty := LEAST(v_batch_record.remaining_quantity, v_qty_to_deduct);
            v_consumed_cost := v_consume_qty * v_batch_record.unit_cost;
            v_total_cogs := v_total_cogs + v_consumed_cost;

            UPDATE public.inventory_batches
            SET remaining_quantity = remaining_quantity - v_consume_qty
            WHERE id = v_batch_record.id;

            INSERT INTO public.inventory_consumptions (
                batch_id, transaction_item_id, quantity_consumed, unit_cost
            ) VALUES (
                v_batch_record.id, v_tx_item_id, v_consume_qty, v_batch_record.unit_cost
            );

            v_qty_to_deduct := v_qty_to_deduct - v_consume_qty;
        END LOOP;

        IF v_qty_to_deduct > 0 THEN
            RAISE EXCEPTION 'Insufficient stock in FIFO batches. Cannot shrink % units. Physical count mismatch.', v_qty_to_deduct;
        END IF;

        v_total_cogs := ROUND(v_total_cogs, 2);
        v_total_amount := v_total_cogs;

        UPDATE public.transaction_items
        SET unit_price = ROUND(v_total_cogs / ABS(v_clean_qty), 4),
            total_price = v_total_cogs,
            fifo_actual_cogs = v_total_cogs
        WHERE id = v_tx_item_id;

        UPDATE public.transactions
        SET total_amount = v_total_cogs
        WHERE id = v_tx_id;
    END IF;

    v_new_stock := v_old_stock + v_clean_qty;

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_tx_id,
        v_actor,
        'STOCK_ADJUSTMENT',
        'STOCK:' || v_old_stock::TEXT,
        'STOCK:' || v_new_stock::TEXT,
        v_clean_reason,
        jsonb_build_object(
            'product_id', p_product_id,
            'product_name', v_product_name,
            'adjustment_qty', v_clean_qty,
            'unit_cost', v_clean_cost,
            'absorbed_deficit_qty', v_absorbed_total,
            'total_amount', v_total_amount
        )
    );

    RETURN v_tx_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.process_stock_adjustment(uuid, numeric, numeric, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_stock_adjustment(uuid, numeric, numeric, text, uuid, uuid) TO authenticated, service_role;

-- 2. Atomic Cancellation for Inventory Adjustments (#AJU-)
CREATE OR REPLACE FUNCTION public.cancel_stock_adjustment_atomic(
    p_transaction_id uuid,
    p_user_id uuid DEFAULT NULL,
    p_reason text DEFAULT 'Annulation ajustement stock'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_actor UUID;
    v_tx RECORD;
    v_item RECORD;
    v_batch RECORD;
    v_abs RECORD;
    v_cons RECORD;
    v_unabsorbed NUMERIC;
    v_clean_reason TEXT;
    v_old_stock INTEGER := 0;
    v_new_stock INTEGER := 0;
BEGIN
    v_caller := public._require_admin_caller();
    v_actor := COALESCE(v_caller, p_user_id);
    v_clean_reason := COALESCE(NULLIF(BTRIM(COALESCE(p_reason, '')), ''), 'Annulation ajustement stock');

    SELECT * INTO v_tx
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', 'Ajustement introuvable.');
    END IF;

    IF COALESCE(v_tx.is_cancelled, false) THEN
        RETURN jsonb_build_object('success', false, 'message', 'Cet ajustement est déjà annulé.');
    END IF;

    IF COALESCE(v_tx.source, '') != 'inventory' OR v_tx.category NOT IN ('income', 'expense') THEN
        RETURN jsonb_build_object('success', false, 'message', 'Cette procédure est réservée aux ajustements de stock (#AJU).');
    END IF;

    FOR v_item IN
        SELECT *
        FROM public.transaction_items
        WHERE transaction_id = p_transaction_id
        ORDER BY COALESCE(product_id, '00000000-0000-0000-0000-000000000000'::uuid) ASC
        FOR UPDATE
    LOOP
        IF v_item.product_id IS NOT NULL THEN
            SELECT COALESCE(stock_actuel, 0)
            INTO v_old_stock
            FROM public.products
            WHERE id = v_item.product_id
            FOR UPDATE;
        END IF;

        IF v_tx.category = 'income' THEN
            SELECT * INTO v_batch
            FROM public.inventory_batches
            WHERE transaction_item_id = v_item.id
            FOR UPDATE;

            IF FOUND THEN
                v_unabsorbed := GREATEST(0, COALESCE(v_batch.original_quantity, 0) - COALESCE(v_batch.absorbed_deficit_quantity, 0));
                IF v_batch.remaining_quantity < (v_unabsorbed - 0.001) THEN
                    RAISE EXCEPTION 'Impossible d''annuler cet ajustement (+) : des unités de ce lot ont déjà été vendues ou consommées.';
                END IF;

                FOR v_abs IN
                    SELECT *
                    FROM public.purchase_deficit_absorptions
                    WHERE source_batch_id = v_batch.id
                    FOR UPDATE
                LOOP
                    UPDATE public.inventory_batches
                    SET remaining_quantity = remaining_quantity - v_abs.absorbed_qty
                    WHERE id = v_abs.deficit_batch_id;

                    IF NOT FOUND THEN
                        RAISE EXCEPTION 'Impossible d''annuler cet ajustement : le lot déficit d''origine n''existe plus.';
                    END IF;

                    IF v_abs.variance_tx_id IS NOT NULL THEN
                        UPDATE public.transactions
                        SET is_cancelled = true,
                            cancelled_at = NOW(),
                            cancelled_by = v_actor,
                            cancellation_reason = 'Annulation ajustement #AJU : ' || v_clean_reason
                        WHERE id = v_abs.variance_tx_id
                          AND COALESCE(is_cancelled, false) = false;
                    END IF;

                    DELETE FROM public.purchase_deficit_absorptions WHERE id = v_abs.id;
                END LOOP;

                DELETE FROM public.inventory_batches WHERE id = v_batch.id;
            END IF;
        ELSE
            FOR v_cons IN
                SELECT *
                FROM public.inventory_consumptions
                WHERE transaction_item_id = v_item.id
                FOR UPDATE
            LOOP
                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity + v_cons.quantity_consumed
                WHERE id = v_cons.batch_id;

                IF NOT FOUND THEN
                    RAISE EXCEPTION 'Impossible d''annuler cet ajustement (-) : le lot FIFO consommé est introuvable.';
                END IF;
            END LOOP;

            DELETE FROM public.inventory_consumptions WHERE transaction_item_id = v_item.id;
        END IF;

        IF v_item.product_id IS NOT NULL THEN
            SELECT COALESCE(stock_actuel, 0)
            INTO v_new_stock
            FROM public.products
            WHERE id = v_item.product_id;
        END IF;
    END LOOP;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor,
        cancellation_reason = v_clean_reason
    WHERE id = p_transaction_id;

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_transaction_id,
        v_actor,
        'CANCEL_STOCK_ADJUSTMENT',
        'VALIDATED (STOCK:' || v_old_stock::TEXT || ')',
        'CANCELLED (STOCK:' || v_new_stock::TEXT || ')',
        v_clean_reason,
        jsonb_build_object('category', v_tx.category, 'total_amount', v_tx.total_amount)
    );

    RETURN jsonb_build_object(
        'success', true,
        'message', 'Ajustement de stock annulé et lots FIFO restaurés avec succès.'
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_stock_adjustment_atomic(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_stock_adjustment_atomic(uuid, uuid, text) TO authenticated, service_role;

-- 3. Fix get_monthly_kpi_history: include cogs_variance consistently with P&L
CREATE OR REPLACE FUNCTION public.get_monthly_kpi_history(p_year integer)
RETURNS TABLE(month_num integer, revenue numeric, net_profit numeric, prev_revenue numeric, prev_net_profit numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    PERFORM public._require_admin_caller();
    v_utc_start := make_date(p_year - 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := make_date(p_year + 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    RETURN QUERY
    WITH months AS (
        SELECT generate_series(1, 12) AS m
    ),
    tx_agg AS (
        SELECT
            EXTRACT(YEAR FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS mo,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'sale'), 0), 2) AS gross_sales,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'sale_return'), 0), 2) AS sales_returns,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND t.source = 'inventory'), 0), 2) AS inv_gains,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND COALESCE(t.source, '') NOT IN ('inventory', 'return_variance', 'cogs_variance')), 0), 2) AS other_inc,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND t.source = 'return_variance'), 0), 2) AS cust_ret_fees,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'expense' AND t.source = 'inventory'), 0), 2) AS inv_losses,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'expense' AND t.source = 'return_variance'), 0), 2) AS supp_ret_var,
            ROUND(COALESCE(SUM(
                CASE WHEN t.category = 'expense' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END
            ) FILTER (WHERE t.source = 'cogs_variance'), 0), 2) AS cogs_var
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
          AND t.category IN ('sale', 'sale_return', 'income', 'expense')
        GROUP BY 1, 2
    ),
    cogs_agg AS (
        SELECT
            EXTRACT(YEAR FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS mo,
            ROUND(COALESCE(SUM(COALESCE(ti.fifo_actual_cogs, 0)) FILTER (WHERE t.category = 'sale'), 0), 2) AS gross_cogs,
            ROUND(COALESCE(SUM(COALESCE(ti.fifo_actual_cogs, 0)) FILTER (WHERE t.category = 'sale_return'), 0), 2) AS returns_cogs
        FROM public.transaction_items ti
        JOIN public.transactions t ON ti.transaction_id = t.id
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('sale', 'sale_return')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
        GROUP BY 1, 2
    ),
    cash_agg AS (
        SELECT
            EXTRACT(YEAR FROM ct.timestamp AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM ct.timestamp AT TIME ZONE 'Africa/Algiers')::INT AS mo,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.category = 'surplus' AND ct.title LIKE 'Ajustement:%'), 0), 2) AS reg_surpluses,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.category = 'expense' AND ct.title LIKE 'Ajustement:%'), 0), 2) AS reg_shortages,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.type = 'expense'), 0), 2) AS op_expenses
        FROM public.cash_transactions ct
        WHERE ct.timestamp >= v_utc_start
          AND ct.timestamp < v_utc_end
          AND NOT EXISTS (
              SELECT 1 FROM public.cash_transactions rev
              WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
          )
        GROUP BY 1, 2
    ),
    monthly_calc AS (
        SELECT
            y.yr,
            m.m AS mo,
            ROUND(COALESCE(tx.gross_sales, 0) - COALESCE(tx.sales_returns, 0), 2) AS net_sales,
            ROUND(
                (
                    COALESCE(tx.gross_sales, 0) - COALESCE(tx.sales_returns, 0)
                    + COALESCE(tx.cust_ret_fees, 0)
                    + COALESCE(tx.inv_gains, 0)
                    + COALESCE(ca.reg_surpluses, 0)
                    + COALESCE(tx.other_inc, 0)
                )
                - (COALESCE(cg.gross_cogs, 0) - COALESCE(cg.returns_cogs, 0) + COALESCE(tx.cogs_var, 0))
                - (
                    COALESCE(tx.inv_losses, 0)
                    + COALESCE(ca.reg_shortages, 0)
                    + COALESCE(tx.supp_ret_var, 0)
                    + COALESCE(ca.op_expenses, 0)
                ),
                2
            ) AS net_profit_val
        FROM months m
        CROSS JOIN (VALUES (p_year), (p_year - 1)) AS y(yr)
        LEFT JOIN tx_agg tx ON tx.yr = y.yr AND tx.mo = m.m
        LEFT JOIN cogs_agg cg ON cg.yr = y.yr AND cg.mo = m.m
        LEFT JOIN cash_agg ca ON ca.yr = y.yr AND ca.mo = m.m
    )
    SELECT
        m.m AS month_num,
        COALESCE(cur.net_sales, 0.00) AS revenue,
        COALESCE(cur.net_profit_val, 0.00) AS net_profit,
        COALESCE(prv.net_sales, 0.00) AS prev_revenue,
        COALESCE(prv.net_profit_val, 0.00) AS prev_net_profit
    FROM months m
    LEFT JOIN monthly_calc cur ON cur.yr = p_year AND cur.mo = m.m
    LEFT JOIN monthly_calc prv ON prv.yr = (p_year - 1) AND prv.mo = m.m
    ORDER BY m.m ASC;
END;
$function$;

-- 4. Fix get_analytics_inventory: support brand filtering for cogs_variance via parent_transaction_id
CREATE OR REPLACE FUNCTION public.get_analytics_inventory(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_brand text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_result JSONB;
    v_interval TEXT;
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
    v_local_today DATE;
    v_current_stock NUMERIC(15,2) := 0;
BEGIN
    PERFORM public._require_admin_caller();
    v_local_today := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    SELECT ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost), 0), 2)
    INTO v_current_stock
    FROM public.inventory_batches ib
    LEFT JOIN public.products p ON ib.product_id = p.id
    WHERE ib.remaining_quantity > 0
      AND (p_target_brand IS NULL OR p.brand = p_target_brand);

    WITH tx_totals AS (
        SELECT
            t_1.id AS tx_id,
            COALESCE(t_1.total_amount, 0) AS tx_total,
            NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE COALESCE(t_1.is_cancelled, false) = false
          AND (
              t_1.category IN ('sale', 'purchase', 'sale_return', 'purchase_return')
              OR (t_1.category IN ('income', 'expense') AND t_1.source = 'inventory')
          )
    ),
    item_deltas AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(
                CASE
                    WHEN t.category = 'purchase' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price, 0)
                    WHEN t.category = 'sale' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'purchase_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'income' AND t.source = 'inventory' THEN COALESCE(ti.total_price, 0)
                    WHEN t.category = 'expense' AND t.source = 'inventory' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    ELSE 0
                END
            ) AS daily_val
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        WHERE (p_target_brand IS NULL OR p.brand = p_target_brand)
          AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE >= COALESCE(p_start_date, v_local_today)
        GROUP BY 1
    ),
    variance_deltas AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(CASE WHEN t.category = 'expense' THEN -COALESCE(t.total_amount, 0) ELSE COALESCE(t.total_amount, 0) END) AS daily_val
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.source = 'cogs_variance'
          AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE >= COALESCE(p_start_date, v_local_today)
          AND (
              p_target_brand IS NULL
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items pti
                  LEFT JOIN public.products pp ON pp.id = pti.product_id
                  WHERE pti.transaction_id = t.parent_transaction_id
                    AND (pp.brand = p_target_brand OR pti.product_brand = p_target_brand)
              )
          )
        GROUP BY 1
    ),
    daily_deltas AS (
        SELECT d_date, SUM(daily_val) AS daily_val
        FROM (
            SELECT d_date, daily_val FROM item_deltas
            UNION ALL
            SELECT d_date, daily_val FROM variance_deltas
        ) u
        GROUP BY d_date
    ),
    buckets AS (
        SELECT
            gs::DATE AS bucket_date,
            LEAST(((gs::DATE + v_step) - INTERVAL '1 day')::DATE, GREATEST(COALESCE(p_end_date, v_local_today), v_local_today)) AS bucket_close_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    bucket_series AS (
        SELECT
            b.bucket_date,
            ROUND(GREATEST(0, v_current_stock - COALESCE((
                SELECT SUM(d.daily_val)
                FROM daily_deltas d
                WHERE d.d_date > b.bucket_close_date
            ), 0)), 2) AS stock_value
        FROM buckets b
    )
    SELECT jsonb_build_object(
        'summary', jsonb_build_object(
            'current_stock_value', v_current_stock,
            'total_units', COALESCE((
                SELECT ROUND(SUM(ib.remaining_quantity), 2)
                FROM public.inventory_batches ib
                LEFT JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0),
            'active_batches', COALESCE((
                SELECT COUNT(*)
                FROM public.inventory_batches ib
                LEFT JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0),
            'low_stock_products', COALESCE((
                SELECT COUNT(*)
                FROM public.products p
                WHERE COALESCE(p.is_active, true) = true
                  AND COALESCE(p.stock_actuel, 0) <= COALESCE(p.stock_minimum, 0)
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0)
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', bs.bucket_date,
                'stock_value', bs.stock_value
            ) ORDER BY bs.bucket_date ASC)
            FROM bucket_series bs
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'stock_value', stock_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(p.brand, ''), 'Sans Marque') AS label,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS stock_value
                FROM public.inventory_batches ib
                LEFT JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY 1
                ORDER BY 2 DESC
                LIMIT 10
            ) d
        ), '[]'::jsonb),
        'top_batches', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'product_name', product_name,
                'remaining_qty', remaining_qty,
                'unit_cost', unit_cost,
                'total_value', total_value
            ))
            FROM (
                SELECT
                    p.name AS product_name,
                    ROUND(SUM(ib.remaining_quantity), 2) AS remaining_qty,
                    ROUND(AVG(ib.unit_cost), 2) AS unit_cost,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS total_value
                FROM public.inventory_batches ib
                JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY p.id, p.name
                ORDER BY total_value DESC
                LIMIT 15
            ) tb
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

-- 5. Fix get_inventory_value_breakdown: include brand, reference & zero/deficit products cleanly
DROP FUNCTION IF EXISTS public.get_inventory_value_breakdown();
CREATE OR REPLACE FUNCTION public.get_inventory_value_breakdown()
RETURNS TABLE(
    product_id uuid,
    product_name text,
    brand text,
    reference text,
    total_quantity numeric,
    total_value numeric,
    average_unit_cost numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    PERFORM public._require_admin_caller();
    RETURN QUERY
    WITH batch_stats AS (
        SELECT
            b.product_id,
            COALESCE(SUM(b.remaining_quantity), 0) AS net_qty,
            COALESCE(SUM(b.remaining_quantity) FILTER (WHERE b.remaining_quantity > 0), 0) AS pos_qty,
            COALESCE(SUM(b.remaining_quantity * b.unit_cost) FILTER (WHERE b.remaining_quantity > 0), 0) AS pos_val
        FROM public.inventory_batches b
        GROUP BY b.product_id
    )
    SELECT
        p.id AS product_id,
        p.name AS product_name,
        COALESCE(p.brand, '')::TEXT AS brand,
        COALESCE(p.reference, '')::TEXT AS reference,
        COALESCE(bs.net_qty, p.stock_actuel::numeric, 0) AS total_quantity,
        ROUND(COALESCE(bs.pos_val, 0), 2) AS total_value,
        CASE
            WHEN COALESCE(bs.pos_qty, 0) > 0 THEN ROUND(bs.pos_val / bs.pos_qty, 2)
            ELSE ROUND(COALESCE(p.buying_price, 0), 2)
        END AS average_unit_cost
    FROM public.products p
    LEFT JOIN batch_stats bs ON bs.product_id = p.id
    WHERE COALESCE(p.is_active, true) = true
      AND (COALESCE(bs.net_qty, 0) != 0 OR COALESCE(p.stock_actuel, 0) != 0)
    ORDER BY total_value DESC, total_quantity ASC, p.name ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_inventory_value_breakdown() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_inventory_value_breakdown() TO authenticated, service_role;
