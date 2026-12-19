-- ============================================================================
-- Migration: Phase 4 (P3) — Executive Admin Workspaces & Directory Hardening
-- Includes:
--   1. public.profiles.is_active column + protection trigger + active role check
--   2. public.get_admin_audit_and_health_workspace(...) [Admin-only]
--   3. public.get_admin_directory_workspace(...)         [Admin-only]
--   4. public.admin_update_staff_member(...)             [Admin-only]
--   5. public.admin_upsert_party_profile(...)            [Admin-only]
-- ============================================================================

ALTER TABLE public.profiles
    ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT true;

-- Enforce is_active inside role helpers & _require_admin_caller
CREATE OR REPLACE FUNCTION public._caller_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
    SELECT role
    FROM public.profiles
    WHERE id = (SELECT auth.uid())
      AND COALESCE(is_active, true) = true;
$function$;

CREATE OR REPLACE FUNCTION public._require_admin_caller()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
    v_active BOOLEAN;
BEGIN
    v_uid := (SELECT auth.uid());
    IF v_uid IS NULL THEN
        -- Allows privileged migrations / SQL editor / service_role execution
        RETURN NULL;
    END IF;

    SELECT role, COALESCE(is_active, true)
    INTO v_role, v_active
    FROM public.profiles
    WHERE id = v_uid;

    IF NOT COALESCE(v_active, false) OR COALESCE(v_role, '') != 'admin' THEN
        RAISE EXCEPTION 'Accès refusé : compte inactif ou droits administrateur requis.';
    END IF;

    RETURN v_uid;
END;
$function$;

-- Also guard profiles.is_active against non-admin direct PostgREST edits
CREATE OR REPLACE FUNCTION public.trg_protect_profiles_sensitive_cols_fn()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
BEGIN
    IF current_user IN ('authenticated', 'anon') THEN
        IF TG_OP = 'INSERT' THEN
            IF NOT public._is_admin_caller() THEN
                IF NOT public._is_staff_caller() OR COALESCE(NEW.role, 'customer') NOT IN ('customer', 'supplier') THEN
                    NEW.role := 'customer';
                END IF;
                NEW.total_debt := 0;
                NEW.is_active := true;
            END IF;
        ELSIF TG_OP = 'UPDATE' THEN
            IF NOT public._is_admin_caller() THEN
                IF NEW.role IS DISTINCT FROM OLD.role THEN
                    RAISE EXCEPTION 'Accès refusé : modification du rôle interdite.';
                END IF;
                IF NEW.total_debt IS DISTINCT FROM OLD.total_debt THEN
                    RAISE EXCEPTION 'Accès refusé : modification directe du solde interdite.';
                END IF;
                IF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
                    RAISE EXCEPTION 'Accès refusé : modification du statut actif interdite.';
                END IF;
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

-- ============================================================================
-- 2. RPC: get_admin_audit_and_health_workspace
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_admin_audit_and_health_workspace(
    p_source TEXT DEFAULT 'all',
    p_action TEXT DEFAULT NULL,
    p_operator_id UUID DEFAULT NULL,
    p_start_date DATE DEFAULT NULL,
    p_end_date DATE DEFAULT NULL,
    p_search TEXT DEFAULT NULL,
    p_page INT DEFAULT 1,
    p_page_size INT DEFAULT 25
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_source TEXT := LOWER(COALESCE(BTRIM(p_source), 'all'));
    v_action TEXT := NULLIF(BTRIM(COALESCE(p_action, '')), '');
    v_search_raw TEXT := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_search_esc TEXT := NULL;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_page INT := GREATEST(1, COALESCE(p_page, 1));
    v_page_size INT := LEAST(100, GREATEST(5, COALESCE(p_page_size, 25)));
    v_offset INT;

    v_latest_completed RECORD;
    v_latest_job RECORD;
    v_total_backups_30d BIGINT := 0;
    v_failed_jobs_30d BIGINT := 0;
    v_recent_jobs JSONB := '[]'::jsonb;
    v_age_hours NUMERIC := NULL;
    v_health_status TEXT := 'critical';
    v_health_message TEXT := 'Aucune sauvegarde terminée détectée';

    v_tx_events_count BIGINT := 0;
    v_cash_events_count BIGINT := 0;
    v_total_count BIGINT := 0;
    v_logs JSONB := '[]'::jsonb;
    v_operators JSONB := '[]'::jsonb;
    v_action_types JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    IF v_source NOT IN ('all', 'transactions', 'cash_registers') THEN
        v_source := 'all';
    END IF;

    v_offset := (v_page - 1) * v_page_size;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    IF v_search_raw IS NOT NULL THEN
        v_search_esc := '%' || REPLACE(REPLACE(REPLACE(v_search_raw, '\', '\\'), '%', '\%'), '_', '\_') || '%';
    END IF;

    -- Backup Health Monitor
    SELECT id, action, status, backup_filename, created_at, completed_at, details
    INTO v_latest_completed
    FROM public.backup_jobs
    WHERE action = 'backup' AND status = 'completed'
    ORDER BY COALESCE(completed_at, created_at) DESC
    LIMIT 1;

    SELECT id, action, status, backup_filename, error_message, requested_by_name, created_at, completed_at
    INTO v_latest_job
    FROM public.backup_jobs
    ORDER BY created_at DESC
    LIMIT 1;

    SELECT
        COUNT(*) FILTER (WHERE action = 'backup' AND status = 'completed'),
        COUNT(*) FILTER (WHERE status = 'failed')
    INTO v_total_backups_30d, v_failed_jobs_30d
    FROM public.backup_jobs
    WHERE created_at >= (NOW() - INTERVAL '30 days');

    IF v_latest_completed.id IS NOT NULL THEN
        v_age_hours := ROUND(
            (EXTRACT(EPOCH FROM (NOW() - COALESCE(v_latest_completed.completed_at, v_latest_completed.created_at))) / 3600.0)::numeric,
            1
        );
    END IF;

    IF v_latest_job.id IS NOT NULL AND v_latest_job.status = 'failed' THEN
        v_health_status := 'critical';
        v_health_message := 'Échec sur le dernier job de sauvegarde/restauration';
    ELSIF v_latest_completed.id IS NULL THEN
        v_health_status := 'critical';
        v_health_message := 'Aucune sauvegarde réussie enregistrée';
    ELSIF v_age_hours > 72 THEN
        v_health_status := 'critical';
        v_health_message := 'Dernière sauvegarde ancienne (> 72h)';
    ELSIF v_age_hours > 36 THEN
        v_health_status := 'warning';
        v_health_message := 'Dernière sauvegarde > 36h — vérification recommandée';
    ELSIF v_latest_job.id IS NOT NULL
      AND v_latest_job.status IN ('queued', 'running')
      AND v_latest_job.created_at < (NOW() - INTERVAL '20 minutes') THEN
        v_health_status := 'warning';
        v_health_message := 'Un job semble bloqué en attente / exécution';
    ELSE
        v_health_status := 'healthy';
        v_health_message := 'Système de sauvegarde opérationnel et à jour';
    END IF;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', bj.id,
            'action', bj.action,
            'status', bj.status,
            'backup_filename', bj.backup_filename,
            'pre_restore_filename', bj.pre_restore_filename,
            'requested_by_name', COALESCE(NULLIF(BTRIM(bj.requested_by_name), ''), 'Système'),
            'error_message', bj.error_message,
            'details', bj.details,
            'created_at', bj.created_at,
            'completed_at', bj.completed_at
        )
        ORDER BY bj.created_at DESC
    ), '[]'::jsonb)
    INTO v_recent_jobs
    FROM (
        SELECT * FROM public.backup_jobs
        ORDER BY created_at DESC
        LIMIT 10
    ) bj;

    -- Unified audit stream
    WITH unified AS (
        SELECT
            tl.id,
            'transactions'::TEXT AS source,
            CASE
                WHEN tl.transaction_id IS NOT NULL THEN 'transaction'
                WHEN tl.pre_order_id IS NOT NULL THEN 'pre_order'
                ELSE 'system'
            END AS entity_type,
            COALESCE(tl.transaction_id, tl.pre_order_id) AS entity_id,
            CASE
                WHEN tl.transaction_id IS NOT NULL THEN
                    CASE COALESCE(t.category, '')
                        WHEN 'sale' THEN '#FAC-'
                        WHEN 'purchase' THEN '#ACH-'
                        WHEN 'sale_return' THEN '#AVR-'
                        WHEN 'purchase_return' THEN '#AVF-'
                        WHEN 'customer_payment' THEN '#PAI-'
                        WHEN 'supplier_payment' THEN '#PAF-'
                        WHEN 'income' THEN CASE WHEN t.source = 'inventory' THEN '#AJU-' ELSE '#REC-' END
                        WHEN 'expense' THEN CASE WHEN t.source = 'inventory' THEN '#AJU-' ELSE '#DEP-' END
                        ELSE '#TX-'
                    END || UPPER(LEFT(REPLACE(tl.transaction_id::text, '-', ''), 8))
                WHEN tl.pre_order_id IS NOT NULL THEN
                    CASE COALESCE(po.type, '')
                        WHEN 'devis' THEN '#PRO-'
                        WHEN 'bon_commande' THEN '#BC-'
                        WHEN 'avoir_client' THEN '#AVR-'
                        WHEN 'avoir_fournisseur' THEN '#AVF-'
                        ELSE '#DOC-'
                    END || UPPER(LEFT(REPLACE(tl.pre_order_id::text, '-', ''), 8))
                ELSE '#SYS'
            END AS doc_ref,
            tl.action_type,
            tl.user_id AS operator_id,
            COALESCE(NULLIF(BTRIM(op.name), ''), 'Système') AS operator_name,
            tl.old_status,
            tl.new_status,
            NULLIF(BTRIM(COALESCE(tl.reason, '')), '') AS reason,
            COALESCE(tl.metadata, '{}'::jsonb) AS metadata,
            tl.created_at AS occurred_at
        FROM public.transaction_logs tl
        LEFT JOIN public.transactions t ON t.id = tl.transaction_id
        LEFT JOIN public.pre_orders po ON po.id = tl.pre_order_id
        LEFT JOIN public.profiles op ON op.id = tl.user_id

        UNION ALL

        SELECT
            cl.id,
            'cash_registers'::TEXT AS source,
            'cash_register'::TEXT AS entity_type,
            cl.cash_register_id AS entity_id,
            '#CAI-' || UPPER(LEFT(REPLACE(cl.cash_register_id::text, '-', ''), 8)) AS doc_ref,
            cl.action_type::TEXT AS action_type,
            cl.performed_by AS operator_id,
            COALESCE(NULLIF(BTRIM(op.name), ''), 'Système') AS operator_name,
            NULL::TEXT AS old_status,
            NULL::TEXT AS new_status,
            NULLIF(BTRIM(COALESCE(cl.reason, '')), '') AS reason,
            COALESCE(cl.metadata, '{}'::jsonb) AS metadata,
            cl.performed_at AS occurred_at
        FROM public.cash_register_audit_log cl
        LEFT JOIN public.profiles op ON op.id = cl.performed_by
    ),
    filtered AS (
        SELECT *
        FROM unified u
        WHERE (v_source = 'all' OR u.source = v_source)
          AND (v_action IS NULL OR u.action_type = v_action)
          AND (p_operator_id IS NULL OR u.operator_id = p_operator_id)
          AND (v_utc_start IS NULL OR u.occurred_at >= v_utc_start)
          AND (v_utc_end IS NULL OR u.occurred_at < v_utc_end)
          AND (
              v_search_esc IS NULL
              OR u.doc_ref ILIKE v_search_esc ESCAPE '\'
              OR u.action_type ILIKE v_search_esc ESCAPE '\'
              OR COALESCE(u.reason, '') ILIKE v_search_esc ESCAPE '\'
              OR u.operator_name ILIKE v_search_esc ESCAPE '\'
              OR u.metadata::text ILIKE v_search_esc ESCAPE '\'
          )
    )
    SELECT
        COUNT(*),
        COUNT(*) FILTER (WHERE source = 'transactions'),
        COUNT(*) FILTER (WHERE source = 'cash_registers')
    INTO v_total_count, v_tx_events_count, v_cash_events_count
    FROM filtered;

    WITH unified AS (
        SELECT
            tl.id,
            'transactions'::TEXT AS source,
            CASE
                WHEN tl.transaction_id IS NOT NULL THEN 'transaction'
                WHEN tl.pre_order_id IS NOT NULL THEN 'pre_order'
                ELSE 'system'
            END AS entity_type,
            COALESCE(tl.transaction_id, tl.pre_order_id) AS entity_id,
            CASE
                WHEN tl.transaction_id IS NOT NULL THEN
                    CASE COALESCE(t.category, '')
                        WHEN 'sale' THEN '#FAC-'
                        WHEN 'purchase' THEN '#ACH-'
                        WHEN 'sale_return' THEN '#AVR-'
                        WHEN 'purchase_return' THEN '#AVF-'
                        WHEN 'customer_payment' THEN '#PAI-'
                        WHEN 'supplier_payment' THEN '#PAF-'
                        WHEN 'income' THEN CASE WHEN t.source = 'inventory' THEN '#AJU-' ELSE '#REC-' END
                        WHEN 'expense' THEN CASE WHEN t.source = 'inventory' THEN '#AJU-' ELSE '#DEP-' END
                        ELSE '#TX-'
                    END || UPPER(LEFT(REPLACE(tl.transaction_id::text, '-', ''), 8))
                WHEN tl.pre_order_id IS NOT NULL THEN
                    CASE COALESCE(po.type, '')
                        WHEN 'devis' THEN '#PRO-'
                        WHEN 'bon_commande' THEN '#BC-'
                        WHEN 'avoir_client' THEN '#AVR-'
                        WHEN 'avoir_fournisseur' THEN '#AVF-'
                        ELSE '#DOC-'
                    END || UPPER(LEFT(REPLACE(tl.pre_order_id::text, '-', ''), 8))
                ELSE '#SYS'
            END AS doc_ref,
            tl.action_type,
            tl.user_id AS operator_id,
            COALESCE(NULLIF(BTRIM(op.name), ''), 'Système') AS operator_name,
            tl.old_status,
            tl.new_status,
            NULLIF(BTRIM(COALESCE(tl.reason, '')), '') AS reason,
            COALESCE(tl.metadata, '{}'::jsonb) AS metadata,
            tl.created_at AS occurred_at
        FROM public.transaction_logs tl
        LEFT JOIN public.transactions t ON t.id = tl.transaction_id
        LEFT JOIN public.pre_orders po ON po.id = tl.pre_order_id
        LEFT JOIN public.profiles op ON op.id = tl.user_id

        UNION ALL

        SELECT
            cl.id,
            'cash_registers'::TEXT AS source,
            'cash_register'::TEXT AS entity_type,
            cl.cash_register_id AS entity_id,
            '#CAI-' || UPPER(LEFT(REPLACE(cl.cash_register_id::text, '-', ''), 8)) AS doc_ref,
            cl.action_type::TEXT AS action_type,
            cl.performed_by AS operator_id,
            COALESCE(NULLIF(BTRIM(op.name), ''), 'Système') AS operator_name,
            NULL::TEXT AS old_status,
            NULL::TEXT AS new_status,
            NULLIF(BTRIM(COALESCE(cl.reason, '')), '') AS reason,
            COALESCE(cl.metadata, '{}'::jsonb) AS metadata,
            cl.performed_at AS occurred_at
        FROM public.cash_register_audit_log cl
        LEFT JOIN public.profiles op ON op.id = cl.performed_by
    ),
    paged AS (
        SELECT *
        FROM unified u
        WHERE (v_source = 'all' OR u.source = v_source)
          AND (v_action IS NULL OR u.action_type = v_action)
          AND (p_operator_id IS NULL OR u.operator_id = p_operator_id)
          AND (v_utc_start IS NULL OR u.occurred_at >= v_utc_start)
          AND (v_utc_end IS NULL OR u.occurred_at < v_utc_end)
          AND (
              v_search_esc IS NULL
              OR u.doc_ref ILIKE v_search_esc ESCAPE '\'
              OR u.action_type ILIKE v_search_esc ESCAPE '\'
              OR COALESCE(u.reason, '') ILIKE v_search_esc ESCAPE '\'
              OR u.operator_name ILIKE v_search_esc ESCAPE '\'
              OR u.metadata::text ILIKE v_search_esc ESCAPE '\'
          )
        ORDER BY u.occurred_at DESC, u.id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'source', p.source,
            'entity_type', p.entity_type,
            'entity_id', p.entity_id,
            'doc_ref', p.doc_ref,
            'action_type', p.action_type,
            'operator_id', p.operator_id,
            'operator_name', p.operator_name,
            'old_status', p.old_status,
            'new_status', p.new_status,
            'reason', p.reason,
            'metadata', p.metadata,
            'occurred_at', p.occurred_at
        )
        ORDER BY p.occurred_at DESC, p.id DESC
    ), '[]'::jsonb)
    INTO v_logs
    FROM paged p;

    -- Operators & action types metadata for filters
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', op.id, 'name', op.name, 'role', op.role)
        ORDER BY op.name
    ), '[]'::jsonb)
    INTO v_operators
    FROM (
        SELECT DISTINCT p.id, BTRIM(p.name) AS name, p.role
        FROM public.profiles p
        WHERE p.id IN (
            SELECT user_id FROM public.transaction_logs
            UNION
            SELECT performed_by FROM public.cash_register_audit_log
        )
    ) op;

    SELECT COALESCE(jsonb_agg(act ORDER BY act), '[]'::jsonb)
    INTO v_action_types
    FROM (
        SELECT DISTINCT action_type::TEXT AS act FROM public.transaction_logs
        UNION
        SELECT DISTINCT action_type::TEXT AS act FROM public.cash_register_audit_log
    ) actions;

    RETURN jsonb_build_object(
        'backup_health', jsonb_build_object(
            'health_status', v_health_status,
            'health_message', v_health_message,
            'age_hours', v_age_hours,
            'total_backups_30d', v_total_backups_30d,
            'failed_jobs_30d', v_failed_jobs_30d,
            'latest_completed', CASE
                WHEN v_latest_completed.id IS NULL THEN NULL
                ELSE jsonb_build_object(
                    'id', v_latest_completed.id,
                    'backup_filename', v_latest_completed.backup_filename,
                    'created_at', v_latest_completed.created_at,
                    'completed_at', v_latest_completed.completed_at,
                    'details', v_latest_completed.details
                )
            END,
            'latest_job', CASE
                WHEN v_latest_job.id IS NULL THEN NULL
                ELSE jsonb_build_object(
                    'id', v_latest_job.id,
                    'action', v_latest_job.action,
                    'status', v_latest_job.status,
                    'backup_filename', v_latest_job.backup_filename,
                    'error_message', v_latest_job.error_message,
                    'requested_by_name', v_latest_job.requested_by_name,
                    'created_at', v_latest_job.created_at,
                    'completed_at', v_latest_job.completed_at
                )
            END,
            'recent_jobs', v_recent_jobs
        ),
        'audit_summary', jsonb_build_object(
            'total_events', v_total_count,
            'tx_events_count', v_tx_events_count,
            'cash_events_count', v_cash_events_count,
            'operators', v_operators,
            'action_types', v_action_types
        ),
        'logs', v_logs,
        'total_count', v_total_count,
        'page', v_page,
        'page_size', v_page_size,
        'has_more', (v_offset + v_page_size) < v_total_count
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_admin_audit_and_health_workspace(TEXT, TEXT, UUID, DATE, DATE, TEXT, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_audit_and_health_workspace(TEXT, TEXT, UUID, DATE, DATE, TEXT, INT, INT) TO authenticated, service_role;

-- ============================================================================
-- 3. RPC: get_admin_directory_workspace
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_admin_directory_workspace(
    p_tab TEXT DEFAULT 'staff',
    p_search TEXT DEFAULT NULL,
    p_page INT DEFAULT 1,
    p_page_size INT DEFAULT 30
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_tab TEXT := LOWER(COALESCE(BTRIM(p_tab), 'staff'));
    v_search_raw TEXT := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_search_esc TEXT := NULL;
    v_page INT := GREATEST(1, COALESCE(p_page, 1));
    v_page_size INT := LEAST(100, GREATEST(5, COALESCE(p_page_size, 30)));
    v_offset INT;

    v_staff_count BIGINT := 0;
    v_active_staff_count BIGINT := 0;
    v_customer_count BIGINT := 0;
    v_supplier_count BIGINT := 0;
    v_total_count BIGINT := 0;
    v_items JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    IF v_tab NOT IN ('staff', 'customer', 'supplier') THEN
        v_tab := 'staff';
    END IF;
    v_offset := (v_page - 1) * v_page_size;

    IF v_search_raw IS NOT NULL THEN
        v_search_esc := '%' || REPLACE(REPLACE(REPLACE(v_search_raw, '\', '\\'), '%', '\%'), '_', '\_') || '%';
    END IF;

    SELECT
        COUNT(*) FILTER (WHERE role IN ('admin', 'driver')),
        COUNT(*) FILTER (WHERE role IN ('admin', 'driver') AND COALESCE(is_active, true) = true),
        COUNT(*) FILTER (WHERE role = 'customer'),
        COUNT(*) FILTER (WHERE role = 'supplier')
    INTO v_staff_count, v_active_staff_count, v_customer_count, v_supplier_count
    FROM public.profiles;

    WITH matched AS (
        SELECT
            p.id,
            BTRIM(COALESCE(p.name, '')) AS name,
            NULLIF(BTRIM(COALESCE(p.email, '')), '') AS email,
            NULLIF(BTRIM(COALESCE(p.phone, '')), '') AS phone,
            NULLIF(BTRIM(COALESCE(p.address, '')), '') AS address,
            COALESCE(p.role, 'customer') AS role,
            COALESCE(p.is_active, true) AS is_active,
            p.wilaya_id,
            NULLIF(BTRIM(COALESCE(w.wilaya_name_latin, '')), '') AS wilaya_name,
            p.commune_id,
            NULLIF(BTRIM(COALESCE(c.commune_name_latin, '')), '') AS commune_name,
            NULLIF(BTRIM(COALESCE(p.contact_name, '')), '') AS contact_name,
            NULLIF(BTRIM(COALESCE(p.rc, '')), '') AS rc,
            NULLIF(BTRIM(COALESCE(p.nif, '')), '') AS nif,
            ROUND(COALESCE(p.total_debt, 0), 2) AS total_debt,
            p.created_at
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.communes c ON c.commune_id = p.commune_id
        WHERE (
            (v_tab = 'staff' AND p.role IN ('admin', 'driver'))
            OR (v_tab = 'customer' AND p.role = 'customer')
            OR (v_tab = 'supplier' AND p.role = 'supplier')
        )
        AND (
            v_search_esc IS NULL
            OR p.name ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.phone, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.email, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.contact_name, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.nif, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(w.wilaya_name_latin, '') ILIKE v_search_esc ESCAPE '\'
        )
    )
    SELECT COUNT(*) INTO v_total_count FROM matched;

    WITH matched AS (
        SELECT
            p.id,
            BTRIM(COALESCE(p.name, '')) AS name,
            NULLIF(BTRIM(COALESCE(p.email, '')), '') AS email,
            NULLIF(BTRIM(COALESCE(p.phone, '')), '') AS phone,
            NULLIF(BTRIM(COALESCE(p.address, '')), '') AS address,
            COALESCE(p.role, 'customer') AS role,
            COALESCE(p.is_active, true) AS is_active,
            p.wilaya_id,
            NULLIF(BTRIM(COALESCE(w.wilaya_name_latin, '')), '') AS wilaya_name,
            p.commune_id,
            NULLIF(BTRIM(COALESCE(c.commune_name_latin, '')), '') AS commune_name,
            NULLIF(BTRIM(COALESCE(p.contact_name, '')), '') AS contact_name,
            NULLIF(BTRIM(COALESCE(p.rc, '')), '') AS rc,
            NULLIF(BTRIM(COALESCE(p.nif, '')), '') AS nif,
            ROUND(COALESCE(p.total_debt, 0), 2) AS total_debt,
            p.created_at
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.communes c ON c.commune_id = p.commune_id
        WHERE (
            (v_tab = 'staff' AND p.role IN ('admin', 'driver'))
            OR (v_tab = 'customer' AND p.role = 'customer')
            OR (v_tab = 'supplier' AND p.role = 'supplier')
        )
        AND (
            v_search_esc IS NULL
            OR p.name ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.phone, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.email, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.contact_name, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(p.nif, '') ILIKE v_search_esc ESCAPE '\'
            OR COALESCE(w.wilaya_name_latin, '') ILIKE v_search_esc ESCAPE '\'
        )
        ORDER BY
            CASE WHEN v_tab = 'staff' THEN CASE WHEN p.role = 'admin' THEN 0 ELSE 1 END ELSE 0 END,
            COALESCE(p.is_active, true) DESC,
            BTRIM(COALESCE(p.name, '')) ASC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT COALESCE(jsonb_agg(to_jsonb(m)), '[]'::jsonb)
    INTO v_items
    FROM matched m;

    RETURN jsonb_build_object(
        'counts', jsonb_build_object(
            'staff_count', v_staff_count,
            'active_staff_count', v_active_staff_count,
            'customer_count', v_customer_count,
            'supplier_count', v_supplier_count
        ),
        'items', v_items,
        'total_count', v_total_count,
        'page', v_page,
        'page_size', v_page_size,
        'has_more', (v_offset + v_page_size) < v_total_count
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_admin_directory_workspace(TEXT, TEXT, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_directory_workspace(TEXT, TEXT, INT, INT) TO authenticated, service_role;

-- ============================================================================
-- 4. RPC: admin_update_staff_member (role / active status)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.admin_update_staff_member(
    p_user_id UUID,
    p_role TEXT DEFAULT NULL,
    p_is_active BOOLEAN DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_admin_id UUID;
    v_target RECORD;
    v_new_role TEXT;
    v_new_active BOOLEAN;
BEGIN
    v_admin_id := public._require_admin_caller();

    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant utilisateur requis.';
    END IF;

    IF v_admin_id IS NOT NULL AND p_user_id = v_admin_id THEN
        RAISE EXCEPTION 'Impossible de modifier votre propre rôle ou statut depuis cet écran.';
    END IF;

    SELECT id, role, COALESCE(is_active, true) AS is_active, BTRIM(name) AS name
    INTO v_target
    FROM public.profiles
    WHERE id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Utilisateur introuvable.';
    END IF;

    IF v_target.role NOT IN ('admin', 'driver', 'customer') THEN
        RAISE EXCEPTION 'Seuls les profils admin, driver ou customer peuvent être gérés ici.';
    END IF;

    v_new_role := COALESCE(LOWER(NULLIF(BTRIM(p_role), '')), v_target.role);
    IF v_new_role NOT IN ('admin', 'driver', 'customer') THEN
        RAISE EXCEPTION 'Rôle cible invalide (%). Valeurs autorisées : admin, driver, customer.', v_new_role;
    END IF;

    v_new_active := COALESCE(p_is_active, v_target.is_active);

    UPDATE public.profiles
    SET role = v_new_role,
        is_active = v_new_active,
        updated_at = NOW()
    WHERE id = p_user_id;

    INSERT INTO public.transaction_logs (
        user_id,
        action_type,
        old_status,
        new_status,
        reason,
        metadata
    ) VALUES (
        COALESCE(v_admin_id, p_user_id),
        'STAFF_ROLE_OR_STATUS_UPDATED',
        v_target.role || ' (' || CASE WHEN v_target.is_active THEN 'actif' ELSE 'inactif' END || ')',
        v_new_role || ' (' || CASE WHEN v_new_active THEN 'actif' ELSE 'inactif' END || ')',
        'Mise à jour répertoire équipe : ' || v_target.name,
        jsonb_build_object(
            'target_user_id', p_user_id,
            'target_name', v_target.name,
            'old_role', v_target.role,
            'new_role', v_new_role,
            'old_active', v_target.is_active,
            'new_active', v_new_active
        )
    );

    RETURN jsonb_build_object(
        'id', p_user_id,
        'role', v_new_role,
        'is_active', v_new_active
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_update_staff_member(UUID, TEXT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_staff_member(UUID, TEXT, BOOLEAN) TO authenticated, service_role;

-- ============================================================================
-- 5. RPC: admin_upsert_party_profile (metadata only; never alters total_debt)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.admin_upsert_party_profile(
    p_id UUID DEFAULT NULL,
    p_party_type TEXT DEFAULT 'customer',
    p_name TEXT DEFAULT '',
    p_phone TEXT DEFAULT NULL,
    p_address TEXT DEFAULT NULL,
    p_wilaya_id INT DEFAULT NULL,
    p_commune_id INT DEFAULT NULL,
    p_contact_name TEXT DEFAULT NULL,
    p_rc TEXT DEFAULT NULL,
    p_nif TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_admin_id UUID;
    v_type TEXT := LOWER(COALESCE(BTRIM(p_party_type), 'customer'));
    v_name TEXT := NULLIF(BTRIM(COALESCE(p_name, '')), '');
    v_phone TEXT := NULLIF(BTRIM(COALESCE(p_phone, '')), '');
    v_address TEXT := NULLIF(BTRIM(COALESCE(p_address, '')), '');
    v_contact TEXT := NULLIF(BTRIM(COALESCE(p_contact_name, '')), '');
    v_rc TEXT := NULLIF(BTRIM(COALESCE(p_rc, '')), '');
    v_nif TEXT := NULLIF(BTRIM(COALESCE(p_nif, '')), '');
    v_target_id UUID;
    v_result JSONB;
BEGIN
    v_admin_id := public._require_admin_caller();

    IF v_type NOT IN ('customer', 'supplier') THEN
        RAISE EXCEPTION 'Type de tiers invalide : customer ou supplier requis.';
    END IF;
    IF v_name IS NULL THEN
        RAISE EXCEPTION 'Le nom est obligatoire.';
    END IF;

    IF p_id IS NOT NULL THEN
        UPDATE public.profiles
        SET name = v_name,
            phone = v_phone,
            address = v_address,
            wilaya_id = p_wilaya_id,
            commune_id = p_commune_id,
            contact_name = v_contact,
            rc = v_rc,
            nif = v_nif,
            updated_at = NOW()
        WHERE id = p_id
          AND role = v_type
        RETURNING id INTO v_target_id;

        IF v_target_id IS NULL THEN
            RAISE EXCEPTION 'Tiers (%) introuvable pour le rôle %.', p_id, v_type;
        END IF;
    ELSE
        v_target_id := gen_random_uuid();
        INSERT INTO public.profiles (
            id, name, email, phone, address, role, total_debt,
            wilaya_id, commune_id, contact_name, rc, nif, is_active
        ) VALUES (
            v_target_id,
            v_name,
            v_type || '_' || REPLACE(v_target_id::text, '-', '') || '@storeflow.internal',
            v_phone,
            v_address,
            v_type,
            0,
            p_wilaya_id,
            p_commune_id,
            v_contact,
            v_rc,
            v_nif,
            true
        );
    END IF;

    SELECT jsonb_build_object(
        'id', p.id,
        'name', BTRIM(p.name),
        'email', p.email,
        'phone', p.phone,
        'address', p.address,
        'role', p.role,
        'is_active', COALESCE(p.is_active, true),
        'wilaya_id', p.wilaya_id,
        'wilaya_name', NULLIF(BTRIM(COALESCE(w.wilaya_name_latin, '')), ''),
        'commune_id', p.commune_id,
        'commune_name', NULLIF(BTRIM(COALESCE(c.commune_name_latin, '')), ''),
        'contact_name', p.contact_name,
        'rc', p.rc,
        'nif', p.nif,
        'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
        'created_at', p.created_at
    )
    INTO v_result
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    LEFT JOIN public.communes c ON c.commune_id = p.commune_id
    WHERE p.id = v_target_id;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_upsert_party_profile(UUID, TEXT, TEXT, TEXT, TEXT, INT, INT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_upsert_party_profile(UUID, TEXT, TEXT, TEXT, TEXT, INT, INT, TEXT, TEXT, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
