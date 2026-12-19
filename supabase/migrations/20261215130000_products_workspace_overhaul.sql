-- Phase 12: Executive Products & Stock Workspace Overhaul
-- 1. Normalize legacy NULL is_active rows to true and enforce default true on products.
-- 2. Add admin write RLS policies on categories for inline category creation.
-- 3. Add get_products_workspace RPC with server-side pagination, multi-field search,
--    category/brand/status/stock filters, and live FIFO batch stock valuation.
-- 4. Add safe_delete_or_archive_product and reactivate_product RPCs.

-- 1. Data hygiene & column defaults
UPDATE public.products
SET is_active = true
WHERE is_active IS NULL;

ALTER TABLE public.products
    ALTER COLUMN is_active SET DEFAULT true,
    ALTER COLUMN stock_minimum SET DEFAULT 10;

-- 2. Categories admin RLS write policies
DROP POLICY IF EXISTS "Admins can insert categories" ON public.categories;
CREATE POLICY "Admins can insert categories"
ON public.categories
FOR INSERT
TO authenticated
WITH CHECK (
    EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.role = 'admin'
    )
);

DROP POLICY IF EXISTS "Admins can update categories" ON public.categories;
CREATE POLICY "Admins can update categories"
ON public.categories
FOR UPDATE
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.role = 'admin'
    )
)
WITH CHECK (
    EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.role = 'admin'
    )
);

DROP POLICY IF EXISTS "Admins can delete categories" ON public.categories;
CREATE POLICY "Admins can delete categories"
ON public.categories
FOR DELETE
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = (SELECT auth.uid()) AND p.role = 'admin'
    )
);

-- 3. Server-side Products Workspace RPC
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
    v_is_admin BOOLEAN := false;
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
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Produits actifs');
    v_brand := COALESCE(NULLIF(BTRIM(COALESCE(p_brand, '')), ''), 'Tous');
    v_stock_filter := COALESCE(NULLIF(BTRIM(COALESCE(p_stock_filter, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_search_col := COALESCE(NULLIF(BTRIM(COALESCE(p_search_column, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH batch_agg AS (
        SELECT
            ib.product_id,
            ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_qty,
            ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2) AS fifo_value
        FROM public.inventory_batches ib
        GROUP BY ib.product_id
    ),
    tx_ref_agg AS (
        SELECT
            ti.product_id,
            COUNT(*) AS tx_items_count
        FROM public.transaction_items ti
        WHERE ti.product_id IS NOT NULL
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
            p.buying_price,
            COALESCE(p.stock_actuel, 0) AS stock_actuel,
            p.updated_at,
            COALESCE(p.stock_minimum, 10) AS stock_minimum,
            COALESCE(p.is_active, true) AS is_active,
            COALESCE(c.name, '-') AS category_name,
            COALESCE(ba.fifo_qty, 0) AS fifo_qty,
            COALESCE(ba.fifo_value, 0) AS fifo_value,
            CASE
                WHEN COALESCE(ba.fifo_qty, 0) > 0 THEN ROUND(ba.fifo_value / ba.fifo_qty, 2)
                ELSE ROUND(COALESCE(p.buying_price, 0), 2)
            END AS fifo_avg_cost,
            COALESCE(tr.tx_items_count, 0) AS tx_items_count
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
            OR (v_search_col = 'Prix d''achat' AND COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%')
            OR (v_search_col = 'Tous' AND (
                COALESCE(e.name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.category_name, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.reference, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.barcode, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.brand, '') ILIKE '%' || v_search || '%'
                OR COALESCE(e.buying_price::text, '') ILIKE '%' || v_search || '%'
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
                'fifo_stock_value', ROUND(COALESCE(SUM(fifo_value), 0), 2),
                'total_units_in_stock', COALESCE(SUM(GREATEST(stock_actuel, 0)) FILTER (WHERE is_active), 0)
            )
            FROM enriched
        ),
        (SELECT COUNT(*) FROM filtered),
        (SELECT ROUND(COALESCE(SUM(fifo_value), 0), 2) FROM filtered),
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

-- 4. Safe archive / delete & reactivate RPCs
CREATE OR REPLACE FUNCTION public.safe_delete_or_archive_product(
    p_product_id uuid,
    p_hard_delete boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_ref_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    SELECT COUNT(*) INTO v_ref_count
    FROM public.transaction_items
    WHERE product_id = p_product_id;

    IF p_hard_delete THEN
        IF v_ref_count > 0 THEN
            RAISE EXCEPTION 'Suppression définitive impossible : ce produit est référencé dans % ligne(s) de transaction. Veuillez l''archiver à la place.', v_ref_count;
        END IF;

        DELETE FROM public.products WHERE id = p_product_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable.';
        END IF;

        RETURN jsonb_build_object('action', 'deleted', 'product_id', p_product_id);
    ELSE
        UPDATE public.products
        SET is_active = false, updated_at = NOW()
        WHERE id = p_product_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable.';
        END IF;

        RETURN jsonb_build_object('action', 'archived', 'product_id', p_product_id);
    END IF;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.safe_delete_or_archive_product(uuid, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.reactivate_product(p_product_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    UPDATE public.products
    SET is_active = true, updated_at = NOW()
    WHERE id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Produit introuvable.';
    END IF;

    RETURN jsonb_build_object('action', 'reactivated', 'product_id', p_product_id);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.reactivate_product(uuid) TO authenticated;
