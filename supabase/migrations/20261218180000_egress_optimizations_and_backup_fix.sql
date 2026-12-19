-- Migration: Egress Optimizations (profiles.updated_at delta sync, slim workspace RPCs) & Excel Backup Snapshot Fix

-- 1. Ensure updated_at exists and auto-updates on profiles & products for incremental delta sync
ALTER TABLE public.profiles
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

UPDATE public.profiles
SET updated_at = COALESCE(created_at, NOW())
WHERE updated_at IS NULL;

ALTER TABLE public.products
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

UPDATE public.products
SET updated_at = COALESCE(created_at, NOW())
WHERE updated_at IS NULL;

CREATE OR REPLACE FUNCTION public.trg_set_row_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_profiles_set_updated_at ON public.profiles;
CREATE TRIGGER trg_profiles_set_updated_at
    BEFORE UPDATE ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_set_row_updated_at();

DROP TRIGGER IF EXISTS trg_products_set_updated_at ON public.products;
CREATE TRIGGER trg_products_set_updated_at
    BEFORE UPDATE ON public.products
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_set_row_updated_at();

CREATE INDEX IF NOT EXISTS idx_profiles_role_updated_at
    ON public.profiles (role, updated_at);

CREATE INDEX IF NOT EXISTS idx_products_updated_at
    ON public.products (updated_at);

-- 2. Fix get_admin_excel_backup_snapshot() ordering columns on inventory_consumptions & cash_register_audit_log
DROP FUNCTION IF EXISTS public.get_admin_excel_backup_snapshot();
CREATE OR REPLACE FUNCTION public.get_admin_excel_backup_snapshot()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
BEGIN
    v_uid := auth.uid();
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentification requise pour exporter une sauvegarde.';
    END IF;

    SELECT role INTO v_role
    FROM public.profiles
    WHERE id = v_uid;

    IF COALESCE(v_role, '') != 'admin' THEN
        RAISE EXCEPTION 'Accès refusé : seul un administrateur peut exporter la sauvegarde complète.';
    END IF;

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
            'wilayas', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.wilayas ORDER BY id) t), '[]'::jsonb),
            'communes', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.communes ORDER BY id) t), '[]'::jsonb)
        )
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_admin_excel_backup_snapshot() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_admin_excel_backup_snapshot() TO service_role;

-- 3. Add p_include_lookups flag to get_pre_orders_workspace & get_avoirs_workspace
DROP FUNCTION IF EXISTS public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer);
DROP FUNCTION IF EXISTS public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer, boolean);

CREATE OR REPLACE FUNCTION public.get_pre_orders_workspace(
    p_type text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50,
    p_include_lookups boolean DEFAULT true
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
    v_include_lookups BOOLEAN := COALESCE(p_include_lookups, true);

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

    IF v_include_lookups THEN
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
    END IF;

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

GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer, boolean) TO service_role;

DROP FUNCTION IF EXISTS public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer);
DROP FUNCTION IF EXISTS public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer, boolean);

CREATE OR REPLACE FUNCTION public.get_avoirs_workspace(
    p_type text DEFAULT 'avoir_client'::text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50,
    p_include_lookups boolean DEFAULT true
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
    v_include_lookups BOOLEAN := COALESCE(p_include_lookups, true);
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

    IF v_include_lookups THEN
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
    END IF;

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

GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer, boolean) TO service_role;

NOTIFY pgrst, 'reload schema';
