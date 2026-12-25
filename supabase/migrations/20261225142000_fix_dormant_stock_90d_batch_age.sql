-- Fix false-positive Dormants (> 90j) classification in both:
--   1. public.get_dashboard_analytics(...)
--   2. public.get_products_workspace(...)
-- A product is flagged dormant (> 90j) ONLY when BOTH conditions hold:
--   (a) It has at least one active FIFO batch (remaining_quantity > 0) with batch_timestamp <= NOW() - 90 days
--   (b) It has no active (non-cancelled) sales in the last 90 days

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
      AND EXISTS (
          SELECT 1
          FROM public.inventory_batches ib
          WHERE ib.product_id = p.id
            AND ib.remaining_quantity > 0
            AND ib.batch_timestamp <= (CURRENT_TIMESTAMP - INTERVAL '90 days')
      )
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


CREATE OR REPLACE FUNCTION public.get_products_workspace(
    p_status text DEFAULT 'Produits actifs'::text,
    p_category_id integer DEFAULT NULL::integer,
    p_brand text DEFAULT 'Tous'::text,
    p_stock_filter text DEFAULT 'Tous'::text,
    p_search text DEFAULT NULL::text,
    p_search_column text DEFAULT 'Tous'::text,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_status TEXT;
    v_brand TEXT;
    v_stock_filter TEXT;
    v_search TEXT;
    v_search_col TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_filtered_fifo_value NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_categories JSONB := '[]'::jsonb;
    v_brands JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_can_view_buying := v_is_admin OR public._driver_has_permission('products.view_buying_price');
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Produits actifs');
    IF NOT v_is_admin THEN
        v_status := 'Produits actifs';
    END IF;

    v_brand := COALESCE(NULLIF(BTRIM(COALESCE(p_brand, '')), ''), 'Tous');
    v_stock_filter := COALESCE(NULLIF(BTRIM(COALESCE(p_stock_filter, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_search_col := COALESCE(NULLIF(BTRIM(COALESCE(p_search_column, '')), ''), 'Tous');
    IF NOT v_can_view_buying AND v_search_col = 'Prix d''achat' THEN
        v_search_col := 'Tous';
    END IF;

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH batch_agg AS (
        SELECT
            ib.product_id,
            ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
            ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
        FROM public.inventory_batches ib
        WHERE v_is_admin
        GROUP BY ib.product_id
    ),
    tx_ref_agg AS (
        SELECT
            ti.product_id,
            COUNT(*) AS tx_items_count
        FROM public.transaction_items ti
        WHERE v_is_admin AND ti.product_id IS NOT NULL
        GROUP BY ti.product_id
    ),
    enriched AS (
        SELECT
            p.id,
            p.name,
            p.pieces_per_carton,
            p.price_per_unit,
            p.price_per_carton,
            p.category_id,
            p.image_url,
            p.reference,
            p.brand,
            p.barcode,
            p.created_at,
            CASE WHEN v_can_view_buying THEN p.buying_price ELSE NULL::numeric END AS buying_price,
            COALESCE(p.stock_actuel, 0) AS stock_actuel,
            p.updated_at,
            COALESCE(p.stock_minimum, 10) AS stock_minimum,
            COALESCE(p.is_active, true) AS is_active,
            COALESCE(c.name, '-') AS category_name,
            CASE WHEN v_is_admin THEN COALESCE(ba.fifo_qty, 0) ELSE 0 END AS fifo_qty,
            CASE WHEN v_is_admin THEN COALESCE(ba.fifo_value, 0) ELSE 0 END AS fifo_value,
            CASE
                WHEN NOT v_is_admin THEN 0
                WHEN COALESCE(ba.fifo_qty, 0) > 0 THEN ROUND(ba.fifo_value / ba.fifo_qty, 2)
                ELSE ROUND(COALESCE(p.buying_price, 0), 2)
            END AS fifo_avg_cost,
            CASE WHEN v_is_admin THEN COALESCE(tr.tx_items_count, 0) ELSE 0 END AS tx_items_count,
            (
                COALESCE(p.stock_actuel, 0) > 0
                AND EXISTS (
                    SELECT 1
                    FROM public.inventory_batches ib2
                    WHERE ib2.product_id = p.id
                      AND ib2.remaining_quantity > 0
                      AND ib2.batch_timestamp <= (CURRENT_TIMESTAMP - INTERVAL '90 days')
                )
                AND NOT EXISTS (
                    SELECT 1
                    FROM public.transaction_items ti
                    JOIN public.transactions tx ON tx.id = ti.transaction_id
                    WHERE ti.product_id = p.id
                      AND tx.category = 'sale'
                      AND COALESCE(tx.is_cancelled, false) = false
                      AND tx.created_at >= (CURRENT_TIMESTAMP - INTERVAL '90 days')
                )
            ) AS is_dormant_90d
        FROM public.products p
        LEFT JOIN public.categories c ON p.category_id = c.id
        LEFT JOIN batch_agg ba ON ba.product_id = p.id
        LEFT JOIN tx_ref_agg tr ON tr.product_id = p.id
    ),
    filtered AS (
        SELECT *
        FROM enriched e
        WHERE (
            v_status = 'Tous les produits'
            OR (v_status = 'Produits inactifs' AND NOT e.is_active)
            OR (v_status = 'Produits actifs' AND e.is_active)
        )
        AND (p_category_id IS NULL OR e.category_id = p_category_id)
        AND (
            v_brand = 'Tous'
            OR (v_brand = 'Sans marque' AND NULLIF(BTRIM(COALESCE(e.brand, '')), '') IS NULL)
            OR LOWER(COALESCE(e.brand, '')) = LOWER(v_brand)
        )
        AND (
            v_stock_filter = 'Tous'
            OR (v_stock_filter = 'En stock (> 0)' AND e.stock_actuel > 0)
            OR (v_stock_filter = 'En stock (normal > min)' AND e.stock_actuel > e.stock_minimum)
            OR (v_stock_filter IN ('Stock faible (<= min)', 'Stock faible (< 10)') AND e.stock_actuel > 0 AND e.stock_actuel <= e.stock_minimum)
            OR (v_stock_filter IN ('Ruptures & Négatifs (<= 0)', 'Rupture de stock (0)') AND e.stock_actuel <= 0)
            OR (v_stock_filter = 'Déficits FIFO (< 0)' AND e.stock_actuel < 0)
            OR (v_stock_filter = 'Dormants (> 90j)' AND e.is_dormant_90d)
        )
        AND (
            v_search IS NULL
            OR (v_search_col = 'Nom du produit' AND COALESCE(e.name, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Catégorie' AND COALESCE(e.category_name, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Référence' AND COALESCE(e.reference, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Code-barres' AND COALESCE(e.barcode, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Marque' AND COALESCE(e.brand, '') ILIKE '%' || v_search || '%')
            OR (v_can_view_buying AND v_search_col = 'Prix d''achat' AND COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Tous' AND (
                COALESCE(e.name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.category_name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.reference, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.barcode, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.brand, '') ILIKE '%' || v_search || '%'
                OR (v_can_view_buying AND COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%')
            ))
        )
    ),
    paged AS (
        SELECT *
        FROM filtered
        ORDER BY LOWER(COALESCE(name, '')) ASC, created_at ASC, id ASC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_products', COUNT(*),
                'active_count', COUNT(*) FILTER (WHERE is_active),
                'inactive_count', COUNT(*) FILTER (WHERE NOT is_active),
                'in_stock_count', COUNT(*) FILTER (WHERE is_active AND stock_actuel > 0),
                'normal_stock_count', COUNT(*) FILTER (WHERE is_active AND stock_actuel > stock_minimum),
                'low_stock_count', COUNT(*) FILTER (WHERE is_active AND stock_actuel > 0 AND stock_actuel <= stock_minimum),
                'out_or_negative_count', COUNT(*) FILTER (WHERE is_active AND stock_actuel <= 0),
                'negative_stock_count', COUNT(*) FILTER (WHERE is_active AND stock_actuel < 0),
                'dormant_90d_count', COUNT(*) FILTER (WHERE is_active AND is_dormant_90d),
                'fifo_stock_value', CASE WHEN v_is_admin THEN ROUND(COALESCE(SUM(fifo_value), 0), 2) ELSE 0 END,
                'total_units_in_stock', COALESCE(SUM(GREATEST(stock_actuel, 0)) FILTER (WHERE is_active), 0)
            )
            FROM enriched
        ),
        (SELECT COUNT(*) FROM filtered),
        (SELECT CASE WHEN v_is_admin THEN ROUND(COALESCE(SUM(fifo_value), 0), 2) ELSE 0 END FROM filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'name', p.name,
                    'pieces_per_carton', p.pieces_per_carton,
                    'price_per_unit', p.price_per_unit,
                    'price_per_carton', p.price_per_carton,
                    'category_id', p.category_id,
                    'image_url', p.image_url,
                    'reference', p.reference,
                    'brand', p.brand,
                    'barcode', p.barcode,
                    'created_at', p.created_at,
                    'buying_price', p.buying_price,
                    'stock_actuel', p.stock_actuel,
                    'updated_at', p.updated_at,
                    'stock_minimum', p.stock_minimum,
                    'is_active', p.is_active,
                    'category_name', p.category_name,
                    'fifo_qty', p.fifo_qty,
                    'fifo_value', p.fifo_value,
                    'fifo_avg_cost', p.fifo_avg_cost,
                    'tx_items_count', p.tx_items_count
                )
                ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC, p.id ASC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_filtered_fifo_value, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', c.id, 'name', c.name, 'slug', c.slug, 'image_url', c.image_url)
        ORDER BY LOWER(c.name) ASC
    ), '[]'::jsonb)
    INTO v_categories
    FROM public.categories c;

    SELECT COALESCE(jsonb_agg(b_name ORDER BY LOWER(b_name) ASC), '[]'::jsonb)
    INTO v_brands
    FROM (
        SELECT DISTINCT BTRIM(brand) AS b_name
        FROM public.products
        WHERE NULLIF(BTRIM(COALESCE(brand, '')), '') IS NOT NULL
    ) br;

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'filtered_fifo_value', v_filtered_fifo_value,
        'items', v_items,
        'categories', v_categories,
        'brands', v_brands
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_products_workspace(text, integer, text, text, text, text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_products_workspace(text, integer, text, text, text, text, integer, integer) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
