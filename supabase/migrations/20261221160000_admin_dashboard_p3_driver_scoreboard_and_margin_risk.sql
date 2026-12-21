-- Admin Dashboard Phase 3:
-- 1. Add date-scoped get_driver_performance_summary(p_start_date, p_end_date) RPC
-- 2. Extend get_dashboard_analytics(...) with period collections series (`collections`),
--    margin-risk SKUs (`margin_risk_products`), and `dead_stock_90d_count` (dropping unused BestDays scans)

CREATE OR REPLACE FUNCTION public.get_driver_performance_summary(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS TABLE(
    driver_id uuid,
    driver_name text,
    ca_net numeric,
    encaissements numeric,
    collection_rate_pct numeric,
    returns_rate_pct numeric,
    invoices_count integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_local_today DATE := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_start_d DATE;
    v_end_d DATE;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    PERFORM public._require_admin_caller();

    v_start_d := COALESCE(p_start_date, date_trunc('month', v_local_today)::DATE);
    v_end_d := COALESCE(p_end_date, v_local_today);
    IF v_end_d < v_start_d THEN v_end_d := v_start_d; END IF;

    v_utc_start := v_start_d::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (v_end_d + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    RETURN QUERY
    WITH active_drivers AS (
        SELECT
            p.id,
            COALESCE(NULLIF(TRIM(p.name), ''), p.email, 'Livreur') AS d_name
        FROM public.profiles p
        WHERE p.role = 'driver'
          AND COALESCE(p.is_active, true) = true
    ),
    tx_agg AS (
        SELECT
            COALESCE(t.driver_id, t.created_by) AS owner_id,
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) ELSE 0 END), 0), 2) AS gross_sales,
            ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(t.total_amount, 0) ELSE 0 END), 0), 2) AS returns_amt,
            ROUND(COALESCE(SUM(
                CASE
                    WHEN t.category = 'sale' THEN COALESCE(t.amount_paid, 0)
                    WHEN t.category = 'sale_return' THEN -COALESCE(t.amount_paid, 0)
                    WHEN t.category = 'customer_payment' THEN COALESCE(t.total_amount, 0)
                    ELSE 0
                END
            ), 0), 2) AS col_amt,
            COUNT(*) FILTER (WHERE t.category = 'sale')::INT AS inv_cnt
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('sale', 'sale_return', 'customer_payment')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
        GROUP BY 1
    ),
    computed AS (
        SELECT
            d.id,
            d.d_name,
            COALESCE(ta.gross_sales, 0.00) AS g_sales,
            COALESCE(ta.returns_amt, 0.00) AS r_amt,
            ROUND(COALESCE(ta.gross_sales, 0.00) - COALESCE(ta.returns_amt, 0.00), 2) AS c_net,
            COALESCE(ta.col_amt, 0.00) AS e_amt,
            COALESCE(ta.inv_cnt, 0) AS i_cnt
        FROM active_drivers d
        LEFT JOIN tx_agg ta ON ta.owner_id = d.id
    )
    SELECT
        c.id AS driver_id,
        c.d_name AS driver_name,
        c.c_net AS ca_net,
        c.e_amt AS encaissements,
        CASE WHEN c.c_net > 0 THEN ROUND((c.e_amt / c.c_net) * 100.0, 1) ELSE 0.0 END AS collection_rate_pct,
        CASE WHEN c.g_sales > 0 THEN ROUND((c.r_amt / c.g_sales) * 100.0, 1) ELSE 0.0 END AS returns_rate_pct,
        c.i_cnt AS invoices_count
    FROM computed c
    ORDER BY c.c_net DESC, c.e_amt DESC, c.d_name ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_driver_performance_summary(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_driver_performance_summary(date, date) TO authenticated, service_role;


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
        ), '[]'::jsonb)
    ) INTO v_sales;

    RETURN v_sales;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
