-- Isolate Top 5 Clients filters (p_target_wilayas, p_target_communes) and
-- Top 5 Produits filter (p_target_categories) so changing a card filter only
-- scopes its own chart instead of wiping out Line/Donut/BestDays charts.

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
    v_sales JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('hour', 'day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;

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
GRANT EXECUTE ON FUNCTION public.get_dashboard_analytics(date, date, text, uuid[], uuid[], text[], text, integer[], integer[], text[]) TO authenticated;
