-- Admin Dashboard Supplier Analytics:
-- 1. Extend get_dashboard_master_kpi(p_start_date, p_end_date) with:
--    - open_bc_count / open_bc_amount (open supplier bon_commande in pre_orders)
--    - dpo_days, supplier_advance_credit (negative total_debt), supplier_overdue_60
-- 2. Extend get_dashboard_analytics(...) with:
--    - top_suppliers (top 5 suppliers by net purchases with net_purchases, current_debt, share_pct)
-- 3. Preserve _require_admin_caller(), SECURITY DEFINER, search_path, and REVOKE ALL FROM PUBLIC, anon.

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
    v_supplier_overdue_60 NUMERIC(15,2) := 0;
    v_supplier_advance_credit NUMERIC(15,2) := 0;
    v_dso_days NUMERIC(10,1) := 0;
    v_dpo_days NUMERIC(10,1) := 0;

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
    v_open_bc_count INT := 0;
    v_open_bc_amount NUMERIC(15,2) := 0;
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

    -- Receivables / Payables aging (> 30j / > 60j) & advances matching get_debts_workspace summary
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

    SELECT
        ROUND(COALESCE(SUM(inv.amt_30), 0), 2),
        ROUND(COALESCE(SUM(inv.amt_60), 0), 2)
    INTO v_supplier_overdue_30, v_supplier_overdue_60
    FROM public.profiles p
    LEFT JOIN LATERAL (
        SELECT
            SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                FILTER (WHERE (v_local_today - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 30) AS amt_30,
            SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                FILTER (WHERE (v_local_today - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 60) AS amt_60
        FROM public.transactions t
        WHERE t.party_id = p.id
          AND t.category = 'purchase'
          AND COALESCE(t.is_cancelled, false) = false
          AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
    ) inv ON true
    WHERE p.role = 'supplier' AND COALESCE(p.total_debt, 0) > 0;

    SELECT ROUND(COALESCE(SUM(ABS(total_debt)), 0), 2)
    INTO v_supplier_advance_credit
    FROM public.profiles
    WHERE role = 'supplier' AND COALESCE(total_debt, 0) < 0;

    v_dso_days := CASE
        WHEN COALESCE((v_sales->>'net')::numeric, 0) > 0
        THEN ROUND((v_customer_debts / (v_sales->>'net')::numeric) * v_days, 1)
        ELSE 0
    END;

    v_dpo_days := CASE
        WHEN COALESCE((v_purchases->>'net')::numeric, 0) > 0
        THEN ROUND((v_supplier_debts / (v_purchases->>'net')::numeric) * v_days, 1)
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

    -- Operational alerts & Mobile/Devis/BC pipeline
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
        COUNT(*) FILTER (WHERE type = 'devis')::INT,
        ROUND(COALESCE(SUM(COALESCE(total_amount, 0)) FILTER (WHERE type = 'devis'), 0), 2),
        COUNT(*) FILTER (WHERE type = 'bon_commande')::INT,
        ROUND(COALESCE(SUM(COALESCE(total_amount, 0)) FILTER (WHERE type = 'bon_commande'), 0), 2)
    INTO v_open_devis_count, v_open_devis_amount, v_open_bc_count, v_open_bc_amount
    FROM public.pre_orders
    WHERE type IN ('devis', 'bon_commande')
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
        'supplier_overdue_60', v_supplier_overdue_60,
        'supplier_advance_credit', v_supplier_advance_credit,
        'dpo_days', v_dpo_days,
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
            'open_devis_amount', v_open_devis_amount,
            'open_bc_count', v_open_bc_count,
            'open_bc_amount', v_open_bc_amount
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_dashboard_master_kpi(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dashboard_master_kpi(date, date) TO authenticated, service_role;


CREATE OR REPLACE FUNCTION public.get_dashboard_analytics(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_ids uuid[] DEFAULT NULL::uuid[],
    p_target_product_ids uuid[] DEFAULT NULL::uuid[],
    p_target_brands text[] DEFAULT NULL::text[],
    p_donut_grouping text DEFAULT 'Marque'::text,
    p_target_wilayas integer[] DEFAULT NULL::integer[],
    p_target_communes integer[] DEFAULT NULL::integer[],
    p_target_categories text[] DEFAULT NULL::text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_interval TEXT;
    v_is_unfiltered BOOLEAN;
    v_dead_stock_90d_count INT := 0;
    v_sales JSONB;
BEGIN
    PERFORM public._require_admin_caller();

    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('hour', 'day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_is_unfiltered :=
        (p_target_client_ids IS NULL OR COALESCE(array_length(p_target_client_ids, 1), 0) = 0)
        AND (p_target_product_ids IS NULL OR COALESCE(array_length(p_target_product_ids, 1), 0) = 0)
        AND (p_target_brands IS NULL OR COALESCE(array_length(p_target_brands, 1), 0) = 0);

    SELECT COUNT(*)::INT
    INTO v_dead_stock_90d_count
    FROM public.products p
    WHERE COALESCE(p.is_active, true) = true
      AND COALESCE(p.stock_actuel, 0) > 0
      AND NOT EXISTS (
          SELECT 1
          FROM public.transaction_items ti
          JOIN public.transactions tr ON tr.id = ti.transaction_id
          WHERE ti.product_id = p.id
            AND tr.category = 'sale'
            AND COALESCE(tr.is_cancelled, false) = false
            AND tr.created_at >= (CURRENT_TIMESTAMP - INTERVAL '90 days')
      );

    WITH tx_totals AS (
        SELECT t_1.id AS tx_id,
               COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    base_sales AS (
        SELECT
            t.id AS tx_id,
            t.created_at,
            t.category,
            t.party_id,
            ti.product_id,
            ti.product_name,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs,
            p.name AS prod_name,
            p.brand AS prod_brand,
            c.name AS cat_name,
            pr.name AS party_name,
            pr.wilaya_id,
            pr.commune_id,
            w.wilaya_name_latin,
            cm.commune_name_latin
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        LEFT JOIN public.profiles pr ON t.party_id = pr.id
        LEFT JOIN public.categories c ON p.category_id = c.id
        LEFT JOIN public.wilayas w ON pr.wilaya_id = w.wilaya_id
        LEFT JOIN public.communes cm ON pr.commune_id = cm.commune_id
        WHERE (p_target_client_ids IS NULL OR t.party_id = ANY(p_target_client_ids))
          AND (p_target_product_ids IS NULL OR ti.product_id = ANY(p_target_product_ids))
          AND (p_target_brands IS NULL OR p.brand = ANY(p_target_brands))
    ),
    variance_rows AS (
        SELECT
            (date_trunc(v_interval, tv.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
            SUM(CASE WHEN tv.category = 'expense' THEN -COALESCE(tv.total_amount, 0) ELSE COALESCE(tv.total_amount, 0) END) AS profit_adj
        FROM public.transactions tv
        WHERE tv.source = 'cogs_variance'
          AND tv.category IN ('income', 'expense')
          AND COALESCE(tv.is_cancelled, false) = false
          AND tv.created_at >= v_utc_start AND tv.created_at < v_utc_end
          AND (
              v_is_unfiltered
              OR EXISTS (
                  SELECT 1
                  FROM public.transactions pt
                  JOIN public.transaction_items pti ON pti.transaction_id = pt.id
                  LEFT JOIN public.products pp ON pp.id = pti.product_id
                  WHERE pt.id = tv.parent_transaction_id
                    AND (p_target_client_ids IS NULL OR pt.party_id = ANY(p_target_client_ids))
                    AND (p_target_product_ids IS NULL OR pti.product_id = ANY(p_target_product_ids))
                    AND (p_target_brands IS NULL OR pp.brand = ANY(p_target_brands))
              )
          )
        GROUP BY 1
    ),
    supplier_agg AS (
        SELECT
            t.party_id,
            COALESCE(NULLIF(TRIM(pr.name), ''), 'Fournisseur Inconnu') AS label,
            ROUND(SUM(
                CASE
                    WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0)
                    WHEN t.category = 'purchase_return' THEN -ABS(COALESCE(t.total_amount, 0))
                    ELSE 0
                END
            ), 2) AS net_purchases,
            ROUND(MAX(GREATEST(COALESCE(pr.total_debt, 0), 0)), 2) AS current_debt,
            COUNT(*) FILTER (WHERE t.category = 'purchase')::INT AS invoices_count
        FROM public.transactions t
        JOIN public.profiles pr ON pr.id = t.party_id AND pr.role = 'supplier'
        WHERE t.category IN ('purchase', 'purchase_return')
          AND COALESCE(t.is_cancelled, false) = false
          AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
          AND (p_target_wilayas IS NULL OR COALESCE(array_length(p_target_wilayas, 1), 0) = 0 OR pr.wilaya_id = ANY(p_target_wilayas))
          AND (p_target_communes IS NULL OR COALESCE(array_length(p_target_communes, 1), 0) = 0 OR pr.commune_id = ANY(p_target_communes))
        GROUP BY t.party_id, 2
        HAVING SUM(
            CASE
                WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0)
                WHEN t.category = 'purchase_return' THEN -ABS(COALESCE(t.total_amount, 0))
                ELSE 0
            END
        ) > 0
    ),
    supplier_totals AS (
        SELECT COALESCE(SUM(sa.net_purchases), 0) AS total_net
        FROM supplier_agg sa
    )
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', d_date,
                'revenue', revenue,
                'profit', profit,
                'expenses', expenses,
                'collections', collections
            ))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(revenue), 2) AS revenue,
                    ROUND(SUM(profit), 2) AS profit,
                    ROUND(SUM(expenses), 2) AS expenses,
                    ROUND(SUM(collections), 2) AS collections
                FROM (
                    SELECT
                        (date_trunc(v_interval, bs.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END) AS revenue,
                        SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END) AS profit,
                        0::numeric AS expenses,
                        0::numeric AS collections
                    FROM base_sales bs
                    GROUP BY 1

                    UNION ALL

                    SELECT
                        vr.d_date,
                        0::numeric AS revenue,
                        vr.profit_adj AS profit,
                        0::numeric AS expenses,
                        0::numeric AS collections
                    FROM variance_rows vr

                    UNION ALL

                    SELECT
                        (date_trunc(v_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        0::numeric AS revenue,
                        0::numeric AS profit,
                        SUM(ct.amount) AS expenses,
                        0::numeric AS collections
                    FROM public.cash_transactions ct
                    WHERE ct.type = 'expense'
                      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                      AND NOT EXISTS (
                          SELECT 1 FROM public.cash_transactions rev
                          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                      )
                    GROUP BY 1

                    UNION ALL

                    SELECT
                        (date_trunc(v_interval, tc.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        0::numeric AS revenue,
                        0::numeric AS profit,
                        0::numeric AS expenses,
                        SUM(
                            CASE
                                WHEN tc.category = 'sale' THEN COALESCE(tc.amount_paid, 0)
                                WHEN tc.category = 'sale_return' THEN -COALESCE(tc.amount_paid, 0)
                                WHEN tc.category = 'customer_payment' THEN COALESCE(tc.total_amount, 0)
                                ELSE 0
                            END
                        ) AS collections
                    FROM public.transactions tc
                    WHERE tc.category IN ('sale', 'sale_return', 'customer_payment')
                      AND COALESCE(tc.is_cancelled, false) = false
                      AND tc.created_at >= v_utc_start AND tc.created_at < v_utc_end
                      AND (p_target_client_ids IS NULL OR COALESCE(array_length(p_target_client_ids, 1), 0) = 0 OR tc.party_id = ANY(p_target_client_ids))
                    GROUP BY 1
                ) sub
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),

        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue))
            FROM (
                SELECT
                    CASE p_donut_grouping
                        WHEN 'Produit' THEN COALESCE(NULLIF(bs.prod_name, ''), NULLIF(bs.product_name, ''), 'Produit Inconnu')
                        WHEN 'Client' THEN COALESCE(NULLIF(bs.party_name, ''), 'Client Inconnu')
                        WHEN 'Catégorie' THEN COALESCE(NULLIF(bs.cat_name, ''), 'Catégorie Inconnue')
                        WHEN 'Wilaya' THEN COALESCE(NULLIF(bs.wilaya_name_latin, ''), 'Wilaya Inconnue')
                        WHEN 'Commune' THEN COALESCE(NULLIF(bs.commune_name_latin, ''), 'Commune Inconnue')
                        ELSE COALESCE(NULLIF(bs.prod_brand, ''), 'Marque Inconnue')
                    END AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),

        'top_products', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'profit', profit))
            FROM (
                SELECT
                    COALESCE(NULLIF(bs.product_name, ''), NULLIF(bs.prod_name, ''), 'Produit Inconnu') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END), 2) AS profit
                FROM base_sales bs
                WHERE (p_target_categories IS NULL OR COALESCE(array_length(p_target_categories, 1), 0) = 0 OR bs.cat_name = ANY(p_target_categories))
                GROUP BY 1 ORDER BY 2 DESC LIMIT 5
            ) tp
        ), '[]'::jsonb),

        'margin_risk_products', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'label', label,
                'revenue', revenue,
                'profit', profit,
                'margin_pct', CASE WHEN revenue > 0 THEN ROUND((profit / revenue) * 100.0, 1) ELSE 0.0 END
            ))
            FROM (
                SELECT
                    COALESCE(NULLIF(bs.product_name, ''), NULLIF(bs.prod_name, ''), 'Produit Inconnu') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END), 2) AS profit
                FROM base_sales bs
                WHERE (p_target_categories IS NULL OR COALESCE(array_length(p_target_categories, 1), 0) = 0 OR bs.cat_name = ANY(p_target_categories))
                GROUP BY 1
                HAVING SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END) <= 0
                ORDER BY 3 ASC, 2 DESC
                LIMIT 5
            ) mr
        ), '[]'::jsonb),

        'dead_stock_90d_count', v_dead_stock_90d_count,

        'top_clients', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'debt', debt))
            FROM (
                SELECT
                    COALESCE(NULLIF(bs.party_name, ''), 'Client Inconnu') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    ROUND(MAX(GREATEST(COALESCE(pr2.total_debt, 0), 0)), 2) AS debt
                FROM base_sales bs
                LEFT JOIN public.profiles pr2 ON pr2.id = bs.party_id
                WHERE (p_target_wilayas IS NULL OR COALESCE(array_length(p_target_wilayas, 1), 0) = 0 OR bs.wilaya_id = ANY(p_target_wilayas))
                  AND (p_target_communes IS NULL OR COALESCE(array_length(p_target_communes, 1), 0) = 0 OR bs.commune_id = ANY(p_target_communes))
                GROUP BY bs.party_id, 1 ORDER BY 2 DESC LIMIT 5
            ) tc
        ), '[]'::jsonb),

        'top_suppliers', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'label', label,
                'net_purchases', net_purchases,
                'current_debt', current_debt,
                'share_pct', CASE WHEN st.total_net > 0 THEN ROUND((sa.net_purchases / st.total_net) * 100.0, 1) ELSE 0.0 END,
                'invoices_count', invoices_count
            ) ORDER BY net_purchases DESC)
            FROM (
                SELECT * FROM supplier_agg ORDER BY net_purchases DESC LIMIT 5
            ) sa
            CROSS JOIN supplier_totals st
        ), '[]'::jsonb)
    ) INTO v_sales;

    RETURN v_sales;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
