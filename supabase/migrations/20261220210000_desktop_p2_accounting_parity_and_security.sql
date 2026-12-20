-- Phase 3 (P2 - Accounting Parity, Active Drivers & Stock Safety)
-- 1. Enforce _require_admin_caller() in get_admin_excel_backup_snapshot() and REVOKE anon/PUBLIC
-- 2. Filter COALESCE(p.is_active, true) = true in get_driver_revenue_shares()
-- 3. Add in_stock_count / normal_stock_count summary & normal/deficit filters to get_products_workspace()
-- 4. Add Admin-only get_product_positive_fifo_qty(uuid) for positive FIFO deduction validation

-- =====================================================================
-- 1. HARDEN get_admin_excel_backup_snapshot()
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_admin_excel_backup_snapshot()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    PERFORM public._require_admin_caller();

    RETURN jsonb_build_object(
        'exported_at_utc', NOW(),
        'exported_at_algiers', TO_CHAR(NOW() AT TIME ZONE 'Africa/Algiers', 'YYYY-MM-DD HH24:MI:SS'),
        'tables', jsonb_build_object(
            'company_settings', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.company_settings) t), '[]'::jsonb),
            'profiles', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.profiles ORDER BY role, name) t), '[]'::jsonb),
            'categories', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.categories ORDER BY name) t), '[]'::jsonb),
            'products', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.products ORDER BY name) t), '[]'::jsonb),
            'inventory_batches', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.inventory_batches ORDER BY created_at DESC) t), '[]'::jsonb),
            'inventory_consumptions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.inventory_consumptions ORDER BY consumed_at DESC) t), '[]'::jsonb),
            'transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_items ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_order_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_order_items ORDER BY id) t), '[]'::jsonb),
            'cash_registers', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_registers ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_register_audit_log', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_register_audit_log ORDER BY performed_at DESC) t), '[]'::jsonb),
            'expense_categories', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.expense_categories ORDER BY name) t), '[]'::jsonb),
            'kpi_targets', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.kpi_targets ORDER BY start_date DESC) t), '[]'::jsonb),
            'collection_reminders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.collection_reminders ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_logs', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_logs ORDER BY created_at DESC) t), '[]'::jsonb),
            'orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'wilayas', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.wilayas ORDER BY wilaya_id) t), '[]'::jsonb),
            'communes', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.communes ORDER BY commune_id) t), '[]'::jsonb)
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_admin_excel_backup_snapshot() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_excel_backup_snapshot() TO authenticated, service_role;

-- =====================================================================
-- 2. EXCLUDE DEACTIVATED DRIVERS IN get_driver_revenue_shares()
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_driver_revenue_shares(
    p_year integer
)
RETURNS TABLE(
    driver_id uuid,
    driver_name text,
    driver_email text,
    revenue numeric,
    collections numeric,
    prev_revenue numeric,
    prev_collections numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        PERFORM public._require_admin_caller();
    END IF;

    v_utc_start := make_date(p_year - 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := make_date(p_year + 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    RETURN QUERY
    WITH drivers AS (
        SELECT
            p.id,
            COALESCE(NULLIF(TRIM(p.name), ''), p.email, 'Livreur') AS d_name,
            COALESCE(p.email, '') AS d_email
        FROM public.profiles p
        WHERE p.role = 'driver'
          AND COALESCE(p.is_active, true) = true
    ),
    tx_agg AS (
        SELECT
            COALESCE(t.driver_id, t.created_by) AS owner_id,
            EXTRACT(YEAR FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            ROUND(COALESCE(SUM(
                CASE
                    WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0)
                    WHEN t.category = 'sale_return' THEN -COALESCE(t.total_amount, 0)
                    ELSE 0
                END
            ), 0), 2) AS net_rev,
            ROUND(COALESCE(SUM(
                CASE
                    WHEN t.category = 'sale' THEN COALESCE(t.amount_paid, 0)
                    WHEN t.category = 'sale_return' THEN -COALESCE(t.amount_paid, 0)
                    WHEN t.category = 'customer_payment' THEN COALESCE(t.total_amount, 0)
                    ELSE 0
                END
            ), 0), 2) AS net_col
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('sale', 'sale_return', 'customer_payment')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
        GROUP BY 1, 2
    )
    SELECT
        d.id AS driver_id,
        d.d_name AS driver_name,
        d.d_email AS driver_email,
        COALESCE(cur.net_rev, 0.00) AS revenue,
        COALESCE(cur.net_col, 0.00) AS collections,
        COALESCE(prv.net_rev, 0.00) AS prev_revenue,
        COALESCE(prv.net_col, 0.00) AS prev_collections
    FROM drivers d
    LEFT JOIN tx_agg cur ON cur.owner_id = d.id AND cur.yr = p_year
    LEFT JOIN tx_agg prv ON prv.owner_id = d.id AND prv.yr = (p_year - 1)
    ORDER BY d.d_name ASC, d.id ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_driver_revenue_shares(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_driver_revenue_shares(integer) TO authenticated, service_role;

-- =====================================================================
-- 3. COMPLETE get_products_workspace() FILTERS & KPI SUMMARY FOR PAGING
-- =====================================================================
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
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Produits actifs');
    IF NOT v_is_admin THEN
        v_status := 'Produits actifs';
    END IF;

    v_brand := COALESCE(NULLIF(BTRIM(COALESCE(p_brand, '')), ''), 'Tous');
    v_stock_filter := COALESCE(NULLIF(BTRIM(COALESCE(p_stock_filter, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_search_col := COALESCE(NULLIF(BTRIM(COALESCE(p_search_column, '')), ''), 'Tous');
    IF NOT v_is_admin AND v_search_col = 'Prix d''achat' THEN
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
            CASE WHEN v_is_admin THEN p.buying_price ELSE 0 END AS buying_price,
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
            CASE WHEN v_is_admin THEN COALESCE(tr.tx_items_count, 0) ELSE 0 END AS tx_items_count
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
        )
        AND (
            v_search IS NULL
            OR (v_search_col = 'Nom du produit' AND COALESCE(e.name, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Catégorie' AND COALESCE(e.category_name, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Référence' AND COALESCE(e.reference, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Code-barres' AND COALESCE(e.barcode, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Marque' AND COALESCE(e.brand, '') ILIKE '%' || v_search || '%')
            OR (v_is_admin AND v_search_col = 'Prix d''achat' AND COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Tous' AND (
                COALESCE(e.name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.category_name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.reference, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.barcode, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.brand, '') ILIKE '%' || v_search || '%'
                OR (v_is_admin AND COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%')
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

-- =====================================================================
-- 4. ADMIN-ONLY POSITIVE FIFO STOCK HELPER FOR ADJUSTMENT DIALOG
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_product_positive_fifo_qty(p_product_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_positive_qty NUMERIC(15,2) := 0;
BEGIN
    PERFORM public._require_admin_caller();

    SELECT ROUND(COALESCE(SUM(b.remaining_quantity) FILTER (WHERE b.remaining_quantity > 0), 0), 2)
    INTO v_positive_qty
    FROM public.inventory_batches b
    WHERE b.product_id = p_product_id;

    RETURN COALESCE(v_positive_qty, 0);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_product_positive_fifo_qty(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_product_positive_fifo_qty(uuid) TO authenticated, service_role;
