-- Admin Dashboard Phase 1: RPC Consolidation, Accounting Parity & Security Hardening
-- 1. Enforce _require_admin_caller() explicitly inside get_sales_analytics, get_dashboard_master_kpi, and get_dashboard_analytics
-- 2. Align get_sales_analytics.marge_brute and get_dashboard_analytics line_chart profit with cogs_variance
-- 3. Remove duplicate get_comprehensive_financial_report scans inside get_dashboard_master_kpi,
--    relying strictly on get_profit_and_loss parity for gross_profit, net_profit, operating_expenses & non-cash variances
-- 4. Separate low_stock_products (> 0 AND <= stock_minimum) from out_of_stock_products (<= 0)
-- 5. Embed prorated Revenue & NetProfit kpi_targets inside get_dashboard_master_kpi (4 client RPCs -> 2)

CREATE OR REPLACE FUNCTION public.get_sales_analytics(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_brut NUMERIC(15,2) := 0;
    v_remises NUMERIC(15,2) := 0;
    v_retours NUMERIC(15,2) := 0;
    v_net NUMERIC(15,2) := 0;
    v_encaisse NUMERIC(15,2) := 0;
    v_credit NUMERIC(15,2) := 0;
    v_cogs NUMERIC(15,2) := 0;
    v_cogs_variance NUMERIC(15,2) := 0;
    v_marge_brute NUMERIC(15,2) := 0;
    v_nb_factures INT := 0;
    v_panier_moyen NUMERIC(15,2) := 0;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    PERFORM public._require_admin_caller();

    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) + COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) WHEN category = 'sale_return' THEN -COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(amount_paid, 0) WHEN category = 'sale_return' THEN -COALESCE(amount_paid, 0) ELSE 0 END), 0), 2),
        COUNT(CASE WHEN category = 'sale' THEN 1 END)
    INTO v_brut, v_remises, v_retours, v_net, v_encaisse, v_nb_factures
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    v_credit := ROUND(v_net - v_encaisse, 2);

    SELECT ROUND(COALESCE(SUM(
        CASE
            WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0)
            WHEN t.category = 'sale_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
            ELSE 0
        END
    ), 0), 2)
    INTO v_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON t.id = ti.transaction_id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(
        CASE WHEN category = 'expense' THEN COALESCE(total_amount, 0) ELSE -COALESCE(total_amount, 0) END
    ), 0), 2)
    INTO v_cogs_variance
    FROM public.transactions
    WHERE source = 'cogs_variance'
      AND category IN ('income', 'expense')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    v_marge_brute := ROUND(v_net - (v_cogs + v_cogs_variance), 2);
    IF v_nb_factures > 0 THEN
        v_panier_moyen := ROUND(v_net / v_nb_factures, 2);
    END IF;

    RETURN jsonb_build_object(
        'brut', v_brut,
        'remises', v_remises,
        'retours', v_retours,
        'net', v_net,
        'encaisse', v_encaisse,
        'credit', v_credit,
        'cogs_variance', v_cogs_variance,
        'marge_brute', v_marge_brute,
        'nb_factures', v_nb_factures,
        'panier_moyen', v_panier_moyen
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_sales_analytics(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_sales_analytics(date, date) TO authenticated, service_role;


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
    v_customer_debts NUMERIC(15,2);
    v_supplier_debts NUMERIC(15,2);
    v_liquidity NUMERIC(15,2);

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

    SELECT ROUND(COALESCE(SUM(opening_balance), 0) + COALESCE(SUM(tx_net), 0), 2)
    INTO v_liquidity
    FROM (
        SELECT
            cr.id,
            COALESCE(cr.opening_balance, 0) AS opening_balance,
            (
                SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id
            ) AS tx_net
        FROM public.cash_registers cr
        WHERE COALESCE(cr.is_closed, false) = false
    ) reg;
    v_liquidity := COALESCE(v_liquidity, 0);

    -- Single source of truth for P&L (includes cogs_variance, inventory gains/losses & register adjustments)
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

    -- Operational alerts (strictly disjoint low stock vs out-of-stock/negative)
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
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) > 0 AND COALESCE(stock_actuel, 0) <= COALESCE(stock_minimum, 0))::INT,
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) <= 0)::INT
    INTO v_low_stock_products, v_out_of_stock_products
    FROM public.products
    WHERE COALESCE(is_active, true) = true;

    SELECT
        COUNT(DISTINCT ib.product_id)::INT,
        COUNT(DISTINCT ib.product_id) FILTER (
            WHERE COALESCE(ib.unit_cost, 0) <= 0 OR COALESCE(p.buying_price, 0) <= 0
        )::INT
    INTO v_deficit_products_count, v_deficit_uncosted_count
    FROM public.inventory_batches ib
    LEFT JOIN public.products p ON p.id = ib.product_id
    WHERE ib.remaining_quantity < 0;

    RETURN jsonb_build_object(
        'sales', v_sales,
        'purchases', v_purchases,
        'stock_value', v_stock,
        'customer_debts', v_customer_debts,
        'supplier_debts', v_supplier_debts,
        'expenses', v_expenses,
        'pnl_total_expenses', v_pnl_total_expenses,
        'pnl_non_cash_expenses', v_pnl_non_cash_expenses,
        'pnl_other_income', v_pnl_other_income,
        'liquidity', v_liquidity,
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
            'deficit_uncosted_count', v_deficit_uncosted_count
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
    )
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'revenue', revenue, 'profit', profit, 'expenses', expenses))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(revenue), 2) AS revenue,
                    ROUND(SUM(profit), 2) AS profit,
                    ROUND(SUM(expenses), 2) AS expenses
                FROM (
                    SELECT
                        (date_trunc(v_interval, bs.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END) AS revenue,
                        SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END) AS profit,
                        0::numeric AS expenses
                    FROM base_sales bs
                    GROUP BY 1

                    UNION ALL

                    SELECT
                        vr.d_date,
                        0::numeric AS revenue,
                        vr.profit_adj AS profit,
                        0::numeric AS expenses
                    FROM variance_rows vr

                    UNION ALL

                    SELECT
                        (date_trunc(v_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        0::numeric AS revenue,
                        0::numeric AS profit,
                        SUM(ct.amount) AS expenses
                    FROM public.cash_transactions ct
                    WHERE ct.type = 'expense'
                      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                      AND NOT EXISTS (
                          SELECT 1 FROM public.cash_transactions rev
                          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                      )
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

        'best_days_by_weekday', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'sales_count', sales_count) ORDER BY dow_num ASC)
            FROM (
                SELECT
                    EXTRACT(ISODOW FROM bs.created_at AT TIME ZONE 'Africa/Algiers')::INT AS dow_num,
                    CASE EXTRACT(ISODOW FROM bs.created_at AT TIME ZONE 'Africa/Algiers')::INT
                        WHEN 1 THEN 'Lundi'
                        WHEN 2 THEN 'Mardi'
                        WHEN 3 THEN 'Mercredi'
                        WHEN 4 THEN 'Jeudi'
                        WHEN 5 THEN 'Vendredi'
                        WHEN 6 THEN 'Samedi'
                        WHEN 7 THEN 'Dimanche'
                    END AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    COUNT(DISTINCT bs.tx_id) FILTER (WHERE bs.category = 'sale') AS sales_count
                FROM base_sales bs
                GROUP BY 1, 2
            ) wd
        ), '[]'::jsonb),

        'best_days_by_date', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'sales_count', sales_count))
            FROM (
                SELECT
                    to_char((bs.created_at AT TIME ZONE 'Africa/Algiers')::DATE, 'DD/MM/YYYY') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    COUNT(DISTINCT bs.tx_id) FILTER (WHERE bs.category = 'sale') AS sales_count
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) dt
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
        ), '[]'::jsonb)
    ) INTO v_sales;

    RETURN v_sales;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
