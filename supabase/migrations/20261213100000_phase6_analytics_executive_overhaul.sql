-- Phase 6: Rapport Financier (Analytique 360) Executive Overhaul
-- 1. Anchors Inventory, Liquidity, and Debts historical curves backwards from live balances
--    (eliminating the -18.2M DA stock gap, opening_balance cash omission, and 50 DA supplier debt gap).
-- 2. Generates exact p_interval ('day', 'week', 'month', 'year') buckets in SQL across all RPCs.
-- 3. Upgrades get_analytics_sales to support multi-select arrays, filtered KPI summaries,
--    selected donut grouping, and top breakdown rows.
-- 4. Adds KPI summaries and breakdown tables to purchases and expenses analytics.

-- =====================================================================
-- 1. SALES ANALYTICS (Multi-select arrays + Filtered KPIs + Breakdown)
-- =====================================================================
DROP FUNCTION IF EXISTS public.get_analytics_sales(date, date, text, uuid, uuid, text);

CREATE OR REPLACE FUNCTION public.get_analytics_sales(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_ids uuid[] DEFAULT NULL::uuid[],
    p_target_product_ids uuid[] DEFAULT NULL::uuid[],
    p_target_brands text[] DEFAULT NULL::text[],
    p_donut_grouping text DEFAULT 'Marque'::text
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
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
    v_brut NUMERIC(15,2) := 0;
    v_remises NUMERIC(15,2) := 0;
    v_retours NUMERIC(15,2) := 0;
    v_net NUMERIC(15,2) := 0;
    v_cogs NUMERIC(15,2) := 0;
    v_gross_margin NUMERIC(15,2) := 0;
    v_nb_factures INT := 0;
    v_result JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, CURRENT_DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH tx_totals AS (
        SELECT
            t_1.id AS tx_id,
            t_1.category,
            t_1.created_at,
            t_1.party_id,
            COALESCE(t_1.total_amount, 0) AS tx_total,
            COALESCE(t_1.discount, 0) AS tx_discount,
            NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    scoped AS (
        SELECT
            tt.tx_id,
            (date_trunc(v_interval, tt.created_at AT TIME ZONE 'Africa/Algiers'))::DATE AS bucket_date,
            tt.category,
            ti.quantity,
            COALESCE(ti.total_price, 0) AS line_gross,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS line_net,
            CASE
                WHEN tt.category = 'sale'
                    THEN GREATEST(COALESCE(ti.total_price, 0) - COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price), 0)
                ELSE 0
            END AS line_discount,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs,
            COALESCE(NULLIF(p.brand, ''), NULLIF(ti.product_brand, ''), 'Marque Inconnue') AS brand_label,
            COALESCE(NULLIF(c.name, ''), 'Catégorie Inconnue') AS cat_label,
            COALESCE(NULLIF(pr.name, ''), 'Client Anonyme') AS client_label,
            COALESCE(NULLIF(p.name, ''), NULLIF(ti.product_name, ''), 'Produit Inconnu') AS product_label
        FROM tx_totals tt
        JOIN public.transaction_items ti ON ti.transaction_id = tt.tx_id
        LEFT JOIN public.products p ON ti.product_id = p.id
        LEFT JOIN public.categories c ON p.category_id = c.id
        LEFT JOIN public.profiles pr ON tt.party_id = pr.id
        WHERE (p_target_client_ids IS NULL OR COALESCE(array_length(p_target_client_ids, 1), 0) = 0 OR tt.party_id = ANY(p_target_client_ids))
          AND (p_target_product_ids IS NULL OR COALESCE(array_length(p_target_product_ids, 1), 0) = 0 OR ti.product_id = ANY(p_target_product_ids))
          AND (p_target_brands IS NULL OR COALESCE(array_length(p_target_brands, 1), 0) = 0 OR COALESCE(NULLIF(p.brand, ''), ti.product_brand) = ANY(p_target_brands))
    ),
    kpi_agg AS (
        SELECT
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN line_net + line_discount ELSE 0 END), 0), 2) AS brut,
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN line_discount ELSE 0 END), 0), 2) AS remises,
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN ABS(line_net) ELSE 0 END), 0), 2) AS retours,
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN line_net ELSE -ABS(line_net) END), 0), 2) AS net,
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN line_cogs ELSE -line_cogs END), 0), 2) AS cogs,
            COUNT(DISTINCT tx_id) FILTER (WHERE category = 'sale') AS nb_factures
        FROM scoped
    ),
    buckets AS (
        SELECT gs::DATE AS bucket_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    line_agg AS (
        SELECT
            bucket_date,
            ROUND(SUM(CASE WHEN category = 'sale' THEN line_net ELSE -ABS(line_net) END), 2) AS revenue,
            ROUND(SUM(CASE WHEN category = 'sale' THEN (line_net - line_cogs) ELSE -(ABS(line_net) - line_cogs) END), 2) AS profit
        FROM scoped
        GROUP BY 1
    ),
    donut_ranked AS (
        SELECT
            CASE p_donut_grouping
                WHEN 'Catégorie' THEN cat_label
                WHEN 'Client' THEN client_label
                WHEN 'Produit' THEN product_label
                ELSE brand_label
            END AS label,
            ROUND(SUM(CASE WHEN category = 'sale' THEN line_net ELSE -ABS(line_net) END), 2) AS revenue,
            ROUND(SUM(CASE WHEN category = 'sale' THEN line_cogs ELSE -line_cogs END), 2) AS cogs,
            ROUND(SUM(CASE WHEN category = 'sale' THEN (line_net - line_cogs) ELSE -(ABS(line_net) - line_cogs) END), 2) AS profit,
            ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN quantity ELSE -quantity END), 0), 2) AS qty
        FROM scoped
        GROUP BY 1
        HAVING SUM(CASE WHEN category = 'sale' THEN line_net ELSE -ABS(line_net) END) <> 0
    )
    SELECT jsonb_build_object(
        'summary', (
            SELECT jsonb_build_object(
                'brut', brut,
                'remises', remises,
                'retours', retours,
                'net', net,
                'cogs', cogs,
                'gross_margin', ROUND(net - cogs, 2),
                'margin_percent', CASE WHEN net > 0 THEN ROUND(((net - cogs) / net) * 100, 1) ELSE 0 END,
                'nb_factures', nb_factures
            )
            FROM kpi_agg
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', b.bucket_date,
                'revenue', COALESCE(l.revenue, 0),
                'profit', COALESCE(l.profit, 0)
            ) ORDER BY b.bucket_date ASC)
            FROM buckets b
            LEFT JOIN line_agg l ON l.bucket_date = b.bucket_date
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue) ORDER BY revenue DESC)
            FROM (
                SELECT label, revenue FROM donut_ranked WHERE revenue > 0 ORDER BY revenue DESC LIMIT 10
            ) d
        ), '[]'::jsonb),
        'top_breakdown', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'label', label,
                'revenue', revenue,
                'cogs', cogs,
                'profit', profit,
                'margin_percent', CASE WHEN revenue > 0 THEN ROUND((profit / revenue) * 100, 1) ELSE 0 END,
                'qty', qty
            ) ORDER BY revenue DESC)
            FROM (
                SELECT * FROM donut_ranked ORDER BY revenue DESC LIMIT 15
            ) tb
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_sales(date, date, text, uuid[], uuid[], text[], text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_sales(date, date, text, uuid[], uuid[], text[], text) TO authenticated;

-- =====================================================================
-- 2. PURCHASES ANALYTICS (Bucketed + Summary KPIs + Top Suppliers Table)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_analytics_purchases(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_supplier_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_interval TEXT;
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
BEGIN
    v_utc_start := COALESCE(p_start_date, CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, CURRENT_DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH buckets AS (
        SELECT gs::DATE AS bucket_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    purch_summary AS (
        SELECT
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0) ELSE 0 END), 0), 2) AS brut,
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.discount, 0) ELSE 0 END), 0), 2) AS remises,
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase_return' THEN COALESCE(t.total_amount, 0) ELSE 0 END), 0), 2) AS retours,
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) WHEN t.category = 'purchase_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END), 0), 2) AS net,
            COUNT(*) FILTER (WHERE t.category = 'purchase') AS nb_factures
        FROM public.transactions t
        WHERE t.category IN ('purchase', 'purchase_return')
          AND COALESCE(t.is_cancelled, false) = false
          AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
          AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
    ),
    line_sub AS (
        SELECT
            bucket_date,
            ROUND(SUM(purchase_cost), 2) AS purchase_cost,
            ROUND(SUM(expense_cost), 2) AS expense_cost
        FROM (
            SELECT
                (date_trunc(v_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::DATE AS bucket_date,
                SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) WHEN t.category = 'purchase_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END) AS purchase_cost,
                0::numeric AS expense_cost
            FROM public.transactions t
            WHERE t.category IN ('purchase', 'purchase_return')
              AND COALESCE(t.is_cancelled, false) = false
              AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
              AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
            GROUP BY 1

            UNION ALL

            SELECT
                (date_trunc(v_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::DATE AS bucket_date,
                0::numeric AS purchase_cost,
                SUM(ct.amount) AS expense_cost
            FROM public.cash_transactions ct
            WHERE ct.type = 'expense'
              AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
              AND (p_target_supplier_id IS NULL)
              AND NOT EXISTS (
                  SELECT 1 FROM public.cash_transactions rev
                  WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
              )
            GROUP BY 1
        ) s
        GROUP BY 1
    ),
    supplier_agg AS (
        SELECT
            COALESCE(NULLIF(pr.name, ''), 'Fournisseur Inconnu') AS label,
            ROUND(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END), 2) AS cost,
            COUNT(*) FILTER (WHERE t.category = 'purchase') AS invoices_count
        FROM public.transactions t
        LEFT JOIN public.profiles pr ON t.party_id = pr.id
        WHERE t.category IN ('purchase', 'purchase_return')
          AND COALESCE(t.is_cancelled, false) = false
          AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
          AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
        GROUP BY 1
        HAVING SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END) > 0
    )
    SELECT jsonb_build_object(
        'summary', (
            SELECT jsonb_build_object(
                'brut', brut,
                'remises', remises,
                'retours', retours,
                'net', net,
                'nb_factures', nb_factures
            )
            FROM purch_summary
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', b.bucket_date,
                'purchase_cost', COALESCE(l.purchase_cost, 0),
                'expense_cost', COALESCE(l.expense_cost, 0)
            ) ORDER BY b.bucket_date ASC)
            FROM buckets b
            LEFT JOIN line_sub l ON l.bucket_date = b.bucket_date
        ), '[]'::jsonb),
        'donut_suppliers', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost, 'invoices_count', invoices_count) ORDER BY cost DESC)
            FROM (SELECT * FROM supplier_agg ORDER BY cost DESC LIMIT 10) d1
        ), '[]'::jsonb),
        'donut_expenses', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (
                SELECT
                    COALESCE(ec.name, 'Divers') AS label,
                    ROUND(SUM(ct.amount), 2) AS cost
                FROM public.cash_transactions ct
                LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                  AND (p_target_supplier_id IS NULL)
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) d2
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_purchases(date, date, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_purchases(date, date, text, uuid) TO authenticated;

-- =====================================================================
-- 3. EXPENSES ANALYTICS (Bucketed + KPI Summary + Top 15 Details)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_analytics_expenses(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_interval TEXT;
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
BEGIN
    v_utc_start := COALESCE(p_start_date, CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, CURRENT_DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH valid_expenses AS (
        SELECT
            ct.id,
            ROUND(ct.amount, 2) AS amount,
            ct.title,
            ct.timestamp,
            COALESCE(ec.name, 'Divers') AS category_name
        FROM public.cash_transactions ct
        LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
        WHERE ct.type = 'expense'
          AND ct.timestamp >= v_utc_start
          AND ct.timestamp < v_utc_end
          AND NOT EXISTS (
              SELECT 1 FROM public.cash_transactions rev
              WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
          )
    ),
    buckets AS (
        SELECT gs::DATE AS bucket_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    line_agg AS (
        SELECT
            (date_trunc(v_interval, ve.timestamp AT TIME ZONE 'Africa/Algiers'))::DATE AS bucket_date,
            ROUND(SUM(ve.amount), 2) AS expense_cost
        FROM valid_expenses ve
        GROUP BY 1
    ),
    cat_agg AS (
        SELECT
            category_name AS label,
            ROUND(SUM(amount), 2) AS cost
        FROM valid_expenses
        GROUP BY 1
        ORDER BY 2 DESC
    )
    SELECT jsonb_build_object(
        'summary', jsonb_build_object(
            'total_expenses', COALESCE((SELECT ROUND(SUM(amount), 2) FROM valid_expenses), 0),
            'expense_count', COALESCE((SELECT COUNT(*) FROM valid_expenses), 0),
            'avg_expense', COALESCE((SELECT ROUND(AVG(amount), 2) FROM valid_expenses), 0),
            'top_category', COALESCE((SELECT label FROM cat_agg LIMIT 1), 'Aucune')
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', b.bucket_date,
                'expense_cost', COALESCE(l.expense_cost, 0)
            ) ORDER BY b.bucket_date ASC)
            FROM buckets b
            LEFT JOIN line_agg l ON l.bucket_date = b.bucket_date
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (SELECT * FROM cat_agg LIMIT 10) d
        ), '[]'::jsonb),
        'top_expenses', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'Id', ve.id,
                'Amount', ve.amount,
                'Title', ve.title,
                'Timestamp', ve.timestamp,
                'ExpenseCategoryName', ve.category_name
            ) ORDER BY ve.amount DESC, ve.timestamp DESC)
            FROM (SELECT * FROM valid_expenses ORDER BY amount DESC, timestamp DESC LIMIT 15) ve
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_expenses(date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_expenses(date, date, text) TO authenticated;

-- =====================================================================
-- 4. INVENTORY ANALYTICS (Backwards-Anchored to Live FIFO Batches + Interval)
-- =====================================================================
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
    v_local_today := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    -- Live FIFO stock anchor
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
    daily_deltas AS (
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
            'low_stock_count', COALESCE((
                SELECT COUNT(*)
                FROM public.products p
                WHERE COALESCE(p.is_active, true) = true
                  AND COALESCE(p.stock_actuel, 0) <= COALESCE(p.stock_minimum, 0)
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0)
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', bucket_date, 'stock_value', stock_value) ORDER BY bucket_date ASC)
            FROM bucket_series
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'stock_value', stock_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(p.brand, ''), 'Sans Marque') AS label,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS stock_value
                FROM public.inventory_batches ib
                JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY 1
                HAVING SUM(ib.remaining_quantity * ib.unit_cost) > 0
                ORDER BY stock_value DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),
        'top_products', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'qty', qty, 'stock_value', stock_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(p.name, ''), 'Produit Inconnu') AS label,
                    ROUND(SUM(ib.remaining_quantity), 2) AS qty,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS stock_value
                FROM public.inventory_batches ib
                JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY p.id, 1
                HAVING SUM(ib.remaining_quantity * ib.unit_cost) > 0
                ORDER BY stock_value DESC LIMIT 15
            ) tp
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_inventory(date, date, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_inventory(date, date, text, text) TO authenticated;

-- =====================================================================
-- 5. LIQUIDITY ANALYTICS (Includes opening_balance + Active Registers + Interval)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_analytics_liquidity(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_account_id uuid DEFAULT NULL::uuid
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
    v_current_liquidity NUMERIC(15,2) := 0;
    v_admin_balance NUMERIC(15,2) := 0;
    v_drivers_balance NUMERIC(15,2) := 0;
    v_open_driver_count INT := 0;
BEGIN
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH register_balances AS (
        SELECT
            cr.id,
            COALESCE(cr.type, 'driver') AS register_type,
            COALESCE(cr.is_closed, false) AS is_closed,
            COALESCE(pr.name, CASE WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin' ELSE 'Livreur' END) AS owner_name,
            COALESCE(cr.opening_balance, 0) AS opening_balance,
            ROUND(COALESCE(cr.opening_balance, 0) + COALESCE((
                SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id
            ), 0), 2) AS live_balance
        FROM public.cash_registers cr
        LEFT JOIN public.profiles pr ON cr.driver_id = pr.id
        WHERE (p_target_account_id IS NULL OR cr.id = p_target_account_id OR cr.driver_id = p_target_account_id)
    ),
    open_totals AS (
        SELECT
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed), 0) AS total_liq,
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed AND register_type = 'admin'), 0) AS admin_bal,
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed AND register_type != 'admin'), 0) AS drivers_bal,
            COUNT(*) FILTER (WHERE NOT is_closed AND register_type != 'admin')::INT AS open_drivers
        FROM register_balances
    ),
    daily_cash_flows AS (
        SELECT d_date, SUM(delta) AS daily_net
        FROM (
            -- Register opening float enters active cash on register opening date
            SELECT
                (COALESCE(cr.opened_at, cr.created_at) AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                COALESCE(cr.opening_balance, 0) AS delta
            FROM public.cash_registers cr
            WHERE COALESCE(cr.opening_balance, 0) <> 0
              AND (p_target_account_id IS NULL OR cr.id = p_target_account_id OR cr.driver_id = p_target_account_id)

            UNION ALL

            SELECT
                (t.timestamp AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END AS delta
            FROM public.cash_transactions t
            LEFT JOIN public.cash_registers r ON t.register_id = r.id
            WHERE (p_target_account_id IS NULL OR t.register_id = p_target_account_id OR r.driver_id = p_target_account_id)
        ) flows
        GROUP BY 1
    ),
    buckets AS (
        SELECT
            gs::DATE AS bucket_date,
            ((gs::DATE + v_step) - INTERVAL '1 day')::DATE AS bucket_close_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    line_series AS (
        SELECT
            b.bucket_date,
            ROUND((SELECT total_liq FROM open_totals) - COALESCE((
                SELECT SUM(f.daily_net)
                FROM daily_cash_flows f
                WHERE f.d_date > b.bucket_close_date
            ), 0), 2) AS balance
        FROM buckets b
    )
    SELECT jsonb_build_object(
        'summary', (
            SELECT jsonb_build_object(
                'total_liquidity', total_liq,
                'admin_balance', admin_bal,
                'drivers_balance', drivers_bal,
                'open_driver_count', open_drivers
            )
            FROM open_totals
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', bucket_date, 'balance', balance) ORDER BY bucket_date ASC)
            FROM line_series
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'balance', balance))
            FROM (
                SELECT
                    CASE
                        WHEN register_type = 'admin' THEN owner_name || ' (Admin)'
                        ELSE owner_name
                    END AS label,
                    ROUND(SUM(live_balance), 2) AS balance
                FROM register_balances
                WHERE NOT is_closed AND live_balance > 0
                GROUP BY 1
                ORDER BY balance DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),
        'active_registers', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'label', owner_name,
                'register_type', CASE WHEN register_type = 'admin' THEN 'Caisse Admin' ELSE 'Caisse Livreur' END,
                'opening_balance', opening_balance,
                'balance', live_balance
            ) ORDER BY live_balance DESC)
            FROM register_balances
            WHERE NOT is_closed
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_liquidity(date, date, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_liquidity(date, date, text, uuid) TO authenticated;

-- =====================================================================
-- 6. DEBTS ANALYTICS (Backwards-Anchored to profiles.total_debt + Interval)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_analytics_debts(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_id uuid DEFAULT NULL::uuid,
    p_target_supplier_id uuid DEFAULT NULL::uuid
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
BEGIN
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH live_totals AS (
        SELECT
            COALESCE((SELECT ROUND(SUM(GREATEST(total_debt, 0)), 2)
                      FROM public.profiles
                      WHERE role = 'customer' AND (p_target_client_id IS NULL OR id = p_target_client_id)), 0) AS cust_total,
            COALESCE((SELECT COUNT(*)
                      FROM public.profiles
                      WHERE role = 'customer' AND total_debt > 0 AND (p_target_client_id IS NULL OR id = p_target_client_id)), 0) AS cust_count,
            COALESCE((SELECT ROUND(SUM(GREATEST(total_debt, 0)), 2)
                      FROM public.profiles
                      WHERE role = 'supplier' AND (p_target_supplier_id IS NULL OR id = p_target_supplier_id)), 0) AS supp_total,
            COALESCE((SELECT COUNT(*)
                      FROM public.profiles
                      WHERE role = 'supplier' AND total_debt > 0 AND (p_target_supplier_id IS NULL OR id = p_target_supplier_id)), 0) AS supp_count
    ),
    cust_daily AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(
                CASE
                    WHEN t.category = 'sale' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                    WHEN t.category = 'sale_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                    WHEN t.category = 'customer_payment' THEN -t.total_amount
                    ELSE 0
                END
            ) AS daily_val
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('sale', 'sale_return', 'customer_payment')
          AND (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
        GROUP BY 1
    ),
    supp_daily AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(
                CASE
                    WHEN t.category = 'purchase' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                    WHEN t.category = 'purchase_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                    WHEN t.category = 'supplier_payment' THEN -t.total_amount
                    ELSE 0
                END
            ) AS daily_val
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('purchase', 'purchase_return', 'supplier_payment')
          AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
        GROUP BY 1
    ),
    buckets AS (
        SELECT
            gs::DATE AS bucket_date,
            ((gs::DATE + v_step) - INTERVAL '1 day')::DATE AS bucket_close_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    )
    SELECT jsonb_build_object(
        'summary', (
            SELECT jsonb_build_object(
                'customer_debts_total', cust_total,
                'customer_count_in_debt', cust_count,
                'supplier_debts_total', supp_total,
                'supplier_count_in_debt', supp_count
            )
            FROM live_totals
        ),
        'customer_line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', b.bucket_date,
                'debt_value', ROUND(GREATEST(0, (SELECT cust_total FROM live_totals) - COALESCE((
                    SELECT SUM(c.daily_val) FROM cust_daily c WHERE c.d_date > b.bucket_close_date
                ), 0)), 2)
            ) ORDER BY b.bucket_date ASC)
            FROM buckets b
        ), '[]'::jsonb),
        'customer_donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_value', debt_value))
            FROM (
                SELECT
                    TRIM(COALESCE(NULLIF(name, ''), 'Client Inconnu')) AS label,
                    ROUND(total_debt, 2) AS debt_value
                FROM public.profiles
                WHERE role = 'customer'
                  AND total_debt > 0
                  AND (p_target_client_id IS NULL OR id = p_target_client_id)
                ORDER BY debt_value DESC LIMIT 15
            ) donut1
        ), '[]'::jsonb),
        'supplier_line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'date', b.bucket_date,
                'debt_value', ROUND(GREATEST(0, (SELECT supp_total FROM live_totals) - COALESCE((
                    SELECT SUM(s.daily_val) FROM supp_daily s WHERE s.d_date > b.bucket_close_date
                ), 0)), 2)
            ) ORDER BY b.bucket_date ASC)
            FROM buckets b
        ), '[]'::jsonb),
        'supplier_donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_value', debt_value))
            FROM (
                SELECT
                    TRIM(COALESCE(NULLIF(name, ''), 'Fournisseur Inconnu')) AS label,
                    ROUND(total_debt, 2) AS debt_value
                FROM public.profiles
                WHERE role = 'supplier'
                  AND total_debt > 0
                  AND (p_target_supplier_id IS NULL OR id = p_target_supplier_id)
                ORDER BY debt_value DESC LIMIT 15
            ) donut2
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_debts(date, date, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_debts(date, date, text, uuid, uuid) TO authenticated;
