-- ============================================================================
-- Cross-Stack Parity & RLS Security for Factures Proforma (Clients)
-- & Bons de Commande (Fournisseurs) across Desktop ERP & Mobile Driver App
-- ============================================================================
-- Rules enforced:
-- 1. Strict Client ('devis' <-> 'customer') vs Supplier ('bon_commande' <-> 'supplier') isolation.
-- 2. Mobile Drivers can create, view, edit, delete (non-converted), and convert supplier 'bon_commande'.
-- 3. Mobile Drivers always see and manage their own customer 'devis'.
-- 4. Admin-created 'devis' are hidden from Drivers by default, unless explicitly granted by Admin
--    either globally (company_settings.drivers_can_view_admin_proformas) OR per document
--    (pre_orders.visible_to_drivers), enforced in PostgreSQL RLS and workspace/conversion RPCs.
-- 5. Cash movements by Drivers during conversion strictly target the Driver's own open register.
-- ============================================================================

ALTER TABLE public.company_settings
    ADD COLUMN IF NOT EXISTS drivers_can_view_admin_proformas BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE public.pre_orders
    ADD COLUMN IF NOT EXISTS visible_to_drivers BOOLEAN NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_pre_orders_type_created_by
    ON public.pre_orders (type, created_by);

-- ============================================================================
-- Helper: Authoritative RLS & RPC Visibility / Permission Check
-- ============================================================================
CREATE OR REPLACE FUNCTION public.can_user_access_pre_order(
    p_type text,
    p_created_by uuid,
    p_visible_to_drivers boolean DEFAULT false,
    p_action text DEFAULT 'SELECT'::text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
    v_action TEXT := UPPER(COALESCE(BTRIM(p_action), 'SELECT'));
    v_type TEXT := LOWER(COALESCE(BTRIM(p_type), ''));
    v_global_driver_view BOOLEAN := false;
    v_creator_is_admin BOOLEAN := false;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        RETURN false;
    END IF;

    SELECT role INTO v_role
    FROM public.profiles
    WHERE id = v_uid;

    IF v_role = 'admin' THEN
        RETURN true;
    END IF;

    IF v_role IS DISTINCT FROM 'driver' THEN
        RETURN false;
    END IF;

    -- Drivers can create, view, edit, and convert supplier Bons de Commande
    IF v_type = 'bon_commande' THEN
        IF v_action = 'INSERT' THEN
            RETURN (p_created_by IS NULL OR p_created_by = v_uid);
        END IF;
        RETURN true;
    END IF;

    -- Drivers always manage their own Factures Proforma ('devis')
    IF v_type = 'devis' THEN
        IF v_action = 'INSERT' THEN
            RETURN (p_created_by IS NULL OR p_created_by = v_uid);
        END IF;

        IF v_action IN ('UPDATE', 'DELETE') THEN
            RETURN (p_created_by = v_uid);
        END IF;

        -- SELECT: own devis OR explicitly shared Admin-created devis
        IF p_created_by = v_uid THEN
            RETURN true;
        END IF;

        IF p_created_by IS NULL THEN
            v_creator_is_admin := true;
        ELSE
            SELECT EXISTS (
                SELECT 1 FROM public.profiles cr
                WHERE cr.id = p_created_by AND cr.role = 'admin'
            ) INTO v_creator_is_admin;
        END IF;

        IF NOT v_creator_is_admin THEN
            RETURN false;
        END IF;

        IF COALESCE(p_visible_to_drivers, false) THEN
            RETURN true;
        END IF;

        SELECT EXISTS (
            SELECT 1 FROM public.company_settings cs
            WHERE COALESCE(cs.drivers_can_view_admin_proformas, false) = true
        ) INTO v_global_driver_view;

        RETURN v_global_driver_view;
    END IF;

    RETURN false;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.can_user_access_pre_order(text, uuid, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_user_access_pre_order(text, uuid, boolean, text) TO service_role;

-- ============================================================================
-- Tighten RLS Policies on pre_orders & pre_order_items
-- ============================================================================
DO $$
DECLARE
    v_pol RECORD;
BEGIN
    FOR v_pol IN
        SELECT policyname FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'pre_orders'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.pre_orders;', v_pol.policyname);
    END LOOP;

    FOR v_pol IN
        SELECT policyname FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'pre_order_items'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.pre_order_items;', v_pol.policyname);
    END LOOP;
END $$;

ALTER TABLE public.pre_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pre_order_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY "pre_orders_select_policy"
    ON public.pre_orders FOR SELECT
    TO authenticated
    USING (public.can_user_access_pre_order(type, created_by, visible_to_drivers, 'SELECT'));

CREATE POLICY "pre_orders_insert_policy"
    ON public.pre_orders FOR INSERT
    TO authenticated
    WITH CHECK (public.can_user_access_pre_order(type, created_by, visible_to_drivers, 'INSERT'));

CREATE POLICY "pre_orders_update_policy"
    ON public.pre_orders FOR UPDATE
    TO authenticated
    USING (public.can_user_access_pre_order(type, created_by, visible_to_drivers, 'UPDATE'))
    WITH CHECK (public.can_user_access_pre_order(type, created_by, visible_to_drivers, 'UPDATE'));

CREATE POLICY "pre_orders_delete_policy"
    ON public.pre_orders FOR DELETE
    TO authenticated
    USING (
        public.can_user_access_pre_order(type, created_by, visible_to_drivers, 'DELETE')
        AND status IS DISTINCT FROM 'Converti'
        AND converted_transaction_id IS NULL
    );

CREATE POLICY "pre_order_items_select_policy"
    ON public.pre_order_items FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.pre_orders po
            WHERE po.id = pre_order_items.pre_order_id
              AND public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'SELECT')
        )
    );

CREATE POLICY "pre_order_items_insert_policy"
    ON public.pre_order_items FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.pre_orders po
            WHERE po.id = pre_order_items.pre_order_id
              AND public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'UPDATE')
        )
    );

CREATE POLICY "pre_order_items_update_policy"
    ON public.pre_order_items FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.pre_orders po
            WHERE po.id = pre_order_items.pre_order_id
              AND public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'UPDATE')
        )
    );

CREATE POLICY "pre_order_items_delete_policy"
    ON public.pre_order_items FOR DELETE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.pre_orders po
            WHERE po.id = pre_order_items.pre_order_id
              AND public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'DELETE')
        )
    );

-- Ensure pre_orders_with_parties enforces caller RLS
DROP VIEW IF EXISTS public.pre_orders_with_parties;
CREATE VIEW public.pre_orders_with_parties
WITH (security_invoker = true) AS
SELECT
    po.*,
    COALESCE(p.name, s.name) AS party_name,
    COALESCE(p.phone, s.phone) AS party_phone
FROM public.pre_orders po
LEFT JOIN public.profiles p ON po.party_id = p.id AND po.party_type = 'customer'
LEFT JOIN public.profiles s ON po.party_id = s.id AND po.party_type = 'supplier';

-- ============================================================================
-- Admin Visibility Control & Status Transition RPCs
-- ============================================================================
CREATE OR REPLACE FUNCTION public.set_global_proforma_driver_visibility(p_enabled boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_settings_id UUID;
    v_val BOOLEAN := COALESCE(p_enabled, false);
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent modifier cette permission.';
        END IF;
    END IF;

    SELECT id INTO v_settings_id FROM public.company_settings ORDER BY updated_at DESC NULLS LAST LIMIT 1;
    IF v_settings_id IS NULL THEN
        INSERT INTO public.company_settings (company_name, drivers_can_view_admin_proformas, updated_at)
        VALUES ('Connect Store', v_val, NOW())
        RETURNING id INTO v_settings_id;
    ELSE
        UPDATE public.company_settings
        SET drivers_can_view_admin_proformas = v_val,
            updated_at = NOW()
        WHERE id = v_settings_id;
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'drivers_can_view_admin_proformas', v_val
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.set_global_proforma_driver_visibility(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_global_proforma_driver_visibility(boolean) TO service_role;

CREATE OR REPLACE FUNCTION public.set_pre_order_driver_visibility(
    p_pre_order_id uuid,
    p_visible boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_po RECORD;
    v_val BOOLEAN := COALESCE(p_visible, false);
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent modifier la visibilité livreur.';
        END IF;
    END IF;

    SELECT * INTO v_po FROM public.pre_orders WHERE id = p_pre_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Facture Proforma introuvable.';
    END IF;
    IF v_po.type IS DISTINCT FROM 'devis' THEN
        RAISE EXCEPTION 'Ce réglage s''applique uniquement aux Factures Proforma (Clients).';
    END IF;

    UPDATE public.pre_orders
    SET visible_to_drivers = v_val
    WHERE id = p_pre_order_id;

    INSERT INTO public.transaction_logs (
        pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_pre_order_id,
        v_caller,
        'VISIBILITY_CHANGED',
        v_po.status,
        v_po.status,
        CASE WHEN v_val THEN 'Partagée aux livreurs (Mobile)' ELSE 'Masquée aux livreurs (Admin seul)' END,
        jsonb_build_object('visible_to_drivers', v_val)
    );

    RETURN jsonb_build_object('success', true, 'id', p_pre_order_id, 'visible_to_drivers', v_val);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.set_pre_order_driver_visibility(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_pre_order_driver_visibility(uuid, boolean) TO service_role;

CREATE OR REPLACE FUNCTION public.update_pre_order_status_atomic(
    p_pre_order_id uuid,
    p_new_status text,
    p_reason text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_actor_id UUID;
    v_po RECORD;
    v_new_status TEXT := NULLIF(BTRIM(COALESCE(p_new_status, '')), '');
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF v_new_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé') THEN
        RAISE EXCEPTION 'Statut cible invalide : %.', COALESCE(v_new_status, 'NULL');
    END IF;

    SELECT * INTO v_po FROM public.pre_orders WHERE id = p_pre_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Document introuvable.';
    END IF;

    IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
        IF NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'UPDATE') THEN
            RAISE EXCEPTION 'Accès refusé : vous ne pouvez pas modifier le statut de ce document.';
        END IF;
    END IF;

    IF v_po.status = 'Converti' OR v_po.converted_transaction_id IS NOT NULL THEN
        RAISE EXCEPTION 'Un document déjà converti ne peut pas changer de statut directement.';
    END IF;

    UPDATE public.pre_orders
    SET status = v_new_status
    WHERE id = p_pre_order_id;

    INSERT INTO public.transaction_logs (
        pre_order_id, user_id, action_type, old_status, new_status, reason
    ) VALUES (
        p_pre_order_id,
        v_actor_id,
        'STATUS_CHANGED',
        v_po.status,
        v_new_status,
        COALESCE(NULLIF(BTRIM(COALESCE(p_reason, '')), ''), 'Changement de statut vers ' || v_new_status)
    );

    RETURN jsonb_build_object(
        'success', true,
        'id', p_pre_order_id,
        'old_status', v_po.status,
        'status', v_new_status
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.update_pre_order_status_atomic(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_pre_order_status_atomic(uuid, text, text) TO service_role;

-- ============================================================================
-- Update Workspace RPC: Allow Admin + Driver (enforcing Proforma visibility!)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_pre_orders_workspace(
    p_type text,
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
    v_global_driver_view BOOLEAN := false;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_tx_prefix TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_today_dz DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_status TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;

    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_parties JSONB := '[]'::jsonb;
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller;

        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    SELECT COALESCE(bool_or(COALESCE(drivers_can_view_admin_proformas, false)), false)
    INTO v_global_driver_view
    FROM public.company_settings;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type de document invalide : %. Attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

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
            po.valid_until,
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            COALESCE(po.visible_to_drivers, false) AS visible_to_drivers,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            COALESCE(cb.role, 'admin') AS created_by_role,
            (
                v_is_admin
                OR (po.type = 'bon_commande' AND po.status IS DISTINCT FROM 'Converti')
                OR (po.created_by = v_caller AND po.status IS DISTINCT FROM 'Converti')
            ) AS can_edit,
            (
                v_is_admin
                OR (po.type = 'bon_commande' AND po.status IS DISTINCT FROM 'Converti')
                OR (po.created_by = v_caller AND po.status IS DISTINCT FROM 'Converti')
            ) AS can_delete,
            CASE
                WHEN po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            ROUND(COALESCE(tx.amount_paid, 0), 2) AS converted_amount_paid,
            COALESCE(tx.is_cancelled, false) AS converted_is_cancelled,
            (
                po.valid_until IS NOT NULL
                AND (po.valid_until AT TIME ZONE 'Africa/Algiers')::DATE < v_today_dz
                AND po.status IN ('Brouillon', 'Envoyé', 'Confirmé')
            ) AS is_expired,
            COALESCE((
                SELECT COUNT(*)::INT
                FROM public.pre_order_items cnt_i
                WHERE cnt_i.pre_order_id = po.id
            ), 0) AS items_count
        FROM public.pre_orders po
        JOIN public.profiles p ON p.id = po.party_id AND p.role = v_expected_role
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        LEFT JOIN public.transactions tx ON tx.id = po.converted_transaction_id
        WHERE po.type = v_type
          AND po.party_type = v_expected_role
          AND (
              v_caller IS NULL
              OR v_is_admin
              OR public.can_user_access_pre_order(po.type, po.created_by, po.visible_to_drivers, 'SELECT')
          )
          AND (v_utc_start IS NULL OR po.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR po.created_at < v_utc_end)
          AND (p_party_id IS NULL OR po.party_id = p_party_id)
          AND (
              v_search IS NULL
              OR po.id::text ILIKE '%' || v_search || '%'
              OR (v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#' || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous'
           OR (v_status = 'Expirés' AND bf.is_expired)
           OR (v_status = 'En attente' AND bf.status IN ('Brouillon', 'Envoyé', 'Confirmé'))
           OR bf.status = v_status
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
                'open_count', COUNT(*) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')),
                'open_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')), 0), 2),
                'confirmed_count', COUNT(*) FILTER (WHERE status = 'Confirmé'),
                'confirmed_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Confirmé'), 0), 2),
                'converted_count', COUNT(*) FILTER (WHERE status = 'Converti'),
                'converted_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Converti'), 0), 2),
                'expired_count', COUNT(*) FILTER (WHERE is_expired),
                'cancelled_refused_count', COUNT(*) FILTER (WHERE status IN ('Refusé', 'Annulé')),
                'conversion_rate', CASE
                    WHEN COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')) > 0 THEN
                        ROUND(
                            (COUNT(*) FILTER (WHERE status = 'Converti')::NUMERIC * 100.0)
                            / COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')),
                            1
                        )
                    ELSE 0
                END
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
                    'valid_until', p.valid_until,
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'visible_to_drivers', p.visible_to_drivers,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'created_by_role', p.created_by_role,
                    'can_edit', p.can_edit,
                    'can_delete', p.can_delete,
                    'converted_doc_ref', p.converted_doc_ref,
                    'converted_amount_paid', p.converted_amount_paid,
                    'converted_is_cancelled', p.converted_is_cancelled,
                    'is_expired', p.is_expired,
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
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2)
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
            'commune_id', p.commune_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'contact_name', p.contact_name,
            'rc', p.rc,
            'nif', p.nif,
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
            'is_active', COALESCE(pr.is_active, true)
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
    ), '[]'::jsonb)
    INTO v_products
    FROM public.products pr
    LEFT JOIN public.categories c ON c.id = pr.category_id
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
      AND (v_caller IS NULL OR v_is_admin OR cr.driver_id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'drivers_can_view_admin_proformas', v_global_driver_view,
        'items', v_items,
        'parties', v_parties,
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer) TO service_role;

-- ============================================================================
-- Update save_pre_order_atomic: enforce driver ownership + optional visible_to_drivers
-- ============================================================================
DROP FUNCTION IF EXISTS public.save_pre_order_atomic(uuid, text, uuid, numeric, date, text, jsonb, text);

CREATE OR REPLACE FUNCTION public.save_pre_order_atomic(
    p_pre_order_id uuid DEFAULT NULL::uuid,
    p_type text DEFAULT 'devis'::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_discount numeric DEFAULT 0,
    p_valid_until date DEFAULT NULL::date,
    p_notes text DEFAULT NULL::text,
    p_items jsonb DEFAULT '[]'::jsonb,
    p_status text DEFAULT NULL::text,
    p_visible_to_drivers boolean DEFAULT NULL::boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;

    v_party RECORD;
    v_existing RECORD;
    v_doc_id UUID;
    v_old_status TEXT := 'NEW';
    v_final_status TEXT;
    v_valid_ts TIMESTAMPTZ := NULL;
    v_notes TEXT;
    v_visible_flag BOOLEAN := false;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_action TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type invalide (%) : attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Veuillez sélectionner un %.', CASE WHEN v_type = 'devis' THEN 'client' ELSE 'fournisseur' END;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le document doit contenir au moins un article.';
    END IF;

    -- Lock and verify target party role strictly matches module
    SELECT id, name, role
    INTO v_party
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tiers introuvable.';
    END IF;
    IF v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : le profil "%" (%) ne correspond pas à ce module (% requis).',
            COALESCE(v_party.name, ''), v_party.role, v_expected_role;
    END IF;

    -- Pre-validate lines and compute totals
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Ligne invalide : product_id manquant.';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être un entier positif.';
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
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    IF p_valid_until IS NOT NULL THEN
        v_valid_ts := (p_valid_until::TIMESTAMP AT TIME ZONE 'Africa/Algiers');
    END IF;

    IF p_pre_order_id IS NOT NULL THEN
        SELECT * INTO v_existing
        FROM public.pre_orders
        WHERE id = p_pre_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Document introuvable pour mise à jour.';
        END IF;
        IF v_existing.type IS DISTINCT FROM v_type THEN
            RAISE EXCEPTION 'Isolation métier : impossible de modifier un document "%" depuis ce module "%".', v_existing.type, v_type;
        END IF;
        IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
            IF NOT public.can_user_access_pre_order(v_existing.type, v_existing.created_by, v_existing.visible_to_drivers, 'UPDATE') THEN
                RAISE EXCEPTION 'Accès refusé : vous ne pouvez pas modifier une Facture Proforma créée par un administrateur ou un autre livreur.';
            END IF;
        END IF;
        IF v_existing.status = 'Converti' OR v_existing.converted_transaction_id IS NOT NULL THEN
            RAISE EXCEPTION 'Un document déjà converti ne peut pas être modifié directement. Utilisez Retour en Brouillon.';
        END IF;

        v_old_status := COALESCE(v_existing.status, 'Brouillon');
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), v_existing.status, 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé') THEN
            RAISE EXCEPTION 'Statut non autorisé lors de l''édition : %.', v_final_status;
        END IF;

        v_visible_flag := CASE
            WHEN v_type = 'devis' AND v_caller_role = 'admin' THEN COALESCE(p_visible_to_drivers, v_existing.visible_to_drivers, false)
            ELSE COALESCE(v_existing.visible_to_drivers, false)
        END;

        UPDATE public.pre_orders
        SET party_id = p_party_id,
            party_type = v_expected_role,
            status = v_final_status,
            total_amount = v_net_total,
            discount = v_discount,
            notes = v_notes,
            valid_until = v_valid_ts,
            visible_to_drivers = v_visible_flag
        WHERE id = p_pre_order_id;

        DELETE FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id;

        v_doc_id := p_pre_order_id;
        v_action := 'UPDATED';
    ELSE
        v_doc_id := gen_random_uuid();
        v_old_status := 'NEW';
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé') THEN
            v_final_status := 'Brouillon';
        END IF;

        v_visible_flag := CASE
            WHEN v_type = 'devis' AND v_caller_role = 'admin' THEN COALESCE(p_visible_to_drivers, false)
            ELSE false
        END;

        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status,
            total_amount, discount, notes, valid_until, visible_to_drivers,
            created_at, created_by
        ) VALUES (
            v_doc_id, v_type, p_party_id, v_expected_role, v_final_status,
            v_net_total, v_discount, v_notes, v_valid_ts, v_visible_flag,
            NOW(), v_actor_id
        );

        v_action := 'CREATED';
    END IF;

    -- Re-insert authoritative product line items
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_prod_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.pre_order_items (
            id, pre_order_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price
        ) VALUES (
            gen_random_uuid(),
            v_doc_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total
        );
    END LOOP;

    INSERT INTO public.transaction_logs (
        pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_doc_id,
        v_actor_id,
        v_action,
        v_old_status,
        v_final_status,
        'Enregistrement document ' || v_type,
        jsonb_build_object(
            'total_amount', v_net_total,
            'discount', v_discount,
            'items_count', jsonb_array_length(p_items),
            'visible_to_drivers', v_visible_flag
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'id', v_doc_id,
        'doc_ref', v_prefix || UPPER(LEFT(REPLACE(v_doc_id::text, '-', ''), 8)),
        'type', v_type,
        'status', v_final_status,
        'total_amount', v_net_total,
        'discount', v_discount,
        'visible_to_drivers', v_visible_flag
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.save_pre_order_atomic(uuid, text, uuid, numeric, date, text, jsonb, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_pre_order_atomic(uuid, text, uuid, numeric, date, text, jsonb, text, boolean) TO service_role;

-- ============================================================================
-- Update convert_pre_order_atomic: enforce visibility & driver cashbox ownership
-- ============================================================================
CREATE OR REPLACE FUNCTION public.convert_pre_order_atomic(
    p_pre_order_id uuid,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_allow_refused_or_cancelled boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;

    v_po RECORD;
    v_party RECORD;
    v_expected_role TEXT;
    v_tx_category TEXT;
    v_doc_prefix TEXT;
    v_tx_prefix TEXT;
    v_tx_id UUID := gen_random_uuid();

    v_item RECORD;
    v_prod RECORD;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_method TEXT;
    v_final_notes TEXT;

    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_debt_after NUMERIC(15,2);

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_reg_driver UUID;
    v_items_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF p_pre_order_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant document requis.';
    END IF;

    -- Lock pre_order row first to prevent double conversion
    SELECT * INTO v_po
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Document introuvable.';
    END IF;

    IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
        IF NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'SELECT') THEN
            RAISE EXCEPTION 'Accès refusé : vous n''êtes pas autorisé à convertir ce document.';
        END IF;
    END IF;

    IF v_po.type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Ce module ne convertit que des Factures Proforma ou Bons de Commande (reçu: %).', v_po.type;
    END IF;

    IF v_po.status = 'Converti' OR v_po.converted_transaction_id IS NOT NULL THEN
        RAISE EXCEPTION 'Ce document a déjà été converti.';
    END IF;

    IF v_po.status IN ('Refusé', 'Annulé') AND NOT COALESCE(p_allow_refused_or_cancelled, false) THEN
        RAISE EXCEPTION 'Document au statut "%" : confirmation explicite requise avant conversion.', v_po.status;
    END IF;

    v_expected_role := CASE WHEN v_po.type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_tx_category := CASE WHEN v_po.type = 'devis' THEN 'sale' ELSE 'purchase' END;
    v_doc_prefix := CASE WHEN v_po.type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_po.type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

    -- Lock party row (Global Lock Hierarchy: profiles -> products -> cash_registers)
    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party
    FROM public.profiles
    WHERE id = v_po.party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;

    -- Lock referenced products in deterministic UUID order & calculate authoritative subtotal
    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT poi.product_id
        FROM public.pre_order_items poi
        WHERE poi.pre_order_id = p_pre_order_id
          AND poi.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        v_items_count := v_items_count + 1;
        IF v_item.product_id IS NULL THEN
            RAISE EXCEPTION 'Ligne "%" sans produit lié : impossible de convertir.', COALESCE(v_item.product_name, '');
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'Quantité invalide pour "%".', COALESCE(v_item.product_name, '');
        END IF;

        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    IF v_items_count = 0 THEN
        RAISE EXCEPTION 'Impossible de convertir un document vide (aucun article).';
    END IF;

    v_discount := ROUND(GREATEST(0, LEAST(COALESCE(v_po.discount, 0), v_subtotal)), 2);
    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);

    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    v_debt_before := v_party.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;
    v_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);

    v_method := CASE
        WHEN v_paid <= 0 THEN COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Non spécifié')
        ELSE COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces')
    END;

    -- Lock target open cash register if cash movement is required
    IF v_paid > 0 AND v_method IN ('Espèces', 'cash') THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2), driver_id
            INTO v_reg_closed, v_reg_status, v_reg_balance, v_reg_driver
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_driver IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut encaisser ou décaisser que sur sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            IF v_caller_role = 'driver' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse livreur ouverte trouvée. Veuillez ouvrir votre caisse pour régler/encaisser en espèces (ou saisissez 0 DA pour un règlement à crédit).';
                END IF;
            ELSE
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse Admin ouverte trouvée pour régler/encaisser en espèces.';
                END IF;
            END IF;
        END IF;

        IF v_tx_category = 'purchase' AND COALESCE(v_reg_balance, 0) < v_paid THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Montant demandé : % DA).', v_reg_balance, v_paid;
        END IF;
    END IF;

    v_final_notes := CONCAT_WS(
        E'\n',
        'Converti depuis ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        NULLIF(BTRIM(COALESCE(p_notes, '')), ''),
        NULLIF(BTRIM(COALESCE(v_po.notes, '')), '')
    );

    -- Insert transaction header (preserving discount, source, driver_id)
    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, v_tx_category, v_po.party_id, v_expected_role,
        v_net_total, v_paid, v_debt_before, v_debt_after,
        v_actor_id, v_actor_id, v_po.type, v_final_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    -- Insert transaction line items (triggers FIFO sale or FIFO purchase)
    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_item.product_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_item.product_id;
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod.id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        );
    END LOOP;

    UPDATE public.pre_orders
    SET status = 'Converti',
        converted_transaction_id = v_tx_id,
        total_amount = v_net_total,
        discount = v_discount
    WHERE id = p_pre_order_id;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_tx_id,
        p_pre_order_id,
        v_actor_id,
        CASE WHEN v_po.type = 'devis' THEN 'CONVERTED_TO_SALE' ELSE 'CONVERTED_TO_PURCHASE' END,
        v_po.status,
        'Converti',
        'Conversion atomique ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        jsonb_build_object(
            'tx_category', v_tx_category,
            'total_amount', v_net_total,
            'discount', v_discount,
            'amount_paid', v_paid,
            'payment_method', v_method,
            'register_id', v_cash_register_id
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_prefix || UPPER(LEFT(REPLACE(p_pre_order_id::text, '-', ''), 8)),
        'tx_doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(v_tx_id::text, '-', ''), 8)),
        'category', v_tx_category,
        'total_amount', v_net_total,
        'discount', v_discount,
        'amount_paid', v_paid,
        'debt_before', v_debt_before,
        'debt_after', v_debt_after
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) TO service_role;
