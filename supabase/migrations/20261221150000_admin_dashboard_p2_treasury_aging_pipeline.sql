-- Admin Dashboard Phase 2: Treasury Split, Receivables/Payables Aging (> 30j / DSO),
-- Stock Retail Potential/Units & Mobile Orders / Open Devis Pipeline

CREATE OR REPLACE FUNCTION public.get_dashboard_master_kpi(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_local_today DATE := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_start_d DATE;
    v_end_d DATE;
    v_prev_start DATE;
    v_prev_end DATE;
    v_days INT;

    v_sales JSONB;
    v_purchases JSONB;
    v_stock NUMERIC(15,2);
    v_stock_total_units BIGINT := 0;
    v_stock_retail_value NUMERIC(15,2) := 0;

    v_customer_debts NUMERIC(15,2);
    v_supplier_debts NUMERIC(15,2);
    v_customer_overdue_30 NUMERIC(15,2) := 0;
    v_supplier_overdue_30 NUMERIC(15,2) := 0;
    v_dso_days NUMERIC(10,1) := 0;

    v_liquidity NUMERIC(15,2) := 0;
    v_admin_liquidity NUMERIC(15,2) := 0;
    v_drivers_liquidity NUMERIC(15,2) := 0;

    v_pnl JSONB;
    v_gross_profit NUMERIC(15,2);
    v_net_profit NUMERIC(15,2);
    v_expenses NUMERIC(15,2);
    v_pnl_total_expenses NUMERIC(15,2);
    v_pnl_non_cash_expenses NUMERIC(15,2);
    v_pnl_other_income NUMERIC(15,2);

    v_prev_sales JSONB;
    v_prev_purchases JSONB;
    v_prev_pnl JSONB;
    v_prev_expenses NUMERIC(15,2);
    v_prev_net_profit NUMERIC(15,2);

    v_target_revenue NUMERIC(15,2);
    v_target_net_profit NUMERIC(15,2);

    v_open_driver_registers INT := 0;
    v_due_collection_reminders INT := 0;
    v_low_stock_products INT := 0;
    v_out_of_stock_products INT := 0;
    v_deficit_products_count INT := 0;
    v_deficit_uncosted_count INT := 0;
    v_pending_orders_count INT := 0;
    v_pending_orders_amount NUMERIC(15,2) := 0;
    v_open_devis_count INT := 0;
    v_open_devis_amount NUMERIC(15,2) := 0;
BEGIN
    PERFORM public._require_admin_caller();

    v_start_d := COALESCE(p_start_date, date_trunc('month', v_local_today)::DATE);
    v_end_d := COALESCE(p_end_date, v_local_today);
    IF v_end_d < v_start_d THEN v_end_d := v_start_d; END IF;

    v_days := (v_end_d - v_start_d) + 1;
    v_prev_end := (v_start_d - INTERVAL '1 day')::DATE;
    v_prev_start := (v_prev_end - ((v_days - 1) || ' days')::INTERVAL)::DATE;

    v_sales := public.get_sales_analytics(v_start_d, v_end_d);
    v_purchases := public.get_purchases_analytics(v_start_d, v_end_d);
    v_stock := ROUND(COALESCE((public.get_current_inventory_value())::numeric, 0), 2);
    v_customer_debts := COALESCE(public.get_total_customer_debts(), 0);
    v_supplier_debts := COALESCE(public.get_total_supplier_debts(), 0);

    -- Stock physical units & retail valuation (active SKUs) + low/out-of-stock alerts
    SELECT
        COALESCE(SUM(GREATEST(COALESCE(stock_actuel, 0), 0)), 0)::BIGINT,
        ROUND(COALESCE(SUM(GREATEST(COALESCE(stock_actuel, 0), 0) * COALESCE(price_per_unit, 0)), 0), 2),
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) > 0 AND COALESCE(stock_actuel, 0) <= COALESCE(stock_minimum, 0))::INT,
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) <= 0)::INT
    INTO v_stock_total_units, v_stock_retail_value, v_low_stock_products, v_out_of_stock_products
    FROM public.products
    WHERE COALESCE(is_active, true) = true;

    -- Treasury split (Admin vs Drivers) matching get_analytics_liquidity
    SELECT
        ROUND(COALESCE(SUM(live_balance), 0), 2),
        ROUND(COALESCE(SUM(live_balance) FILTER (WHERE reg_type = 'admin'), 0), 2),
        ROUND(COALESCE(SUM(live_balance) FILTER (WHERE reg_type != 'admin'), 0), 2)
    INTO v_liquidity, v_admin_liquidity, v_drivers_liquidity
    FROM (
        SELECT
            cr.id,
            COALESCE(cr.type, 'driver') AS reg_type,
            COALESCE(cr.opening_balance, 0) + COALESCE((
                SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id
            ), 0) AS live_balance
        FROM public.cash_registers cr
        WHERE COALESCE(cr.is_closed, false) = false
    ) reg;
    v_liquidity := COALESCE(v_liquidity, 0);
    v_admin_liquidity := COALESCE(v_admin_liquidity, 0);
    v_drivers_liquidity := COALESCE(v_drivers_liquidity, 0);

    -- Receivables / Payables aging (> 30j) matching get_debts_workspace summary
    SELECT ROUND(COALESCE(SUM(
        COALESCE((
            SELECT SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
            FROM public.transactions t
            WHERE t.party_id = p.id
              AND t.category = 'sale'
              AND COALESCE(t.is_cancelled, false) = false
              AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
              AND (v_local_today - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 30
        ), 0)
    ), 0), 2)
    INTO v_customer_overdue_30
    FROM public.profiles p
    WHERE p.role = 'customer' AND COALESCE(p.total_debt, 0) > 0;

    SELECT ROUND(COALESCE(SUM(
        COALESCE((
            SELECT SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
            FROM public.transactions t
            WHERE t.party_id = p.id
              AND t.category = 'purchase'
              AND COALESCE(t.is_cancelled, false) = false
              AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
              AND (v_local_today - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 30
        ), 0)
    ), 0), 2)
    INTO v_supplier_overdue_30
    FROM public.profiles p
    WHERE p.role = 'supplier' AND COALESCE(p.total_debt, 0) > 0;

    v_dso_days := CASE
        WHEN COALESCE((v_sales->>'net')::numeric, 0) > 0
        THEN ROUND((v_customer_debts / (v_sales->>'net')::numeric) * v_days, 1)
        ELSE 0
    END;

    -- Single source of truth for P&L
    v_pnl := public.get_profit_and_loss(v_start_d, v_end_d);
    v_gross_profit := ROUND(COALESCE((v_pnl->'summary'->>'gross_profit')::numeric, 0), 2);
    v_net_profit := ROUND(COALESCE((v_pnl->'summary'->>'net_profit')::numeric, 0), 2);
    v_expenses := ROUND(COALESCE((v_pnl->'expenses'->>'operating_expenses')::numeric, 0), 2);
    v_pnl_total_expenses := ROUND(COALESCE((v_pnl->'expenses'->>'total_expenses')::numeric, 0), 2);
    v_pnl_non_cash_expenses := ROUND(v_pnl_total_expenses - v_expenses, 2);
    v_pnl_other_income := ROUND(
        COALESCE((v_pnl->'revenue'->>'total_revenue')::numeric, 0) -
        COALESCE((v_pnl->'revenue'->>'net_sales')::numeric, 0),
        2
    );

    -- Previous period N-1
    v_prev_sales := public.get_sales_analytics(v_prev_start, v_prev_end);
    v_prev_purchases := public.get_purchases_analytics(v_prev_start, v_prev_end);
    v_prev_pnl := public.get_profit_and_loss(v_prev_start, v_prev_end);
    v_prev_net_profit := ROUND(COALESCE((v_prev_pnl->'summary'->>'net_profit')::numeric, 0), 2);
    v_prev_expenses := ROUND(COALESCE((v_prev_pnl->'expenses'->>'operating_expenses')::numeric, 0), 2);

    -- Embedded prorated KPI targets
    v_target_revenue := public.get_prorated_kpi_target('Revenue', v_start_d, v_end_d, NULL);
    v_target_net_profit := public.get_prorated_kpi_target('NetProfit', v_start_d, v_end_d, NULL);

    -- Operational alerts & Mobile/Devis pipeline
    SELECT COUNT(*)::INT
    INTO v_open_driver_registers
    FROM public.cash_registers
    WHERE COALESCE(type, 'driver') != 'admin'
      AND COALESCE(is_closed, false) = false;

    SELECT COUNT(*)::INT
    INTO v_due_collection_reminders
    FROM public.collection_reminders
    WHERE status = 'pending'
      AND due_date <= v_local_today;

    SELECT
        COUNT(DISTINCT ib.product_id)::INT,
        COUNT(DISTINCT ib.product_id) FILTER (
            WHERE COALESCE(ib.unit_cost, 0) <= 0 OR COALESCE(p.buying_price, 0) <= 0
        )::INT
    INTO v_deficit_products_count, v_deficit_uncosted_count
    FROM public.inventory_batches ib
    LEFT JOIN public.products p ON p.id = ib.product_id
    WHERE ib.remaining_quantity < 0;

    SELECT
        COUNT(*)::INT,
        ROUND(COALESCE(SUM(COALESCE(total_amount, 0)), 0), 2)
    INTO v_pending_orders_count, v_pending_orders_amount
    FROM public.orders
    WHERE status = 'pending';

    SELECT
        COUNT(*)::INT,
        ROUND(COALESCE(SUM(COALESCE(total_amount, 0)), 0), 2)
    INTO v_open_devis_count, v_open_devis_amount
    FROM public.pre_orders
    WHERE type = 'devis'
      AND converted_transaction_id IS NULL
      AND status IN ('Brouillon', 'Envoyé', 'Confirmé', 'Validé');

    RETURN jsonb_build_object(
        'sales', v_sales,
        'purchases', v_purchases,
        'stock_value', v_stock,
        'stock_total_units', v_stock_total_units,
        'stock_retail_value', v_stock_retail_value,
        'customer_debts', v_customer_debts,
        'customer_overdue_30', v_customer_overdue_30,
        'dso_days', v_dso_days,
        'supplier_debts', v_supplier_debts,
        'supplier_overdue_30', v_supplier_overdue_30,
        'expenses', v_expenses,
        'pnl_total_expenses', v_pnl_total_expenses,
        'pnl_non_cash_expenses', v_pnl_non_cash_expenses,
        'pnl_other_income', v_pnl_other_income,
        'liquidity', v_liquidity,
        'admin_liquidity', v_admin_liquidity,
        'drivers_liquidity', v_drivers_liquidity,
        'gross_profit', v_gross_profit,
        'net_profit', v_net_profit,
        'fifo_net_profit', v_net_profit,
        'targets', jsonb_build_object(
            'revenue', COALESCE(v_target_revenue, 0),
            'net_profit', COALESCE(v_target_net_profit, 0)
        ),
        'previous_period', jsonb_build_object(
            'start_date', v_prev_start,
            'end_date', v_prev_end,
            'revenue', ROUND(COALESCE((v_prev_sales->>'net')::numeric, 0), 2),
            'gross_margin', ROUND(COALESCE((v_prev_sales->>'marge_brute')::numeric, 0), 2),
            'net_profit', v_prev_net_profit,
            'purchases', ROUND(COALESCE((v_prev_purchases->>'net')::numeric, 0), 2),
            'expenses', v_prev_expenses
        ),
        'alerts', jsonb_build_object(
            'open_driver_registers', v_open_driver_registers,
            'due_collection_reminders', v_due_collection_reminders,
            'low_stock_products', v_low_stock_products,
            'out_of_stock_products', v_out_of_stock_products,
            'deficit_products_count', v_deficit_products_count,
            'deficit_uncosted_count', v_deficit_uncosted_count,
            'pending_orders_count', v_pending_orders_count,
            'pending_orders_amount', v_pending_orders_amount,
            'open_devis_count', v_open_devis_count,
            'open_devis_amount', v_open_devis_amount
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_dashboard_master_kpi(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dashboard_master_kpi(date, date) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
