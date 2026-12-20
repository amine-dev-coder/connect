-- ============================================================================
-- Customer Mode Phase 1 (P0): Server-Side Order Pricing, Orders RLS Lockdown,
-- and Catalog Cost/Stock Isolation (buying_price & stock_actuel hidden from anon/customer)
-- ============================================================================

-- 1. Idempotency column on public.orders for reliable customer checkout retries
ALTER TABLE public.orders
    ADD COLUMN IF NOT EXISTS client_request_id TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_orders_client_request_id_unique
    ON public.orders (client_request_id)
    WHERE client_request_id IS NOT NULL;

-- 2. Customer-safe catalog RPC (strictly omits buying_price & stock_actuel)
CREATE OR REPLACE FUNCTION public.catalog_products(
    p_category_id INT DEFAULT NULL,
    p_search TEXT DEFAULT NULL,
    p_barcode TEXT DEFAULT NULL,
    p_product_id UUID DEFAULT NULL,
    p_limit INT DEFAULT NULL,
    p_offset INT DEFAULT 0
)
RETURNS TABLE (
    id UUID,
    name TEXT,
    pieces_per_carton INTEGER,
    price_per_unit NUMERIC,
    price_per_carton NUMERIC,
    category_id INTEGER,
    image_url TEXT,
    reference TEXT,
    brand TEXT,
    barcode TEXT,
    stock_minimum INTEGER,
    is_active BOOLEAN,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_limit INT := CASE WHEN p_limit IS NULL THEN NULL ELSE LEAST(GREATEST(p_limit, 1), 1000) END;
    v_offset INT := GREATEST(COALESCE(p_offset, 0), 0);
    v_search TEXT := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_escaped TEXT := NULL;
    v_barcode TEXT := NULLIF(BTRIM(COALESCE(p_barcode, '')), '');
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF v_search IS NOT NULL THEN
        v_escaped := REPLACE(REPLACE(REPLACE(v_search, '\', '\\'), '%', '\%'), '_', '\_');
    END IF;

    RETURN QUERY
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
        p.stock_minimum,
        p.is_active,
        p.created_at,
        p.updated_at
    FROM public.products p
    WHERE COALESCE(p.is_active, true) = true
      AND (p_product_id IS NULL OR p.id = p_product_id)
      AND (p_category_id IS NULL OR p.category_id = p_category_id)
      AND (v_barcode IS NULL OR p.barcode = v_barcode)
      AND (
          v_escaped IS NULL
          OR p.name ILIKE '%' || v_escaped || '%' ESCAPE '\'
          OR COALESCE(p.brand, '') ILIKE '%' || v_escaped || '%' ESCAPE '\'
          OR COALESCE(p.reference, '') ILIKE '%' || v_escaped || '%' ESCAPE '\'
          OR COALESCE(p.barcode, '') ILIKE '%' || v_escaped || '%' ESCAPE '\'
      )
    ORDER BY p.name ASC
    LIMIT v_limit
    OFFSET v_offset;
END;
$$;

REVOKE ALL ON FUNCTION public.catalog_products(INT, TEXT, TEXT, UUID, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.catalog_products(INT, TEXT, TEXT, UUID, INT, INT) TO authenticated;

-- 3. Restrict direct public.products access from anon and customers (keep Driver & Admin access intact)
REVOKE ALL ON public.products FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.products TO authenticated;

DROP POLICY IF EXISTS "Products viewable by everyone" ON public.products;
DROP POLICY IF EXISTS "Staff can view products" ON public.products;
CREATE POLICY "Staff can view products"
    ON public.products
    FOR SELECT
    TO authenticated
    USING (public._is_staff_caller());

-- 4. Atomic Server-Priced Customer Order Creation RPC
CREATE OR REPLACE FUNCTION public.create_customer_order(
    p_items JSONB,
    p_client_request_id TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_is_active BOOLEAN := false;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing public.orders%ROWTYPE;
    v_order_id UUID := gen_random_uuid();
    v_created_at TIMESTAMPTZ := NOW();
    v_normalized_items JSONB := '[]'::jsonb;
    v_total_amount NUMERIC(15,2) := 0;
    v_raw_item RECORD;
    v_prod RECORD;
    v_qty INTEGER;
    v_unit_price NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT COALESCE(p.is_active, true)
    INTO v_is_active
    FROM public.profiles p
    WHERE p.id = v_caller;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profil utilisateur introuvable.';
    END IF;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'Ce compte a été désactivé par l''administrateur.';
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('cust_ord:' || v_caller::text || ':' || v_req_id));
        SELECT *
        INTO v_existing
        FROM public.orders o
        WHERE o.client_request_id = v_req_id
        LIMIT 1;

        IF FOUND THEN
            IF v_existing.customer_id IS DISTINCT FROM v_caller THEN
                RAISE EXCEPTION 'Accès refusé : identifiant de requête invalide.';
            END IF;
            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'id', v_existing.id,
                'customer_id', v_existing.customer_id,
                'total_amount', ROUND(COALESCE(v_existing.total_amount, 0), 2),
                'paid_amount', ROUND(COALESCE(v_existing.paid_amount, 0), 2),
                'status', COALESCE(v_existing.status, 'pending'),
                'items', COALESCE(v_existing.items, '[]'::jsonb),
                'created_at', v_existing.created_at
            );
        END IF;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'La commande doit contenir au moins un article.';
    END IF;

    IF jsonb_array_length(p_items) > 500 THEN
        RAISE EXCEPTION 'Nombre maximum d''articles par commande dépassé (500).';
    END IF;

    FOR v_raw_item IN
        SELECT
            elem->>'product_id' AS raw_product_id,
            COALESCE((elem->>'quantity')::NUMERIC, 0) AS raw_qty
        FROM jsonb_array_elements(p_items) WITH ORDINALITY AS t(elem, ord)
        ORDER BY t.ord
    LOOP
        IF v_raw_item.raw_product_id IS NULL
           OR v_raw_item.raw_product_id !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN
            RAISE EXCEPTION 'Identifiant produit invalide dans la commande.';
        END IF;

        v_qty := FLOOR(v_raw_item.raw_qty)::INTEGER;
        IF v_qty <= 0 OR v_qty::NUMERIC <> v_raw_item.raw_qty THEN
            RAISE EXCEPTION 'La quantité doit être un entier positif (>= 1).';
        END IF;

        SELECT
            p.id,
            p.name,
            p.brand,
            p.reference,
            COALESCE(p.pieces_per_carton, 0) AS pieces_per_carton,
            ROUND(COALESCE(p.price_per_unit, 0), 2) AS price_per_unit,
            ROUND(COALESCE(p.price_per_carton, p.price_per_unit, 0), 2) AS price_per_carton,
            COALESCE(p.is_active, true) AS is_active
        INTO v_prod
        FROM public.products p
        WHERE p.id = v_raw_item.raw_product_id::UUID;

        IF NOT FOUND OR NOT v_prod.is_active THEN
            RAISE EXCEPTION 'Produit introuvable ou inactif (%).', v_raw_item.raw_product_id;
        END IF;

        IF v_prod.pieces_per_carton > 0 AND v_qty >= v_prod.pieces_per_carton AND v_prod.price_per_carton > 0 THEN
            v_unit_price := v_prod.price_per_carton;
        ELSE
            v_unit_price := v_prod.price_per_unit;
        END IF;

        v_line_total := ROUND(v_unit_price * v_qty, 2);
        v_total_amount := ROUND(v_total_amount + v_line_total, 2);

        v_normalized_items := v_normalized_items || jsonb_build_array(
            jsonb_build_object(
                'product_id', v_prod.id,
                'product_name', v_prod.name,
                'quantity', v_qty,
                'unit_price', v_unit_price,
                'total_price', v_line_total,
                'discount_percent', 0,
                'brand', COALESCE(v_prod.brand, ''),
                'reference', COALESCE(v_prod.reference, '')
            )
        );
    END LOOP;

    IF v_total_amount <= 0 THEN
        RAISE EXCEPTION 'Montant de commande invalide.';
    END IF;

    INSERT INTO public.orders (
        id, customer_id, driver_id, seller_id,
        total_amount, paid_amount, status, items,
        client_request_id, created_at
    ) VALUES (
        v_order_id, v_caller, NULL, NULL,
        v_total_amount, 0.0, 'pending', v_normalized_items,
        v_req_id, v_created_at
    );

    RETURN jsonb_build_object(
        'success', true,
        'idempotent_replay', false,
        'id', v_order_id,
        'customer_id', v_caller,
        'total_amount', v_total_amount,
        'paid_amount', 0.0,
        'status', 'pending',
        'items', v_normalized_items,
        'created_at', v_created_at
    );
END;
$$;

REVOKE ALL ON FUNCTION public.create_customer_order(JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_customer_order(JSONB, TEXT) TO authenticated;

-- 5. Lock down public.orders RLS policies & mutation trigger for customers
REVOKE ALL ON public.orders FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.orders TO authenticated;

DROP POLICY IF EXISTS "Authenticated create own or staff orders" ON public.orders;
DROP POLICY IF EXISTS "Staff create orders" ON public.orders;
CREATE POLICY "Staff create orders"
    ON public.orders
    FOR INSERT
    TO authenticated
    WITH CHECK (
        public._is_admin_caller()
        OR (
            public._is_staff_caller()
            AND (
                seller_id = (SELECT auth.uid())
                OR driver_id = (SELECT auth.uid())
            )
        )
    );

DROP POLICY IF EXISTS "Staff or owner update non-final orders" ON public.orders;
CREATE POLICY "Staff or owner update non-final orders"
    ON public.orders
    FOR UPDATE
    TO authenticated
    USING (
        public._is_admin_caller()
        OR (
            COALESCE(status, 'pending') NOT IN ('delivered', 'cancelled')
            AND (
                (
                    public._is_staff_caller()
                    AND (
                        driver_id = (SELECT auth.uid())
                        OR seller_id = (SELECT auth.uid())
                        OR driver_id IS NULL
                    )
                )
                OR (
                    customer_id = (SELECT auth.uid())
                    AND COALESCE(status, 'pending') = 'pending'
                )
            )
        )
    )
    WITH CHECK (
        public._is_admin_caller()
        OR (
            public._is_staff_caller()
            AND (
                driver_id = (SELECT auth.uid())
                OR seller_id = (SELECT auth.uid())
                OR driver_id IS NULL
            )
        )
        OR (
            customer_id = (SELECT auth.uid())
            AND status = 'cancelled'
        )
    );

CREATE OR REPLACE FUNCTION public.trg_protect_orders_mutation_fn()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF current_user IN ('authenticated', 'anon') AND NOT public._is_admin_caller() THEN
        IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent supprimer des commandes.';
        ELSIF TG_OP = 'UPDATE' THEN
            IF OLD.status IN ('delivered', 'cancelled') THEN
                RAISE EXCEPTION 'Modification interdite : commande déjà finalisée (%).', OLD.status;
            END IF;

            IF NOT public._is_staff_caller() THEN
                IF NOT (
                    OLD.customer_id = (SELECT auth.uid())
                    AND COALESCE(OLD.status, 'pending') = 'pending'
                    AND NEW.status = 'cancelled'
                ) THEN
                    RAISE EXCEPTION 'Accès refusé : transition de statut non autorisée.';
                END IF;

                IF NEW.items IS DISTINCT FROM OLD.items
                   OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
                   OR NEW.paid_amount IS DISTINCT FROM OLD.paid_amount
                   OR NEW.driver_id IS DISTINCT FROM OLD.driver_id
                   OR NEW.seller_id IS DISTINCT FROM OLD.seller_id
                   OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
                   OR NEW.delivery_date IS DISTINCT FROM OLD.delivery_date
                   OR NEW.delivered_at IS DISTINCT FROM OLD.delivered_at
                   OR NEW.delivered_by IS DISTINCT FROM OLD.delivered_by
                   OR NEW.created_at IS DISTINCT FROM OLD.created_at
                   OR NEW.client_request_id IS DISTINCT FROM OLD.client_request_id THEN
                    RAISE EXCEPTION 'Accès refusé : un client ne peut pas modifier les articles, le montant ou l''attribution d''une commande.';
                END IF;
            END IF;

            IF NEW.delivered_at IS DISTINCT FROM OLD.delivered_at OR NEW.delivered_by IS DISTINCT FROM OLD.delivered_by THEN
                RAISE EXCEPTION 'Accès refusé : utilisez la validation atomique de livraison.';
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;
