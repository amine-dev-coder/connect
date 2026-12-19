-- ============================================================================
-- Migration: Desktop Driver / Seller Mode Security & Role-Scoped Workspaces
-- 1. Add _require_admin_caller() helper and inject it into all 26 Admin-only
--    BI / P&L / Inventory Valuation RPCs plus all 6 Transaction Cancel RPCs.
-- 2. Open Desktop workspace RPCs safely to role IN ('admin', 'driver') while
--    scoping rows to auth.uid(), masking FIFO COGS / buying_price / margins
--    where restricted, and filtering open_registers to the caller's register:
--      - get_pos_bootstrap()
--      - get_purchase_bootstrap()
--      - get_products_workspace(...)
--      - get_sales_history_workspace(...)
--      - get_purchase_history_workspace(...)
--      - get_debts_workspace(...)
--      - get_avoirs_workspace(...)
-- 3. Enforce strict driver cash-register ownership in process_sale_transaction
--    & process_purchase_transaction (drivers can never fall back to Admin cashbox).
-- 4. Add single-round-trip get_driver_dashboard_workspace(...) for Desktop Driver Home.
-- ============================================================================

-- 1. Caller Guard Helpers
CREATE OR REPLACE FUNCTION public._require_admin_caller()
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        -- Allows privileged migrations / SQL editor / service_role execution
        RETURN NULL;
    END IF;

    SELECT role INTO v_role
    FROM public.profiles
    WHERE id = v_uid;

    IF COALESCE(v_role, '') != 'admin' THEN
        RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
    END IF;

    RETURN v_uid;
END;
$function$;

-- 2. Lock down Admin-only BI, P&L, Inventory Valuation & Cancel RPCs
DO $$
DECLARE
    v_fn RECORD;
    v_def TEXT;
    v_patched TEXT;
    v_target_names TEXT[] := ARRAY[
        'get_360_bi_analytics',
        'get_analytics_debts',
        'get_analytics_expenses',
        'get_analytics_inventory',
        'get_analytics_liquidity',
        'get_analytics_purchases',
        'get_analytics_sales',
        'get_analytics_sales_donut',
        'get_comprehensive_financial_report',
        'get_current_inventory_value',
        'get_dashboard_analytics',
        'get_dashboard_master_kpi',
        'get_fifo_profit',
        'get_inventory_30_day_trend',
        'get_inventory_value_at_date',
        'get_inventory_value_breakdown',
        'get_monthly_kpi_history',
        'get_profit_and_loss',
        'get_purchases_analytics',
        'get_sales_analytics',
        'get_split_bi_analytics',
        'get_total_customer_debts',
        'get_total_expenses',
        'get_total_liquidity',
        'get_total_purchases',
        'get_total_supplier_debts',
        'cancel_sale_transaction',
        'cancel_purchase_transaction',
        'cancel_payment_atomic',
        'cancel_payment_by_transaction_atomic',
        'cancel_return_transaction',
        'execute_retour_en_brouillon'
    ];
BEGIN
    FOR v_fn IN
        SELECT p.oid, p.proname
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prokind = 'f'
          AND p.proname = ANY(v_target_names)
    LOOP
        v_def := pg_get_functiondef(v_fn.oid);
        IF v_def NOT LIKE '%_require_admin_caller%' THEN
            v_patched := regexp_replace(
                v_def,
                E'\\nBEGIN\\n',
                E'\nBEGIN\n    PERFORM public._require_admin_caller();\n'
            );
            IF v_patched = v_def THEN
                RAISE EXCEPTION 'Impossible d''injecter _require_admin_caller dans %', v_fn.proname;
            END IF;
            EXECUTE v_patched;
        END IF;
    END LOOP;
END $$;

-- 3. Driver-safe POS Bootstrap (Masks cost/margin for drivers & restricts register list)
CREATE OR REPLACE FUNCTION public.get_pos_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_customers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', p.name,
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'commune_id', p.commune_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'contact_name', p.contact_name,
            'rc', p.rc,
            'nif', p.nif
        )
        ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
    ), '[]'::jsonb)
    INTO v_customers
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    WHERE p.role = 'customer';

    WITH batch_agg AS (
        SELECT
            ib.product_id,
            ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
            ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
        FROM public.inventory_batches ib
        GROUP BY ib.product_id
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', pr.id,
            'name', pr.name,
            'reference', pr.reference,
            'barcode', pr.barcode,
            'brand', pr.brand,
            'category_id', pr.category_id,
            'category_name', COALESCE(c.name, '-'),
            'pieces_per_carton', COALESCE(pr.pieces_per_carton, 1),
            'buying_price', CASE WHEN v_is_admin THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE 0 END,
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true),
            'fifo_avg_cost', CASE
                WHEN NOT v_is_admin THEN 0
                WHEN COALESCE(ba.fifo_qty, 0) > 0 THEN ROUND(ba.fifo_value / ba.fifo_qty, 2)
                ELSE ROUND(COALESCE(pr.buying_price, 0), 2)
            END
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
    ), '[]'::jsonb)
    INTO v_products
    FROM public.products pr
    LEFT JOIN public.categories c ON c.id = pr.category_id
    LEFT JOIN batch_agg ba ON ba.product_id = pr.id
    WHERE COALESCE(pr.is_active, true) = true;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
      AND (v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'customers', v_customers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_pos_bootstrap() TO authenticated;

-- 4. Driver-safe Purchase Bootstrap
CREATE OR REPLACE FUNCTION public.get_purchase_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_suppliers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', p.name,
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'commune_id', p.commune_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'contact_name', p.contact_name,
            'rc', p.rc,
            'nif', p.nif
        )
        ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
    ), '[]'::jsonb)
    INTO v_suppliers
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    WHERE p.role = 'supplier';

    WITH batch_agg AS (
        SELECT
            ib.product_id,
            ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
            ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
        FROM public.inventory_batches ib
        GROUP BY ib.product_id
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', pr.id,
            'name', pr.name,
            'reference', pr.reference,
            'barcode', pr.barcode,
            'brand', pr.brand,
            'category_id', pr.category_id,
            'category_name', COALESCE(c.name, '-'),
            'pieces_per_carton', COALESCE(pr.pieces_per_carton, 1),
            'buying_price', ROUND(COALESCE(pr.buying_price, 0), 2),
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true),
            'fifo_avg_cost', CASE
                WHEN NOT v_is_admin THEN ROUND(COALESCE(pr.buying_price, 0), 2)
                WHEN COALESCE(ba.fifo_qty, 0) > 0 THEN ROUND(ba.fifo_value / ba.fifo_qty, 2)
                ELSE ROUND(COALESCE(pr.buying_price, 0), 2)
            END
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
    ), '[]'::jsonb)
    INTO v_products
    FROM public.products pr
    LEFT JOIN public.categories c ON c.id = pr.category_id
    LEFT JOIN batch_agg ba ON ba.product_id = pr.id
    WHERE COALESCE(pr.is_active, true) = true;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
      AND (v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'suppliers', v_suppliers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap() TO authenticated;

-- 5. Driver-safe Products Workspace (Read-only catalog; masks buying price & FIFO valuation for drivers)
CREATE OR REPLACE FUNCTION public.get_products_workspace(
    p_status text DEFAULT 'Produits actifs'::text,
    p_category_id integer DEFAULT NULL::integer,
    p_brand text DEFAULT 'Tous'::text,
    p_stock_filter text DEFAULT 'Tous'::text,
    p_search text DEFAULT NULL::text,
    p_search_column text DEFAULT 'Tous'::text,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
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
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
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
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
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
            OR (v_stock_filter IN ('Stock faible (<= min)', 'Stock faible (< 10)') AND e.stock_actuel > 0 AND e.stock_actuel <= e.stock_minimum)
            OR (v_stock_filter IN ('Ruptures & Négatifs (<= 0)', 'Rupture de stock (0)') AND e.stock_actuel <= 0)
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

GRANT EXECUTE ON FUNCTION public.get_products_workspace(text, integer, text, text, text, text, integer, integer) TO authenticated;

-- 6. Driver-scoped Sales History Workspace (Own rows only; masks fifo_actual_cogs for drivers)
CREATE OR REPLACE FUNCTION public.get_sales_history_workspace(
    p_category text DEFAULT 'sale'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_driver_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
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
    v_effective_driver_id UUID;
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_drivers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    v_effective_driver_id := CASE WHEN v_is_admin THEN p_driver_id ELSE v_caller END;

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'sale')) IN ('sale', 'sale_return', 'customer_payment')
            THEN LOWER(p_category)
        ELSE 'sale'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            t.source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'sale_return' THEN 'Validé'
                WHEN t.category = 'customer_payment' THEN 'Encaissé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (
              (v_is_admin AND (v_effective_driver_id IS NULL OR t.driver_id = v_effective_driver_id))
              OR (NOT v_is_admin AND (t.driver_id = v_caller OR t.created_by = v_caller))
          )
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Vente Bureau (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_sale')
              OR (v_source = 'Vente Directe Mobile' AND LOWER(COALESCE(t.source, '')) = 'direct_sale')
              OR (v_source = 'Facture Proforma' AND LOWER(COALESCE(t.source, '')) IN ('devis', 'proforma'))
              OR (v_source = 'Commande Mobile' AND LOWER(COALESCE(t.source, '')) IN ('order', 'mobile_order'))
              OR (v_source = 'Encaissement Manuel' AND LOWER(COALESCE(t.source, '')) IN ('manual_payment', 'exclusive_payment'))
              OR (v_source = 'Avoir / Retour' AND (LOWER(COALESCE(t.source, '')) LIKE '%avoir%' OR LOWER(COALESCE(t.source, '')) LIKE '%return%'))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#FAC-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AV-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AVR-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAI-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'net_ca', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0)
                          - COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'sales_collected_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'sales_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND NOT is_cancelled),
                'cancelled_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND is_cancelled),
                'cancelled_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'fifo_actual_cogs', CASE WHEN v_is_admin THEN ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2) ELSE 0 END,
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', dr.id, 'name', COALESCE(dr.name, dr.email, 'Livreur'))
        ORDER BY COALESCE(dr.name, dr.email)
    ), '[]'::jsonb)
    INTO v_drivers
    FROM public.profiles dr
    WHERE (
        v_is_admin
        AND dr.role IN ('driver', 'admin')
        AND (
            dr.role = 'driver'
            OR EXISTS (
                SELECT 1 FROM public.transactions t_d
                WHERE t_d.driver_id = dr.id
                  AND t_d.category IN ('sale', 'sale_return', 'customer_payment')
            )
        )
    )
    OR (NOT v_is_admin AND dr.id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'drivers', v_drivers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated;

-- 7. Driver-scoped Purchase History Workspace (Own rows only)
CREATE OR REPLACE FUNCTION public.get_purchase_history_workspace(
    p_category text DEFAULT 'purchase'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_supplier_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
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
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_suppliers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'purchase')) IN ('purchase', 'purchase_return', 'supplier_payment')
            THEN LOWER(p_category)
        ELSE 'purchase'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            CASE
                WHEN NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL AND po.id IS NOT NULL THEN 'bon_de_commande'
                ELSE t.source
            END AS source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'purchase_return' THEN 'Validé'
                WHEN t.category = 'supplier_payment' THEN 'Payé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (p_supplier_id IS NULL OR t.party_id = p_supplier_id)
          AND (v_is_admin OR t.driver_id = v_caller OR t.created_by = v_caller)
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Achat Direct (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_purchase')
              OR (v_source = 'Bon de Commande' AND (
                  LOWER(COALESCE(t.source, '')) IN ('bon_de_commande', 'purchase_order')
                  OR (NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL AND po.id IS NOT NULL)
              ))
              OR (v_source = 'Paiement Manuel' AND (
                  LOWER(COALESCE(t.source, '')) IN ('manual_payment', 'exclusive_payment')
                  OR (t.category = 'supplier_payment' AND NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL)
              ))
              OR (v_source = 'Avoir / Retour' AND (
                  LOWER(COALESCE(t.source, '')) LIKE '%avoir%'
                  OR LOWER(COALESCE(t.source, '')) LIKE '%return%'
                  OR (t.category = 'purchase_return' AND NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL)
              ))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#ACH-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AVF-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAF-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(cb.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_purchases_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled), 0),
                'net_purchases', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0)
                                 - COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled), 0),
                'purchases_paid_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'purchases_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'active_purchases_count', COUNT(*) FILTER (WHERE category = 'purchase' AND NOT is_cancelled),
                'cancelled_purchases_count', COUNT(*) FILTER (WHERE category = 'purchase' AND is_cancelled),
                'cancelled_purchases_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'supplier_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'supplier_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'fifo_actual_cogs', CASE WHEN v_is_admin THEN ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2) ELSE 0 END,
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', s.id, 'name', COALESCE(s.name, s.email, 'Fournisseur'))
        ORDER BY COALESCE(s.name, s.email)
    ), '[]'::jsonb)
    INTO v_suppliers
    FROM public.profiles s
    WHERE s.role = 'supplier';

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'suppliers', v_suppliers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_purchase_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated;

-- 8. Filter open_registers by caller role in get_debts_workspace & scope get_avoirs_workspace
CREATE OR REPLACE FUNCTION public.get_debts_workspace(
    p_party_type text DEFAULT 'customer'::text,
    p_filter_mode text DEFAULT 'debtors'::text,
    p_search text DEFAULT NULL::text,
    p_sort_by text DEFAULT 'debt_desc'::text,
    p_min_age_days integer DEFAULT 0,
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
    v_party_type TEXT;
    v_invoice_cat TEXT;
    v_payment_cat TEXT;
    v_tx_prefix TEXT;
    v_filter_mode TEXT;
    v_search TEXT;
    v_sort_by TEXT;
    v_min_age INT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_today_dz DATE;

    v_summary JSONB;
    v_total_count BIGINT := 0;
    v_filtered_debt_sum NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    v_party_type := LOWER(COALESCE(BTRIM(p_party_type), 'customer'));
    IF v_party_type NOT IN ('customer', 'supplier') THEN
        RAISE EXCEPTION 'Type de tiers invalide (%) : customer ou supplier requis.', v_party_type;
    END IF;

    v_invoice_cat := CASE WHEN v_party_type = 'customer' THEN 'sale' ELSE 'purchase' END;
    v_payment_cat := CASE WHEN v_party_type = 'customer' THEN 'customer_payment' ELSE 'supplier_payment' END;
    v_tx_prefix := CASE WHEN v_party_type = 'customer' THEN '#FAC-' ELSE '#ACH-' END;

    v_filter_mode := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_filter_mode, '')), ''), 'debtors'));
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_sort_by := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_sort_by, '')), ''), 'debt_desc'));
    v_min_age := GREATEST(COALESCE(p_min_age_days, 0), 0);
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;
    v_today_dz := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;

    WITH party_base AS (
        SELECT
            p.id,
            COALESCE(p.name, p.email, 'Tiers') AS name,
            p.phone,
            p.email,
            p.address,
            p.wilaya_id,
            COALESCE(w.wilaya_name_latin, '') AS wilaya_name,
            ROUND(COALESCE(p.total_debt, 0), 2) AS total_debt,
            p.rc,
            p.nif,
            p.contact_name,
            COALESCE(inv.open_count, 0)::INT AS open_invoices_count,
            ROUND(COALESCE(inv.open_remaining, 0), 2) AS reconciled_open_invoices_total,
            inv.oldest_unpaid_date,
            COALESCE(inv.max_age_days, 0)::INT AS max_age_days,
            ROUND(COALESCE(inv.overdue_30_amt, 0), 2) AS overdue_30_amount,
            ROUND(COALESCE(inv.overdue_60_amt, 0), 2) AS overdue_60_amount,
            pay.last_payment_date,
            ROUND(COALESCE(pay.last_payment_amount, 0), 2) AS last_payment_amount
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN LATERAL (
            SELECT
                COUNT(*) AS open_count,
                SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2)) AS open_remaining,
                MIN(t.created_at) AS oldest_unpaid_date,
                MAX(GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE))) AS max_age_days,
                SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                    FILTER (WHERE (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 30) AS overdue_30_amt,
                SUM(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                    FILTER (WHERE (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 60) AS overdue_60_amt
            FROM public.transactions t
            WHERE t.party_id = p.id
              AND t.category = v_invoice_cat
              AND COALESCE(t.is_cancelled, false) = false
              AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
        ) inv ON true
        LEFT JOIN LATERAL (
            SELECT t2.created_at AS last_payment_date,
                   t2.total_amount AS last_payment_amount
            FROM public.transactions t2
            WHERE t2.party_id = p.id
              AND t2.category = v_payment_cat
              AND COALESCE(t2.is_cancelled, false) = false
            ORDER BY t2.created_at DESC
            LIMIT 1
        ) pay ON true
        WHERE p.role = v_party_type
    ),
    filtered AS (
        SELECT *
        FROM party_base pb
        WHERE (
            v_filter_mode = 'all'
            OR (v_filter_mode = 'debtors' AND pb.total_debt > 0)
            OR (v_filter_mode = 'credits' AND pb.total_debt < 0)
            OR (v_filter_mode = 'settled' AND pb.total_debt = 0)
            OR (v_filter_mode = 'overdue_30' AND pb.total_debt > 0 AND pb.max_age_days >= 30)
            OR (v_filter_mode = 'overdue_60' AND pb.total_debt > 0 AND pb.max_age_days >= 60)
        )
        AND (v_min_age <= 0 OR pb.max_age_days >= v_min_age)
        AND (
            v_search IS NULL
            OR pb.name ILIKE '%' || v_search || '%'
            OR COALESCE(pb.phone, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.wilaya_name, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.rc, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.nif, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.contact_name, '') ILIKE '%' || v_search || '%'
        )
    ),
    paged AS (
        SELECT *
        FROM filtered
        ORDER BY
            CASE WHEN v_sort_by = 'debt_desc' THEN total_debt END DESC NULLS LAST,
            CASE WHEN v_sort_by = 'debt_asc' THEN total_debt END ASC NULLS LAST,
            CASE WHEN v_sort_by = 'age_desc' THEN max_age_days END DESC NULLS LAST,
            CASE WHEN v_sort_by = 'name_asc' THEN LOWER(name) END ASC NULLS LAST,
            total_debt DESC, LOWER(name) ASC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_debt', ROUND(COALESCE(SUM(total_debt) FILTER (WHERE total_debt > 0), 0), 2),
                'debtor_count', COUNT(*) FILTER (WHERE total_debt > 0),
                'overdue_30_total', ROUND(COALESCE(SUM(overdue_30_amount) FILTER (WHERE total_debt > 0), 0), 2),
                'overdue_30_count', COUNT(*) FILTER (WHERE total_debt > 0 AND max_age_days >= 30),
                'overdue_60_total', ROUND(COALESCE(SUM(overdue_60_amount) FILTER (WHERE total_debt > 0), 0), 2),
                'overdue_60_count', COUNT(*) FILTER (WHERE total_debt > 0 AND max_age_days >= 60),
                'advance_credit_total', ROUND(COALESCE(SUM(ABS(total_debt)) FILTER (WHERE total_debt < 0), 0), 2),
                'advance_credit_count', COUNT(*) FILTER (WHERE total_debt < 0),
                'open_invoices_count', COALESCE(SUM(open_invoices_count), 0),
                'reconciled_open_invoices_total', ROUND(COALESCE(SUM(reconciled_open_invoices_total), 0), 2)
            )
            FROM party_base
        ),
        (SELECT COUNT(*) FROM filtered),
        (SELECT ROUND(COALESCE(SUM(total_debt), 0), 2) FROM filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'name', p.name,
                    'phone', p.phone,
                    'email', p.email,
                    'address', p.address,
                    'wilaya_id', p.wilaya_id,
                    'wilaya_name', p.wilaya_name,
                    'total_debt', p.total_debt,
                    'rc', p.rc,
                    'nif', p.nif,
                    'contact_name', p.contact_name,
                    'open_invoices_count', p.open_invoices_count,
                    'reconciled_open_invoices_total', p.reconciled_open_invoices_total,
                    'oldest_unpaid_date', p.oldest_unpaid_date,
                    'max_age_days', p.max_age_days,
                    'last_payment_date', p.last_payment_date,
                    'last_payment_amount', p.last_payment_amount,
                    'open_invoices', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', t.id,
                                'doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
                                'created_at', t.created_at,
                                'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
                                'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
                                'remaining_amount', ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2),
                                'age_days', GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE)),
                                'driver_name', COALESCE(NULLIF(BTRIM(dr.name), ''), NULLIF(BTRIM(cb.name), ''), 'Bureau')
                            )
                            ORDER BY t.created_at ASC, t.id ASC
                        )
                        FROM public.transactions t
                        LEFT JOIN public.profiles dr ON dr.id = t.driver_id
                        LEFT JOIN public.profiles cb ON cb.id = t.created_by
                        WHERE t.party_id = p.id
                          AND t.category = v_invoice_cat
                          AND COALESCE(t.is_cancelled, false) = false
                          AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
                    ), '[]'::jsonb)
                )
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_filtered_debt_sum, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
      AND (v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'filtered_debt_sum', v_filtered_debt_sum,
        'items', v_items,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) TO service_role;

CREATE OR REPLACE FUNCTION public.get_avoirs_workspace(
    p_type text DEFAULT 'avoir_client'::text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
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
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_tx_prefix TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_status TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count BIGINT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_parties JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'avoir_client'));
    IF v_type NOT IN ('avoir_client', 'avoir_fournisseur') THEN
        RAISE EXCEPTION 'Type d''avoir invalide (%). Attendu avoir_client ou avoir_fournisseur.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'avoir_client' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'avoir_client' THEN '#AVR-' ELSE '#AVF-' END;
    v_tx_prefix := CASE WHEN v_type = 'avoir_client' THEN '#FAC-' ELSE '#ACH-' END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            po.id,
            po.type,
            po.party_id,
            po.party_type,
            po.status,
            ROUND(COALESCE(po.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(po.discount, 0), 2) AS discount,
            po.notes,
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            COALESCE(
                NULLIF(po.settlement_mode, ''),
                CASE WHEN tx.payment_method = 'cash' THEN 'cash' ELSE 'debt' END,
                'debt'
            ) AS settlement_mode,
            COALESCE(po.cash_register_id, tx.cash_register_id) AS cash_register_id,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            CASE
                WHEN po.status = 'Brouillon' AND po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                WHEN tx.parent_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(tx.parent_transaction_id::text, '-', ''), 8))
                WHEN EXISTS (
                    SELECT 1 FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) THEN 'Multiples (' || (
                    SELECT COUNT(DISTINCT oi.original_transaction_id)::text
                    FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) || ')'
                ELSE 'Multiples'
            END AS origin_doc_ref,
            CASE
                WHEN po.status IN ('Validé', 'Annulé') AND po.converted_transaction_id IS NOT NULL
                    THEN v_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            COALESCE((
                SELECT COUNT(*)::INT FROM public.pre_order_items cnt_i WHERE cnt_i.pre_order_id = po.id
            ), 0) AS items_count
        FROM public.pre_orders po
        JOIN public.profiles p ON p.id = po.party_id AND p.role = v_expected_role
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        LEFT JOIN public.transactions tx ON tx.id = po.converted_transaction_id
        WHERE po.type = v_type
          AND po.party_type = v_expected_role
          AND (v_utc_start IS NULL OR po.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR po.created_at < v_utc_end)
          AND (p_party_id IS NULL OR po.party_id = p_party_id)
          AND (v_is_admin OR po.created_by = v_caller OR tx.driver_id = v_caller OR tx.created_by = v_caller)
          AND (
              v_search IS NULL
              OR po.id::text ILIKE '%' || v_search || '%'
              OR (v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(po.converted_transaction_id::text, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.original_transaction_number, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous' OR bf.status = v_status
    ),
    paged AS (
        SELECT *
        FROM status_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_count', COUNT(*),
                'draft_count', COUNT(*) FILTER (WHERE status = 'Brouillon'),
                'draft_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Brouillon'), 0), 2),
                'validated_count', COUNT(*) FILTER (WHERE status = 'Validé'),
                'validated_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé'), 0), 2),
                'debt_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'debt'), 0), 2),
                'cash_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'cash'), 0), 2),
                'cancelled_count', COUNT(*) FILTER (WHERE status = 'Annulé')
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM status_filtered),
        ROUND(COALESCE((SELECT SUM(total_amount) FROM status_filtered), 0), 2),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'type', p.type,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'status', p.status,
                    'total_amount', p.total_amount,
                    'discount', p.discount,
                    'notes', p.notes,
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'settlement_mode', p.settlement_mode,
                    'cash_register_id', p.cash_register_id,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'origin_doc_ref', p.origin_doc_ref,
                    'converted_doc_ref', p.converted_doc_ref,
                    'items_count', p.items_count,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', poi.id,
                                'pre_order_id', poi.pre_order_id,
                                'product_id', poi.product_id,
                                'product_name', poi.product_name,
                                'product_brand', poi.product_brand,
                                'product_reference', poi.product_reference,
                                'quantity', poi.quantity,
                                'unit_price', ROUND(COALESCE(poi.unit_price, 0), 2),
                                'discount_percent', ROUND(COALESCE(poi.discount_percent, 0), 2),
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2),
                                'original_transaction_id', poi.original_transaction_id,
                                'original_transaction_item_id', poi.original_transaction_item_id,
                                'original_transaction_number', poi.original_transaction_number,
                                'original_transaction_date', poi.original_transaction_date
                            )
                            ORDER BY poi.id ASC
                        )
                        FROM public.pre_order_items poi
                        WHERE poi.pre_order_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', COALESCE(p.name, p.email, 'Tiers'),
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'role', p.role
        )
        ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
    ), '[]'::jsonb)
    INTO v_parties
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    WHERE p.role = v_expected_role;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
      AND (v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'parties', v_parties,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO service_role;

-- 9. Strict Register Ownership & Cost Confidentiality on process_sale_transaction / process_purchase_transaction
CREATE OR REPLACE FUNCTION public.process_sale_transaction(
    p_customer_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_sale'::text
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
    v_actor_id UUID;
    v_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_customer RECORD;
    v_method TEXT;
    v_source TEXT;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
    v_item_cogs NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;
    v_total_cogs NUMERIC(15,2) := 0;

    v_cash_register_id UUID := NULL;
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_customer_id IS NULL THEN
        RAISE EXCEPTION 'Client obligatoire pour enregistrer une vente.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_sale');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Article invalide dans le panier (product_id manquant).';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être supérieure à zéro.';
        END IF;

        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        IF v_unit_price < 0 THEN
            RAISE EXCEPTION 'Le prix unitaire ne peut pas être négatif.';
        END IF;

        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    v_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_discount < 0 OR v_discount > v_subtotal THEN
        RAISE EXCEPTION 'La remise globale (% DA) doit être comprise entre 0 et le sous-total (% DA).', v_discount, v_subtotal;
    END IF;

    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);
    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_customer
    FROM public.profiles
    WHERE id = p_customer_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Client introuvable.';
    END IF;
    IF v_customer.role != 'customer' THEN
        RAISE EXCEPTION 'Le profil sélectionné n''est pas un client.';
    END IF;

    v_debt_before := v_customer.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_doc_ref := '#FAC-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8));

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT (el->>'product_id')::UUID
        FROM jsonb_array_elements(p_items) el
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    IF v_method IN ('Espèces', 'cash') AND v_paid > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT driver_id, is_closed, COALESCE(status, 'open')
            INTO v_reg_driver_id, v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF NOT v_is_admin AND v_reg_driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un vendeur/livreur ne peut encaisser que dans sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id INTO v_cash_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL AND v_is_admin THEN
                SELECT id INTO v_cash_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour encaisser les espèces.';
            END IF;
        END IF;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, 'sale', p_customer_id, 'customer',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference INTO v_prod FROM public.products WHERE id = v_prod_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        )
        RETURNING COALESCE(fifo_actual_cogs, 0) INTO v_item_cogs;

        v_total_cogs := ROUND(v_total_cogs + COALESCE(v_item_cogs, 0), 2);
    END LOOP;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            p_customer_id, 'customer', v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_ref,
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'total_fifo_cogs', CASE WHEN v_is_admin THEN v_total_cogs ELSE 0 END,
        'estimated_margin', CASE WHEN v_is_admin THEN ROUND(v_net_total - v_total_cogs, 2) ELSE 0 END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_purchase_transaction(
    p_supplier_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_purchase'::text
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
    v_actor_id UUID;
    v_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_supplier RECORD;
    v_method TEXT;
    v_source TEXT;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
    v_update_prices BOOLEAN;
    v_retail_price NUMERIC(15,2);
    v_wholesale_price NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;

    v_cash_register_id UUID := NULL;
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_expected_distinct INT := 0;
    v_locked_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_supplier_id IS NULL THEN
        RAISE EXCEPTION 'Fournisseur obligatoire pour enregistrer un achat.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_purchase');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Article invalide dans le panier (product_id manquant).';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être supérieure à zéro.';
        END IF;

        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        IF v_unit_price < 0 THEN
            RAISE EXCEPTION 'Le prix d''achat unitaire ne peut pas être négatif.';
        END IF;

        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    v_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_discount < 0 OR v_discount > v_subtotal THEN
        RAISE EXCEPTION 'La remise globale (% DA) doit être comprise entre 0 et le sous-total (% DA).', v_discount, v_subtotal;
    END IF;

    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);
    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_supplier
    FROM public.profiles
    WHERE id = p_supplier_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fournisseur introuvable.';
    END IF;
    IF v_supplier.role != 'supplier' THEN
        RAISE EXCEPTION 'Le profil sélectionné n''est pas un fournisseur.';
    END IF;

    v_debt_before := v_supplier.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le total dû au fournisseur (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_doc_ref := '#ACH-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8));

    SELECT COUNT(DISTINCT (el->>'product_id')::UUID)
    INTO v_expected_distinct
    FROM jsonb_array_elements(p_items) el;

    WITH locked AS (
        SELECT p.id
        FROM public.products p
        WHERE p.id IN (
            SELECT DISTINCT (el->>'product_id')::UUID
            FROM jsonb_array_elements(p_items) el
        )
        ORDER BY p.id ASC
        FOR UPDATE
    )
    SELECT COUNT(*) INTO v_locked_count FROM locked;

    IF v_locked_count != v_expected_distinct THEN
        RAISE EXCEPTION 'Un ou plusieurs produits du panier sont introuvables.';
    END IF;

    IF v_method IN ('Espèces', 'cash') AND v_paid > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT driver_id, is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
            INTO v_reg_driver_id, v_reg_closed, v_reg_status, v_reg_balance
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF NOT v_is_admin AND v_reg_driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un vendeur/livreur ne peut décaisser que depuis sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_cash_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL AND v_is_admin THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour régler cet achat en espèces.';
            END IF;
        END IF;

        IF COALESCE(v_reg_balance, 0) < v_paid THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Montant demandé : % DA).', v_reg_balance, v_paid;
        END IF;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, 'purchase', p_supplier_id, 'supplier',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference, price_per_unit, price_per_carton
        INTO v_prod
        FROM public.products
        WHERE id = v_prod_id;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        );

        v_update_prices := v_is_admin AND COALESCE((v_item->>'update_selling_prices')::BOOLEAN, false);
        IF v_update_prices THEN
            v_retail_price := ROUND(COALESCE((v_item->>'retail_price')::NUMERIC, COALESCE(v_prod.price_per_unit, 0)), 2);
            v_wholesale_price := ROUND(COALESCE((v_item->>'wholesale_price')::NUMERIC, COALESCE(v_prod.price_per_carton, 0)), 2);

            UPDATE public.products
            SET price_per_unit = v_retail_price,
                price_per_carton = v_wholesale_price,
                updated_at = NOW()
            WHERE id = v_prod_id;
        ELSE
            UPDATE public.products
            SET updated_at = NOW()
            WHERE id = v_prod_id;
        END IF;
    END LOOP;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            p_supplier_id, 'supplier', v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_ref,
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'items_count', jsonb_array_length(p_items)
    );
END;
$function$;

-- 10. Single-Round-Trip Driver Dashboard Workspace RPC
CREATE OR REPLACE FUNCTION public.get_driver_dashboard_workspace(p_as_of_date date DEFAULT NULL::date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_today DATE;
    v_utc_today_start TIMESTAMPTZ;
    v_utc_tomorrow_start TIMESTAMPTZ;
    v_utc_week_start TIMESTAMPTZ;
    v_utc_month_start TIMESTAMPTZ;

    v_kpi JSONB := '{}'::jsonb;
    v_register JSONB := NULL;
    v_reg_id UUID;
    v_stats JSONB := '{}'::jsonb;
    v_orders JSONB := '[]'::jsonb;
    v_today_txs JSONB := '[]'::jsonb;
    v_reminders JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NULL THEN
        SELECT id INTO v_caller FROM public.profiles WHERE role = 'driver' ORDER BY created_at ASC LIMIT 1;
    ELSE
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
    END IF;

    v_today := COALESCE(p_as_of_date, (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE);
    v_utc_today_start := v_today::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_tomorrow_start := (v_today + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_week_start := (v_today - INTERVAL '6 days')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_month_start := date_trunc('month', v_today)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    v_kpi := public.get_driver_kpi_progress(v_caller, v_today);

    SELECT cr.id
    INTO v_reg_id
    FROM public.cash_registers cr
    WHERE cr.driver_id = v_caller
      AND COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
    ORDER BY cr.date DESC, cr.created_at DESC
    LIMIT 1;

    IF v_reg_id IS NOT NULL THEN
        SELECT jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'date', cr.date,
            'opening_balance', ROUND(COALESCE(cr.opening_balance, 0), 2),
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'is_closed', COALESCE(cr.is_closed, false),
            'created_at', cr.created_at,
            'inflows_total', ROUND(COALESCE((
                SELECT SUM(ct.amount) FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id AND ct.is_inflow = true
            ), 0), 2),
            'outflows_total', ROUND(COALESCE((
                SELECT SUM(ct.amount) FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id AND ct.is_inflow = false
            ), 0), 2)
        )
        INTO v_register
        FROM public.cash_registers cr
        WHERE cr.id = v_reg_id;
    END IF;

    SELECT jsonb_build_object(
        'today_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'today_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ),
        'today_returns_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale_return' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'today_collected', ROUND(
            COALESCE(SUM(amount_paid) FILTER (
                WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0)
            + COALESCE(SUM(total_amount) FILTER (
                WHERE category = 'customer_payment' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0)
            - COALESCE(SUM(amount_paid) FILTER (
                WHERE category = 'sale_return' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0),
        2),
        'week_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_week_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'week_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_week_start AND created_at < v_utc_tomorrow_start
        ),
        'month_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_month_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'month_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_month_start AND created_at < v_utc_tomorrow_start
        )
    )
    INTO v_stats
    FROM public.transactions t
    WHERE COALESCE(t.is_cancelled, false) = false
      AND (t.driver_id = v_caller OR t.created_by = v_caller)
      AND t.category IN ('sale', 'sale_return', 'customer_payment')
      AND t.created_at >= LEAST(v_utc_week_start, v_utc_month_start)
      AND t.created_at < v_utc_tomorrow_start;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', o.id,
            'doc_ref', '#CMD-' || UPPER(LEFT(REPLACE(o.id::text, '-', ''), 8)),
            'customer_id', o.customer_id,
            'customer_name', COALESCE(c.name, 'Client'),
            'customer_phone', COALESCE(c.phone, ''),
            'customer_address', COALESCE(c.address, ''),
            'status', o.status,
            'total_amount', ROUND(COALESCE(o.total_amount, 0), 2),
            'paid_amount', ROUND(COALESCE(o.paid_amount, 0), 2),
            'items_count', CASE WHEN jsonb_typeof(o.items) = 'array' THEN jsonb_array_length(o.items) ELSE 0 END,
            'delivery_date', o.delivery_date,
            'created_at', o.created_at,
            'is_assigned_to_me', (o.driver_id = v_caller)
        )
        ORDER BY (CASE WHEN o.driver_id = v_caller THEN 0 ELSE 1 END), o.created_at DESC
    ), '[]'::jsonb)
    INTO v_orders
    FROM public.orders o
    LEFT JOIN public.profiles c ON c.id = o.customer_id
    WHERE (o.driver_id = v_caller OR o.driver_id IS NULL)
      AND o.status IN ('pending', 'confirmed', 'delivering');

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', t.id,
            'category', t.category,
            'doc_ref', CASE t.category
                WHEN 'sale' THEN '#FAC-'
                WHEN 'sale_return' THEN '#AVR-'
                WHEN 'customer_payment' THEN '#PAI-'
                WHEN 'purchase' THEN '#ACH-'
                WHEN 'purchase_return' THEN '#AVF-'
                WHEN 'supplier_payment' THEN '#PAF-'
                ELSE '#TX-'
            END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
            'party_id', t.party_id,
            'party_name', COALESCE(p.name, 'Tiers'),
            'party_phone', COALESCE(p.phone, ''),
            'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
            'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
            'remaining_amount', GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0),
            'payment_method', t.payment_method,
            'source', t.source,
            'created_at', t.created_at
        )
        ORDER BY t.created_at DESC
    ), '[]'::jsonb)
    INTO v_today_txs
    FROM public.transactions t
    LEFT JOIN public.profiles p ON p.id = t.party_id
    WHERE COALESCE(t.is_cancelled, false) = false
      AND (t.driver_id = v_caller OR t.created_by = v_caller)
      AND t.created_at >= v_utc_today_start
      AND t.created_at < v_utc_tomorrow_start;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', r.id,
            'customer_id', r.customer_id,
            'customer_name', COALESCE(c.name, 'Client'),
            'customer_phone', COALESCE(c.phone, ''),
            'customer_debt', ROUND(COALESCE(c.total_debt, 0), 2),
            'amount', ROUND(COALESCE(r.amount, 0), 2),
            'due_date', r.due_date,
            'notes', r.notes,
            'status', r.status
        )
        ORDER BY r.due_date ASC, r.created_at DESC
    ), '[]'::jsonb)
    INTO v_reminders
    FROM public.collection_reminders r
    JOIN public.profiles c ON c.id = r.customer_id
    WHERE r.assigned_driver_id = v_caller
      AND COALESCE(LOWER(r.status), 'pending') IN ('pending', 'scheduled')
      AND r.due_date <= v_today;

    RETURN jsonb_build_object(
        'as_of_date', v_today,
        'kpi_progress', v_kpi,
        'cash_register', v_register,
        'stats', v_stats,
        'assigned_orders', v_orders,
        'today_transactions', v_today_txs,
        'today_reminders', v_reminders
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_driver_dashboard_workspace(date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_driver_dashboard_workspace(date) TO service_role;

NOTIFY pgrst, 'reload schema';
