-- ============================================================================
-- Dynamic Driver Permissions — Phase 1: DB Foundation & buying_price Masking
-- 1. public.driver_permissions + public.driver_permission_audit_log (RLS + REVOKE anon)
-- 2. _default_driver_permissions(), _driver_effective_permissions_for(uuid),
--    _driver_has_permission(text), _require_driver_permission(text)
-- 3. Admin RPCs: get_admin_driver_permissions_workspace(), upsert_driver_permissions(...)
-- 4. Staff RPC: get_my_driver_permissions(), + embedded permissions in
--    get_pos_bootstrap() & get_purchase_bootstrap()
-- 5. get_products_catalog_delta(p_since) dynamically masking buying_price per driver
-- 6. Zero-breakage backfill for all existing drivers (honoring company_settings)
-- ============================================================================

-- 1. TABLES & ROW LEVEL SECURITY
CREATE TABLE IF NOT EXISTS public.driver_permissions (
    driver_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    preset TEXT NOT NULL DEFAULT 'standard_driver',
    permissions JSONB NOT NULL DEFAULT '{}'::jsonb,
    updated_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_driver_permissions_preset CHECK (
        preset IN ('standard_driver', 'field_delivery', 'counter_seller', 'delegated_manager', 'custom')
    )
);

CREATE TABLE IF NOT EXISTS public.driver_permission_audit_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    driver_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    changed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    old_preset TEXT,
    new_preset TEXT NOT NULL,
    old_permissions JSONB,
    new_permissions JSONB NOT NULL,
    reason TEXT,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_driver_permission_audit_driver_time
    ON public.driver_permission_audit_log (driver_id, changed_at DESC);

ALTER TABLE public.driver_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.driver_permission_audit_log ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.driver_permissions FROM PUBLIC, anon;
REVOKE ALL ON TABLE public.driver_permission_audit_log FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.driver_permissions TO authenticated;
GRANT ALL ON TABLE public.driver_permissions TO service_role;
GRANT ALL ON TABLE public.driver_permission_audit_log TO service_role;

DROP POLICY IF EXISTS "Drivers read own permissions or admin reads all" ON public.driver_permissions;
CREATE POLICY "Drivers read own permissions or admin reads all"
    ON public.driver_permissions FOR SELECT
    TO authenticated
    USING (
        public._is_admin_caller()
        OR (driver_id = (SELECT auth.uid()) AND public._is_staff_caller())
    );

DROP POLICY IF EXISTS "Admins read permission audit logs" ON public.driver_permission_audit_log;
CREATE POLICY "Admins read permission audit logs"
    ON public.driver_permission_audit_log FOR SELECT
    TO authenticated
    USING (public._is_admin_caller());

-- Enable Realtime only if publication exists (no-op otherwise)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
       AND NOT EXISTS (
           SELECT 1
           FROM pg_publication_tables
           WHERE pubname = 'supabase_realtime'
             AND schemaname = 'public'
             AND tablename = 'driver_permissions'
       ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.driver_permissions;
    END IF;
EXCEPTION
    WHEN OTHERS THEN
        NULL;
END $$;

-- 2. CANONICAL DEFAULTS & PERMISSION RESOLVERS
CREATE OR REPLACE FUNCTION public._default_driver_permissions()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
    SELECT jsonb_build_object(
        'sales.pos', true,
        'sales.custom_discount', true,
        'sales.devis', true,
        'sales.view_admin_devis', COALESCE((
            SELECT bool_or(COALESCE(cs.drivers_can_view_admin_proformas, false))
            FROM public.company_settings cs
        ), false),
        'sales.cancel_own', false,
        'orders.manage', true,
        'purchases.create', true,
        'purchases.bon_commande', true,
        'suppliers.manage', true,
        'returns.client_avoir', true,
        'returns.supplier_avoir', true,
        'customers.manage', true,
        'debts.collect_customer', true,
        'debts.pay_supplier', true,
        'debts.apply_discount', true,
        'products.view_buying_price', true,
        'cash.view_balance', true,
        'cash.transfer', true,
        'cash.manual_entry', false
    );
$function$;

CREATE OR REPLACE FUNCTION public._driver_preset_permissions(p_preset text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_clean TEXT := LOWER(COALESCE(BTRIM(p_preset), 'standard_driver'));
    v_base JSONB := public._default_driver_permissions();
BEGIN
    CASE v_clean
        WHEN 'field_delivery' THEN
            RETURN v_base || jsonb_build_object(
                'sales.custom_discount', false,
                'sales.devis', false,
                'sales.view_admin_devis', false,
                'sales.cancel_own', false,
                'purchases.create', false,
                'purchases.bon_commande', false,
                'suppliers.manage', false,
                'returns.supplier_avoir', false,
                'debts.pay_supplier', false,
                'debts.apply_discount', false,
                'products.view_buying_price', false,
                'cash.manual_entry', false
            );
        WHEN 'counter_seller' THEN
            RETURN v_base || jsonb_build_object(
                'sales.cancel_own', false,
                'cash.manual_entry', false
            );
        WHEN 'delegated_manager' THEN
            RETURN v_base || jsonb_build_object(
                'sales.view_admin_devis', true,
                'sales.cancel_own', true,
                'cash.manual_entry', true
            );
        ELSE
            RETURN v_base;
    END CASE;
END;
$function$;

CREATE OR REPLACE FUNCTION public._driver_effective_permissions_for(p_driver_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_defaults JSONB := public._default_driver_permissions();
    v_override JSONB;
BEGIN
    IF p_driver_id IS NULL THEN
        RETURN v_defaults;
    END IF;

    SELECT dp.permissions
    INTO v_override
    FROM public.driver_permissions dp
    WHERE dp.driver_id = p_driver_id;

    IF v_override IS NULL THEN
        RETURN v_defaults;
    END IF;

    RETURN jsonb_build_object(
        'sales.pos', COALESCE((v_override->>'sales.pos')::boolean, (v_defaults->>'sales.pos')::boolean),
        'sales.custom_discount', COALESCE((v_override->>'sales.custom_discount')::boolean, (v_defaults->>'sales.custom_discount')::boolean),
        'sales.devis', COALESCE((v_override->>'sales.devis')::boolean, (v_defaults->>'sales.devis')::boolean),
        'sales.view_admin_devis', COALESCE((v_override->>'sales.view_admin_devis')::boolean, (v_defaults->>'sales.view_admin_devis')::boolean),
        'sales.cancel_own', COALESCE((v_override->>'sales.cancel_own')::boolean, (v_defaults->>'sales.cancel_own')::boolean),
        'orders.manage', COALESCE((v_override->>'orders.manage')::boolean, (v_defaults->>'orders.manage')::boolean),
        'purchases.create', COALESCE((v_override->>'purchases.create')::boolean, (v_defaults->>'purchases.create')::boolean),
        'purchases.bon_commande', COALESCE((v_override->>'purchases.bon_commande')::boolean, (v_defaults->>'purchases.bon_commande')::boolean),
        'suppliers.manage', COALESCE((v_override->>'suppliers.manage')::boolean, (v_defaults->>'suppliers.manage')::boolean),
        'returns.client_avoir', COALESCE((v_override->>'returns.client_avoir')::boolean, (v_defaults->>'returns.client_avoir')::boolean),
        'returns.supplier_avoir', COALESCE((v_override->>'returns.supplier_avoir')::boolean, (v_defaults->>'returns.supplier_avoir')::boolean),
        'customers.manage', COALESCE((v_override->>'customers.manage')::boolean, (v_defaults->>'customers.manage')::boolean),
        'debts.collect_customer', COALESCE((v_override->>'debts.collect_customer')::boolean, (v_defaults->>'debts.collect_customer')::boolean),
        'debts.pay_supplier', COALESCE((v_override->>'debts.pay_supplier')::boolean, (v_defaults->>'debts.pay_supplier')::boolean),
        'debts.apply_discount', COALESCE((v_override->>'debts.apply_discount')::boolean, (v_defaults->>'debts.apply_discount')::boolean),
        'products.view_buying_price', COALESCE((v_override->>'products.view_buying_price')::boolean, (v_defaults->>'products.view_buying_price')::boolean),
        'cash.view_balance', COALESCE((v_override->>'cash.view_balance')::boolean, (v_defaults->>'cash.view_balance')::boolean),
        'cash.transfer', COALESCE((v_override->>'cash.transfer')::boolean, (v_defaults->>'cash.transfer')::boolean),
        'cash.manual_entry', COALESCE((v_override->>'cash.manual_entry')::boolean, (v_defaults->>'cash.manual_entry')::boolean)
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public._driver_has_permission(p_perm text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
    v_active BOOLEAN;
    v_perm TEXT := LOWER(COALESCE(BTRIM(p_perm), ''));
    v_eff JSONB;
BEGIN
    IF v_perm = '' THEN
        RETURN false;
    END IF;

    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        -- Allows privileged migrations / SQL editor / service_role execution
        RETURN true;
    END IF;

    SELECT p.role, COALESCE(p.is_active, true)
    INTO v_role, v_active
    FROM public.profiles p
    WHERE p.id = v_uid;

    IF NOT COALESCE(v_active, false) THEN
        RETURN false;
    END IF;

    IF v_role = 'admin' THEN
        RETURN true;
    END IF;

    IF v_role IS DISTINCT FROM 'driver' THEN
        RETURN false;
    END IF;

    v_eff := public._driver_effective_permissions_for(v_uid);
    RETURN COALESCE((v_eff->>v_perm)::boolean, false);
END;
$function$;

CREATE OR REPLACE FUNCTION public._require_driver_permission(p_perm text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public._driver_has_permission(p_perm) THEN
        RAISE EXCEPTION 'Permission requise : %', p_perm
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

-- 3. BACKFILL EXISTING DRIVERS (ZERO BREAKAGE)
INSERT INTO public.driver_permissions (driver_id, preset, permissions, updated_at)
SELECT
    p.id,
    'standard_driver',
    public._default_driver_permissions(),
    NOW()
FROM public.profiles p
WHERE p.role = 'driver'
ON CONFLICT (driver_id) DO NOTHING;

-- 4. STAFF PERMISSIONS READ RPC
CREATE OR REPLACE FUNCTION public.get_my_driver_permissions()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
    v_active BOOLEAN;
    v_preset TEXT := 'standard_driver';
    v_updated_at TIMESTAMPTZ := NOW();
    v_perms JSONB;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        RETURN jsonb_build_object(
            'role', 'admin',
            'is_admin', true,
            'preset', 'admin_full',
            'updated_at', NOW(),
            'permissions', public._driver_preset_permissions('delegated_manager')
        );
    END IF;

    SELECT p.role, COALESCE(p.is_active, true)
    INTO v_role, v_active
    FROM public.profiles p
    WHERE p.id = v_uid;

    IF NOT COALESCE(v_active, false) OR v_role NOT IN ('admin', 'driver') THEN
        RAISE EXCEPTION 'Accès refusé : compte personnel actif requis.'
            USING ERRCODE = '42501';
    END IF;

    IF v_role = 'admin' THEN
        RETURN jsonb_build_object(
            'user_id', v_uid,
            'role', 'admin',
            'is_admin', true,
            'preset', 'admin_full',
            'updated_at', NOW(),
            'permissions', public._driver_preset_permissions('delegated_manager')
        );
    END IF;

    SELECT COALESCE(dp.preset, 'standard_driver'), COALESCE(dp.updated_at, NOW())
    INTO v_preset, v_updated_at
    FROM public.driver_permissions dp
    WHERE dp.driver_id = v_uid;

    v_perms := public._driver_effective_permissions_for(v_uid);

    RETURN jsonb_build_object(
        'user_id', v_uid,
        'role', 'driver',
        'is_admin', false,
        'preset', COALESCE(v_preset, 'standard_driver'),
        'updated_at', v_updated_at,
        'permissions', v_perms
    );
END;
$function$;

-- 5. ADMIN WORKSPACE & MUTATION RPCs
CREATE OR REPLACE FUNCTION public.get_admin_driver_permissions_workspace()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_drivers JSONB := '[]'::jsonb;
    v_audit_logs JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'driver_id', p.id,
            'name', COALESCE(NULLIF(BTRIM(p.name), ''), p.email, 'Vendeur'),
            'email', COALESCE(p.email, ''),
            'phone', COALESCE(p.phone, ''),
            'is_active', COALESCE(p.is_active, true),
            'preset', COALESCE(dp.preset, 'standard_driver'),
            'updated_at', dp.updated_at,
            'updated_by_name', COALESCE(NULLIF(BTRIM(adm.name), ''), adm.email),
            'permissions', public._driver_effective_permissions_for(p.id)
        )
        ORDER BY COALESCE(p.is_active, true) DESC, LOWER(COALESCE(p.name, p.email, '')) ASC
    ), '[]'::jsonb)
    INTO v_drivers
    FROM public.profiles p
    LEFT JOIN public.driver_permissions dp ON dp.driver_id = p.id
    LEFT JOIN public.profiles adm ON adm.id = dp.updated_by
    WHERE p.role = 'driver';

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', al.id,
            'driver_id', al.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(drv.name), ''), drv.email, 'Vendeur'),
            'changed_by', al.changed_by,
            'changed_by_name', COALESCE(NULLIF(BTRIM(adm.name), ''), adm.email, 'Système'),
            'old_preset', al.old_preset,
            'new_preset', al.new_preset,
            'old_permissions', al.old_permissions,
            'new_permissions', al.new_permissions,
            'reason', al.reason,
            'changed_at', al.changed_at
        )
        ORDER BY al.changed_at DESC
    ), '[]'::jsonb)
    INTO v_audit_logs
    FROM (
        SELECT *
        FROM public.driver_permission_audit_log
        ORDER BY changed_at DESC
        LIMIT 80
    ) al
    LEFT JOIN public.profiles drv ON drv.id = al.driver_id
    LEFT JOIN public.profiles adm ON adm.id = al.changed_by;

    RETURN jsonb_build_object(
        'defaults', public._default_driver_permissions(),
        'presets', jsonb_build_object(
            'standard_driver', public._driver_preset_permissions('standard_driver'),
            'field_delivery', public._driver_preset_permissions('field_delivery'),
            'counter_seller', public._driver_preset_permissions('counter_seller'),
            'delegated_manager', public._driver_preset_permissions('delegated_manager')
        ),
        'drivers', v_drivers,
        'audit_logs', v_audit_logs
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.upsert_driver_permissions(
    p_driver_id uuid,
    p_preset text DEFAULT 'custom'::text,
    p_permissions jsonb DEFAULT '{}'::jsonb,
    p_reason text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_admin_id UUID;
    v_target_role TEXT;
    v_preset TEXT := LOWER(COALESCE(NULLIF(BTRIM(p_preset), ''), 'custom'));
    v_allowed_keys TEXT[] := ARRAY[
        'sales.pos', 'sales.custom_discount', 'sales.devis', 'sales.view_admin_devis', 'sales.cancel_own',
        'orders.manage',
        'purchases.create', 'purchases.bon_commande', 'suppliers.manage',
        'returns.client_avoir', 'returns.supplier_avoir',
        'customers.manage', 'debts.collect_customer', 'debts.pay_supplier', 'debts.apply_discount',
        'products.view_buying_price',
        'cash.view_balance', 'cash.transfer', 'cash.manual_entry'
    ];
    v_bad_key TEXT;
    v_base JSONB := public._default_driver_permissions();
    v_old_preset TEXT;
    v_old_permissions JSONB;
    v_sanitized JSONB;
    v_now TIMESTAMPTZ := NOW();
    v_clean_reason TEXT := NULLIF(BTRIM(COALESCE(p_reason, '')), '');
BEGIN
    v_admin_id := public._require_admin_caller();

    IF p_driver_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant vendeur requis.';
    END IF;

    SELECT role INTO v_target_role
    FROM public.profiles
    WHERE id = p_driver_id;

    IF v_target_role IS NULL THEN
        RAISE EXCEPTION 'Profil vendeur introuvable (%).', p_driver_id;
    END IF;

    IF v_target_role IS DISTINCT FROM 'driver' THEN
        RAISE EXCEPTION 'Les permissions granulaires s''appliquent uniquement aux comptes vendeurs (rôle actuel : %).', v_target_role;
    END IF;

    IF v_preset NOT IN ('standard_driver', 'field_delivery', 'counter_seller', 'delegated_manager', 'custom') THEN
        v_preset := 'custom';
    END IF;

    IF p_permissions IS NULL OR jsonb_typeof(p_permissions) <> 'object' THEN
        RAISE EXCEPTION 'Format de permissions invalide (objet JSON attendu).';
    END IF;

    -- Validate all supplied keys belong strictly to the canonical whitelist
    SELECT k INTO v_bad_key
    FROM jsonb_object_keys(p_permissions) AS k
    WHERE NOT (k = ANY(v_allowed_keys))
    LIMIT 1;

    IF v_bad_key IS NOT NULL THEN
        RAISE EXCEPTION 'Clé de permission inconnue : %', v_bad_key;
    END IF;

    SELECT dp.preset, dp.permissions
    INTO v_old_preset, v_old_permissions
    FROM public.driver_permissions dp
    WHERE dp.driver_id = p_driver_id;

    IF v_old_permissions IS NULL THEN
        v_old_permissions := v_base;
    END IF;

    IF v_preset <> 'custom' AND p_permissions = '{}'::jsonb THEN
        v_sanitized := public._driver_preset_permissions(v_preset);
    ELSE
        v_sanitized := jsonb_build_object(
            'sales.pos', COALESCE((p_permissions->>'sales.pos')::boolean, (v_old_permissions->>'sales.pos')::boolean, (v_base->>'sales.pos')::boolean),
            'sales.custom_discount', COALESCE((p_permissions->>'sales.custom_discount')::boolean, (v_old_permissions->>'sales.custom_discount')::boolean, (v_base->>'sales.custom_discount')::boolean),
            'sales.devis', COALESCE((p_permissions->>'sales.devis')::boolean, (v_old_permissions->>'sales.devis')::boolean, (v_base->>'sales.devis')::boolean),
            'sales.view_admin_devis', COALESCE((p_permissions->>'sales.view_admin_devis')::boolean, (v_old_permissions->>'sales.view_admin_devis')::boolean, (v_base->>'sales.view_admin_devis')::boolean),
            'sales.cancel_own', COALESCE((p_permissions->>'sales.cancel_own')::boolean, (v_old_permissions->>'sales.cancel_own')::boolean, (v_base->>'sales.cancel_own')::boolean),
            'orders.manage', COALESCE((p_permissions->>'orders.manage')::boolean, (v_old_permissions->>'orders.manage')::boolean, (v_base->>'orders.manage')::boolean),
            'purchases.create', COALESCE((p_permissions->>'purchases.create')::boolean, (v_old_permissions->>'purchases.create')::boolean, (v_base->>'purchases.create')::boolean),
            'purchases.bon_commande', COALESCE((p_permissions->>'purchases.bon_commande')::boolean, (v_old_permissions->>'purchases.bon_commande')::boolean, (v_base->>'purchases.bon_commande')::boolean),
            'suppliers.manage', COALESCE((p_permissions->>'suppliers.manage')::boolean, (v_old_permissions->>'suppliers.manage')::boolean, (v_base->>'suppliers.manage')::boolean),
            'returns.client_avoir', COALESCE((p_permissions->>'returns.client_avoir')::boolean, (v_old_permissions->>'returns.client_avoir')::boolean, (v_base->>'returns.client_avoir')::boolean),
            'returns.supplier_avoir', COALESCE((p_permissions->>'returns.supplier_avoir')::boolean, (v_old_permissions->>'returns.supplier_avoir')::boolean, (v_base->>'returns.supplier_avoir')::boolean),
            'customers.manage', COALESCE((p_permissions->>'customers.manage')::boolean, (v_old_permissions->>'customers.manage')::boolean, (v_base->>'customers.manage')::boolean),
            'debts.collect_customer', COALESCE((p_permissions->>'debts.collect_customer')::boolean, (v_old_permissions->>'debts.collect_customer')::boolean, (v_base->>'debts.collect_customer')::boolean),
            'debts.pay_supplier', COALESCE((p_permissions->>'debts.pay_supplier')::boolean, (v_old_permissions->>'debts.pay_supplier')::boolean, (v_base->>'debts.pay_supplier')::boolean),
            'debts.apply_discount', COALESCE((p_permissions->>'debts.apply_discount')::boolean, (v_old_permissions->>'debts.apply_discount')::boolean, (v_base->>'debts.apply_discount')::boolean),
            'products.view_buying_price', COALESCE((p_permissions->>'products.view_buying_price')::boolean, (v_old_permissions->>'products.view_buying_price')::boolean, (v_base->>'products.view_buying_price')::boolean),
            'cash.view_balance', COALESCE((p_permissions->>'cash.view_balance')::boolean, (v_old_permissions->>'cash.view_balance')::boolean, (v_base->>'cash.view_balance')::boolean),
            'cash.transfer', COALESCE((p_permissions->>'cash.transfer')::boolean, (v_old_permissions->>'cash.transfer')::boolean, (v_base->>'cash.transfer')::boolean),
            'cash.manual_entry', COALESCE((p_permissions->>'cash.manual_entry')::boolean, (v_old_permissions->>'cash.manual_entry')::boolean, (v_base->>'cash.manual_entry')::boolean)
        );
    END IF;

    INSERT INTO public.driver_permissions (driver_id, preset, permissions, updated_by, updated_at)
    VALUES (p_driver_id, v_preset, v_sanitized, v_admin_id, v_now)
    ON CONFLICT (driver_id) DO UPDATE
    SET preset = EXCLUDED.preset,
        permissions = EXCLUDED.permissions,
        updated_by = EXCLUDED.updated_by,
        updated_at = EXCLUDED.updated_at;

    INSERT INTO public.driver_permission_audit_log (
        driver_id, changed_by, old_preset, new_preset, old_permissions, new_permissions, reason, changed_at
    )
    VALUES (
        p_driver_id,
        v_admin_id,
        v_old_preset,
        v_preset,
        v_old_permissions,
        v_sanitized,
        v_clean_reason,
        v_now
    );

    RETURN jsonb_build_object(
        'success', true,
        'driver_id', p_driver_id,
        'preset', v_preset,
        'updated_at', v_now,
        'permissions', v_sanitized
    );
END;
$function$;

-- 6. MASKED DELTA CATALOG RPC (DYNAMIC buying_price PER DRIVER)
CREATE OR REPLACE FUNCTION public.get_products_catalog_delta(
    p_since timestamptz DEFAULT NULL::timestamptz,
    p_include_inactive boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT := 'admin';
    v_active BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_server_ts TIMESTAMPTZ := NOW();
    v_items JSONB := '[]'::jsonb;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NOT NULL THEN
        SELECT p.role, COALESCE(p.is_active, true)
        INTO v_role, v_active
        FROM public.profiles p
        WHERE p.id = v_uid;

        IF NOT COALESCE(v_active, false) OR v_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.'
                USING ERRCODE = '42501';
        END IF;

        v_can_view_buying := (v_role = 'admin') OR public._driver_has_permission('products.view_buying_price');
    END IF;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', pr.id,
            'name', pr.name,
            'reference', pr.reference,
            'barcode', pr.barcode,
            'brand', pr.brand,
            'category_id', pr.category_id,
            'image_url', pr.image_url,
            'pieces_per_carton', COALESCE(pr.pieces_per_carton, 1),
            'buying_price', CASE WHEN v_can_view_buying THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE NULL END,
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true),
            'created_at', pr.created_at,
            'updated_at', pr.updated_at
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.id ASC
    ), '[]'::jsonb)
    INTO v_items
    FROM public.products pr
    WHERE (p_include_inactive OR COALESCE(pr.is_active, true) = true)
      AND (p_since IS NULL OR pr.updated_at > p_since);

    RETURN jsonb_build_object(
        'server_ts', v_server_ts,
        'can_view_buying_price', v_can_view_buying,
        'items', v_items
    );
END;
$function$;

-- 7. UPDATE get_pos_bootstrap() & get_purchase_bootstrap() WITH DYNAMIC PERMISSIONS + buying_price MASKING
CREATE OR REPLACE FUNCTION public.get_pos_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_caller_active BOOLEAN := true;
    v_is_admin BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_permissions JSONB;
    v_customers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role, COALESCE(is_active, true)
        INTO v_caller_role, v_caller_active
        FROM public.profiles
        WHERE id = v_caller;

        IF NOT COALESCE(v_caller_active, false) OR v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.'
                USING ERRCODE = '42501';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_can_view_buying := v_is_admin OR public._driver_has_permission('products.view_buying_price');
    END IF;

    v_permissions := public.get_my_driver_permissions();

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
        WHERE v_is_admin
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
            'buying_price', CASE WHEN v_can_view_buying THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE NULL END,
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
        'permissions', v_permissions,
        'customers', v_customers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_purchase_bootstrap()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_caller_active BOOLEAN := true;
    v_is_admin BOOLEAN := true;
    v_can_view_buying BOOLEAN := true;
    v_permissions JSONB;
    v_suppliers JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role, COALESCE(is_active, true)
        INTO v_caller_role, v_caller_active
        FROM public.profiles
        WHERE id = v_caller;

        IF NOT COALESCE(v_caller_active, false) OR v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.'
                USING ERRCODE = '42501';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_can_view_buying := v_is_admin OR public._driver_has_permission('products.view_buying_price');
    END IF;

    v_permissions := public.get_my_driver_permissions();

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
        WHERE v_is_admin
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
            'buying_price', CASE WHEN v_can_view_buying THEN ROUND(COALESCE(pr.buying_price, 0), 2) ELSE NULL END,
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
        'permissions', v_permissions,
        'suppliers', v_suppliers,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

-- 8. PRIVILEGE LOCKDOWN (REVOKE PUBLIC / anon ON ALL NEW & UPDATED FUNCTIONS)
REVOKE ALL ON FUNCTION public._default_driver_permissions() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._default_driver_permissions() TO service_role;

REVOKE ALL ON FUNCTION public._driver_preset_permissions(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._driver_preset_permissions(text) TO service_role;

REVOKE ALL ON FUNCTION public._driver_effective_permissions_for(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._driver_effective_permissions_for(uuid) TO service_role;

REVOKE ALL ON FUNCTION public._driver_has_permission(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._driver_has_permission(text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public._require_driver_permission(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._require_driver_permission(text) TO service_role;

REVOKE ALL ON FUNCTION public.get_my_driver_permissions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_driver_permissions() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_admin_driver_permissions_workspace() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_driver_permissions_workspace() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.upsert_driver_permissions(uuid, text, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_driver_permissions(uuid, text, jsonb, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_products_catalog_delta(timestamptz, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_products_catalog_delta(timestamptz, boolean) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_pos_bootstrap() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pos_bootstrap() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_purchase_bootstrap() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_bootstrap() TO authenticated, service_role;
