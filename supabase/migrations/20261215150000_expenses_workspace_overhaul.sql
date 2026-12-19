-- ============================================================================
-- Executive Expenses Workspace & Accounting Integrity Overhaul
-- 1. Fix view_expense_details to exclude reversed cash_transactions.
-- 2. Harden log_expense with auth.uid() checks, sufficient register balance
--    enforcement, explicit register/timestamp support (backward-compatible
--    with mobile 5-arg calls), and cash_register_audit_log tracing.
-- 3. Add update_expense_rpc (open register edit with delta balance check).
-- 4. Add cancel_expense_reversal_rpc (immutable reversal instead of DELETE,
--    supporting closed-register compensation into an open Admin register).
-- 5. Add get_expenses_workspace(...) single-round-trip reporting & paging RPC.
-- ============================================================================

-- 1. Fix view_expense_details (preserve exact column names/order, exclude reversals)
CREATE OR REPLACE VIEW public.view_expense_details AS
SELECT
    ct.id AS transaction_id,
    ct.register_id,
    ct.amount,
    ct."timestamp",
    ct.title,
    ct.type,
    ct.category,
    ct.expense_category_id,
    ec.name AS expense_category_name,
    cr.driver_id,
    p.name AS driver_name,
    p.role AS driver_role
FROM public.cash_transactions ct
JOIN public.cash_registers cr ON ct.register_id = cr.id
LEFT JOIN public.profiles p ON cr.driver_id = p.id
LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
WHERE ct.type = 'expense'::text
  AND ct.amount > 0::numeric
  AND NOT EXISTS (
      SELECT 1
      FROM public.cash_transactions rev
      WHERE rev.linked_transaction_id = ct.id
        AND rev.type = 'reversal'::text
  );

-- 2. Replace log_expense cleanly (single signature preserving 5-arg mobile prefix)
DROP FUNCTION IF EXISTS public.log_expense(uuid, numeric, text, uuid, text);
DROP FUNCTION IF EXISTS public.log_expense(uuid, numeric, text, uuid, text, uuid, timestamp with time zone);

CREATE OR REPLACE FUNCTION public.log_expense(
    arg_driver_id uuid,
    arg_amount numeric,
    arg_title text,
    arg_expense_category_id uuid DEFAULT NULL::uuid,
    arg_category text DEFAULT 'expense'::text,
    arg_register_id uuid DEFAULT NULL::uuid,
    arg_timestamp timestamp with time zone DEFAULT NULL::timestamp with time zone
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_actor_id UUID;
    v_actor_role TEXT;
    v_clean_amount NUMERIC(15,2);
    v_active_register_id UUID;
    v_reg_balance NUMERIC(15,2);
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_cat_name TEXT;
    v_tx_id UUID;
    v_ts TIMESTAMPTZ;
    v_title TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller;

        IF v_caller_role = 'admin' THEN
            v_actor_id := COALESCE(arg_driver_id, v_caller);
        ELSE
            IF v_caller_role IS NULL OR v_caller_role NOT IN ('driver', 'staff', 'admin') THEN
                RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
            END IF;
            v_actor_id := v_caller;
        END IF;
    ELSE
        v_actor_id := arg_driver_id;
    END IF;

    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant opérateur requis.';
    END IF;

    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant de la dépense doit être supérieur à zéro.';
    END IF;

    IF arg_expense_category_id IS NOT NULL THEN
        SELECT name INTO v_cat_name
        FROM public.expense_categories
        WHERE id = arg_expense_category_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Catégorie de dépense introuvable.';
        END IF;
    END IF;

    IF arg_register_id IS NOT NULL THEN
        SELECT id, driver_id, is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
        INTO v_active_register_id, v_reg_driver_id, v_reg_closed, v_reg_status, v_reg_balance
        FROM public.cash_registers
        WHERE id = arg_register_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Caisse sélectionnée introuvable.';
        END IF;

        IF COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
            RAISE EXCEPTION 'La caisse sélectionnée est clôturée.';
        END IF;

        IF v_caller IS NOT NULL AND v_caller_role != 'admin' AND v_reg_driver_id IS DISTINCT FROM v_caller THEN
            RAISE EXCEPTION 'Accès refusé : vous ne pouvez enregistrer une dépense que sur votre propre caisse.';
        END IF;
    ELSE
        SELECT id, ROUND(COALESCE(current_balance, 0), 2)
        INTO v_active_register_id, v_reg_balance
        FROM public.cash_registers
        WHERE driver_id = v_actor_id
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
          AND date = (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE
        ORDER BY created_at DESC
        LIMIT 1
        FOR UPDATE;

        IF v_active_register_id IS NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_active_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_active_register_id IS NULL THEN
            SELECT role INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
            IF v_actor_role = 'admin' OR v_caller_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_active_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;
    END IF;

    IF v_active_register_id IS NULL THEN
        RAISE EXCEPTION 'Aucune caisse ouverte trouvée.';
    END IF;

    IF COALESCE(v_reg_balance, 0) < v_clean_amount THEN
        RAISE EXCEPTION 'Solde caisse insuffisant (% DA disponibles) pour décaisser % DA.',
            ROUND(COALESCE(v_reg_balance, 0), 2), v_clean_amount;
    END IF;

    v_ts := COALESCE(arg_timestamp, NOW());
    v_title := COALESCE(
        NULLIF(BTRIM(COALESCE(arg_title, '')), ''),
        CASE WHEN v_cat_name IS NOT NULL THEN 'Dépense - ' || v_cat_name ELSE 'Dépense' END
    );

    INSERT INTO public.cash_transactions (
        register_id, amount, is_inflow, title, type, category, expense_category_id, "timestamp", created_at
    ) VALUES (
        v_active_register_id,
        v_clean_amount,
        false,
        v_title,
        'expense',
        COALESCE(NULLIF(BTRIM(COALESCE(arg_category, '')), ''), 'expense'),
        arg_expense_category_id,
        v_ts,
        NOW()
    ) RETURNING id INTO v_tx_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, performed_at, reason, metadata
    ) VALUES (
        v_active_register_id,
        'EXPENSE_LOGGED',
        COALESCE(v_caller, v_actor_id),
        NOW(),
        v_title,
        jsonb_build_object(
            'cash_transaction_id', v_tx_id,
            'amount', v_clean_amount,
            'expense_category', COALESCE(v_cat_name, 'Divers'),
            'expense_date', v_ts
        )
    );

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'register_id', v_active_register_id
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.log_expense(uuid, numeric, text, uuid, text, uuid, timestamp with time zone) TO authenticated;
GRANT EXECUTE ON FUNCTION public.log_expense(uuid, numeric, text, uuid, text, uuid, timestamp with time zone) TO service_role;

-- 3. Update an existing expense while its cash register(s) remain open
CREATE OR REPLACE FUNCTION public.update_expense_rpc(
    p_cash_tx_id uuid,
    p_amount numeric,
    p_title text,
    p_expense_category_id uuid DEFAULT NULL::uuid,
    p_register_id uuid DEFAULT NULL::uuid,
    p_timestamp timestamp with time zone DEFAULT NULL::timestamp with time zone
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_old RECORD;
    v_clean_amount NUMERIC(15,2);
    v_target_reg_id UUID;
    v_old_closed BOOLEAN;
    v_old_status TEXT;
    v_old_balance NUMERIC(15,2);
    v_new_closed BOOLEAN;
    v_new_status TEXT;
    v_new_balance NUMERIC(15,2);
    v_cat_name TEXT;
    v_title TEXT;
    v_ts TIMESTAMPTZ;
    v_lock_id UUID;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent modifier une dépense.';
        END IF;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant de la dépense doit être supérieur à zéro.';
    END IF;

    SELECT * INTO v_old
    FROM public.cash_transactions
    WHERE id = p_cash_tx_id AND type = 'expense'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Dépense introuvable.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.cash_transactions rev
        WHERE rev.linked_transaction_id = p_cash_tx_id AND rev.type = 'reversal'
    ) THEN
        RAISE EXCEPTION 'Impossible de modifier une dépense déjà contre-passée.';
    END IF;

    v_target_reg_id := COALESCE(p_register_id, v_old.register_id);

    -- Deterministic register lock order when transferring between registers
    IF v_target_reg_id = v_old.register_id THEN
        SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
        INTO v_old_closed, v_old_status, v_old_balance
        FROM public.cash_registers
        WHERE id = v_old.register_id
        FOR UPDATE;

        IF NOT FOUND OR COALESCE(v_old_closed, false) OR v_old_status != 'open' THEN
            RAISE EXCEPTION 'Impossible de modifier cette dépense : la caisse associée est clôturée.';
        END IF;

        IF (v_old_balance + ROUND(v_old.amount, 2)) < v_clean_amount THEN
            RAISE EXCEPTION 'Solde caisse insuffisant (% DA disponibles après restitution de % DA) pour passer à % DA.',
                v_old_balance, ROUND(v_old.amount, 2), v_clean_amount;
        END IF;
    ELSE
        FOR v_lock_id IN
            SELECT id FROM public.cash_registers
            WHERE id IN (v_old.register_id, v_target_reg_id)
            ORDER BY id ASC
            FOR UPDATE
        LOOP
            NULL;
        END LOOP;

        SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
        INTO v_old_closed, v_old_status, v_old_balance
        FROM public.cash_registers WHERE id = v_old.register_id;

        IF NOT FOUND OR COALESCE(v_old_closed, false) OR v_old_status != 'open' THEN
            RAISE EXCEPTION 'Impossible de modifier cette dépense : la caisse d''origine est clôturée.';
        END IF;

        SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
        INTO v_new_closed, v_new_status, v_new_balance
        FROM public.cash_registers WHERE id = v_target_reg_id;

        IF NOT FOUND OR COALESCE(v_new_closed, false) OR v_new_status != 'open' THEN
            RAISE EXCEPTION 'Impossible de transférer cette dépense : la nouvelle caisse cible est clôturée ou introuvable.';
        END IF;

        IF v_new_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Solde insuffisant sur la caisse cible (% DA disponibles) pour % DA.',
                v_new_balance, v_clean_amount;
        END IF;
    END IF;

    IF p_expense_category_id IS NOT NULL THEN
        SELECT name INTO v_cat_name
        FROM public.expense_categories
        WHERE id = p_expense_category_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Catégorie de dépense introuvable.';
        END IF;
    END IF;

    v_ts := COALESCE(p_timestamp, v_old."timestamp");
    v_title := COALESCE(
        NULLIF(BTRIM(COALESCE(p_title, '')), ''),
        CASE WHEN v_cat_name IS NOT NULL THEN 'Dépense - ' || v_cat_name ELSE v_old.title END
    );

    UPDATE public.cash_transactions
    SET register_id = v_target_reg_id,
        amount = v_clean_amount,
        title = v_title,
        expense_category_id = p_expense_category_id,
        "timestamp" = v_ts
    WHERE id = p_cash_tx_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, performed_at, reason, metadata
    ) VALUES (
        v_target_reg_id,
        'EXPENSE_UPDATED',
        v_caller,
        NOW(),
        v_title,
        jsonb_build_object(
            'cash_transaction_id', p_cash_tx_id,
            'old_amount', ROUND(v_old.amount, 2),
            'new_amount', v_clean_amount,
            'old_register_id', v_old.register_id,
            'new_register_id', v_target_reg_id,
            'expense_category', COALESCE(v_cat_name, 'Divers')
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'id', p_cash_tx_id,
        'register_id', v_target_reg_id
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.update_expense_rpc(uuid, numeric, text, uuid, uuid, timestamp with time zone) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_expense_rpc(uuid, numeric, text, uuid, uuid, timestamp with time zone) TO service_role;

-- 4. Immutable expense cancellation via compensating reversal entry
CREATE OR REPLACE FUNCTION public.cancel_expense_reversal_rpc(
    p_cash_tx_id uuid,
    p_reason text DEFAULT NULL::text,
    p_target_register_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_orig RECORD;
    v_orig_closed BOOLEAN;
    v_orig_status TEXT;
    v_target_reg_id UUID;
    v_target_closed BOOLEAN;
    v_target_status TEXT;
    v_rev_id UUID;
    v_clean_reason TEXT;
    v_rev_title TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent contre-passer une dépense.';
        END IF;
    END IF;

    SELECT * INTO v_orig
    FROM public.cash_transactions
    WHERE id = p_cash_tx_id AND type = 'expense'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Dépense introuvable.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.cash_transactions rev
        WHERE rev.linked_transaction_id = p_cash_tx_id AND rev.type = 'reversal'
    ) THEN
        RAISE EXCEPTION 'Cette dépense a déjà été contre-passée.';
    END IF;

    -- Determine open register to credit the compensating reversal
    IF p_target_register_id IS NOT NULL THEN
        SELECT is_closed, COALESCE(status, 'open')
        INTO v_target_closed, v_target_status
        FROM public.cash_registers
        WHERE id = p_target_register_id
        FOR UPDATE;

        IF NOT FOUND OR COALESCE(v_target_closed, false) OR v_target_status != 'open' THEN
            RAISE EXCEPTION 'La caisse sélectionnée pour la contre-passation est clôturée ou introuvable.';
        END IF;
        v_target_reg_id := p_target_register_id;
    ELSE
        SELECT is_closed, COALESCE(status, 'open')
        INTO v_orig_closed, v_orig_status
        FROM public.cash_registers
        WHERE id = v_orig.register_id
        FOR UPDATE;

        IF FOUND AND NOT COALESCE(v_orig_closed, false) AND v_orig_status = 'open' THEN
            v_target_reg_id := v_orig.register_id;
        ELSE
            -- Original driver shift already closed -> compensate into open permanent Admin register
            SELECT id INTO v_target_reg_id
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;
    END IF;

    IF v_target_reg_id IS NULL THEN
        RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer la contre-passation.';
    END IF;

    v_clean_reason := NULLIF(BTRIM(COALESCE(p_reason, '')), '');
    v_rev_title := 'Contre-passation Dépense : ' || COALESCE(NULLIF(BTRIM(v_orig.title), ''), 'Dépense')
        || CASE WHEN v_clean_reason IS NOT NULL THEN ' (' || v_clean_reason || ')' ELSE '' END;

    INSERT INTO public.cash_transactions (
        register_id, transaction_id, linked_transaction_id,
        title, amount, is_inflow, type, category, expense_category_id, "timestamp", created_at
    ) VALUES (
        v_target_reg_id,
        v_orig.transaction_id,
        v_orig.id,
        v_rev_title,
        ROUND(v_orig.amount, 2),
        true,
        'reversal',
        'reversal',
        v_orig.expense_category_id,
        NOW(),
        NOW()
    ) RETURNING id INTO v_rev_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, performed_at, reason, metadata
    ) VALUES (
        v_target_reg_id,
        'EXPENSE_REVERSED',
        v_caller,
        NOW(),
        COALESCE(v_clean_reason, 'Annulation par contre-passation comptable'),
        jsonb_build_object(
            'original_cash_transaction_id', v_orig.id,
            'reversal_cash_transaction_id', v_rev_id,
            'original_register_id', v_orig.register_id,
            'reversal_register_id', v_target_reg_id,
            'amount', ROUND(v_orig.amount, 2),
            'original_title', v_orig.title
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'reversal_id', v_rev_id,
        'register_id', v_target_reg_id,
        'redirected_to_admin', (v_target_reg_id IS DISTINCT FROM v_orig.register_id)
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.cancel_expense_reversal_rpc(uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_expense_reversal_rpc(uuid, text, uuid) TO service_role;

-- 5. Executive Expenses Workspace RPC
CREATE OR REPLACE FUNCTION public.get_expenses_workspace(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_category_id uuid DEFAULT NULL::uuid,
    p_register_id uuid DEFAULT NULL::uuid,
    p_search text DEFAULT NULL::text,
    p_include_reversed boolean DEFAULT false,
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
    v_is_admin BOOLEAN := false;
    v_local_today DATE := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_prev_utc_start TIMESTAMPTZ := NULL;
    v_prev_utc_end TIMESTAMPTZ := NULL;
    v_days INT;

    v_month_start DATE := date_trunc('month', (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE)::DATE;
    v_prev_month_start DATE;
    v_current_month_total NUMERIC(15,2) := 0;
    v_prev_month_total NUMERIC(15,2) := 0;
    v_period_prev_total NUMERIC(15,2) := 0;

    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;

    v_summary JSONB;
    v_total_count INT := 0;
    v_category_breakdown JSONB := '[]'::jsonb;
    v_items JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
    v_all_registers JSONB := '[]'::jsonb;
    v_categories JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    -- Calendar month benchmark (Africa/Algiers)
    v_prev_month_start := (v_month_start - INTERVAL '1 month')::DATE;
    SELECT
        ROUND(COALESCE(SUM(ct.amount) FILTER (
            WHERE ct."timestamp" >= (v_month_start::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
              AND ct."timestamp" < ((v_month_start + INTERVAL '1 month')::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
        ), 0), 2),
        ROUND(COALESCE(SUM(ct.amount) FILTER (
            WHERE ct."timestamp" >= (v_prev_month_start::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
              AND ct."timestamp" < (v_month_start::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
        ), 0), 2)
    INTO v_current_month_total, v_prev_month_total
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.amount > 0
      AND (p_category_id IS NULL OR ct.expense_category_id = p_category_id)
      AND (p_register_id IS NULL OR ct.register_id = p_register_id)
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    -- Period N-1 benchmark when both start and end dates are provided
    IF p_start_date IS NOT NULL AND p_end_date IS NOT NULL THEN
        IF p_start_date = date_trunc('month', p_start_date)::DATE
           AND p_end_date = (date_trunc('month', p_start_date) + INTERVAL '1 month - 1 day')::DATE THEN
            v_prev_utc_start := ((p_start_date - INTERVAL '1 month')::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
            v_prev_utc_end := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
        ELSE
            v_days := GREATEST(1, (p_end_date - p_start_date) + 1);
            v_prev_utc_start := ((p_start_date - v_days)::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
            v_prev_utc_end := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
        END IF;

        SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
        INTO v_period_prev_total
        FROM public.cash_transactions ct
        WHERE ct.type = 'expense'
          AND ct.amount > 0
          AND ct."timestamp" >= v_prev_utc_start
          AND ct."timestamp" < v_prev_utc_end
          AND (p_category_id IS NULL OR ct.expense_category_id = p_category_id)
          AND (p_register_id IS NULL OR ct.register_id = p_register_id)
          AND NOT EXISTS (
              SELECT 1 FROM public.cash_transactions rev
              WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
          );
    ELSE
        v_period_prev_total := v_prev_month_total;
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;

    WITH enriched AS (
        SELECT
            ct.id,
            ct.register_id,
            COALESCE(cr.type, 'driver') AS register_type,
            COALESCE(cr.is_closed, false) AS register_closed,
            CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(p.name), ''), 'Livreur')
            END AS register_label,
            ct.transaction_id,
            ROUND(COALESCE(ct.amount, 0), 2) AS amount,
            ct."timestamp",
            ct.title,
            ct.expense_category_id,
            COALESCE(ec.name, 'Divers') AS expense_category_name,
            cr.driver_id,
            COALESCE(NULLIF(BTRIM(p.name), ''), 'Système') AS driver_name,
            COALESCE(p.role, 'driver') AS driver_role,
            (rev.id IS NOT NULL) AS is_reversed,
            rev."timestamp" AS reversed_at,
            rev.title AS reversal_title
        FROM public.cash_transactions ct
        JOIN public.cash_registers cr ON cr.id = ct.register_id
        LEFT JOIN public.profiles p ON p.id = cr.driver_id
        LEFT JOIN public.expense_categories ec ON ec.id = ct.expense_category_id
        LEFT JOIN LATERAL (
            SELECT r.id, r."timestamp", r.title
            FROM public.cash_transactions r
            WHERE r.linked_transaction_id = ct.id AND r.type = 'reversal'
            ORDER BY r.created_at DESC
            LIMIT 1
        ) rev ON true
        WHERE ct.type = 'expense'
          AND ct.amount > 0
    ),
    period_filtered AS (
        SELECT *
        FROM enriched e
        WHERE (v_utc_start IS NULL OR e."timestamp" >= v_utc_start)
          AND (v_utc_end IS NULL OR e."timestamp" < v_utc_end)
          AND (p_category_id IS NULL OR e.expense_category_id = p_category_id)
          AND (p_register_id IS NULL OR e.register_id = p_register_id)
          AND (
              v_search IS NULL
              OR COALESCE(e.title, '') ILIKE '%' || v_search || '%'
              OR COALESCE(e.expense_category_name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(e.driver_name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(e.register_label, '') ILIKE '%' || v_search || '%'
              OR COALESCE(e.amount::text, '') ILIKE '%' || v_search || '%'
          )
    ),
    visible_rows AS (
        SELECT *
        FROM period_filtered pf
        WHERE p_include_reversed OR NOT pf.is_reversed
    ),
    cat_agg AS (
        SELECT
            expense_category_id AS category_id,
            expense_category_name AS category_name,
            COUNT(*) AS expense_count,
            ROUND(COALESCE(SUM(amount), 0), 2) AS total_amount
        FROM period_filtered
        WHERE NOT is_reversed
        GROUP BY 1, 2
        ORDER BY total_amount DESC, category_name ASC
    ),
    active_tot AS (
        SELECT
            ROUND(COALESCE(SUM(amount), 0), 2) AS total_amount,
            COUNT(*) AS expense_count,
            ROUND(COALESCE(AVG(amount), 0), 2) AS avg_amount
        FROM period_filtered
        WHERE NOT is_reversed
    ),
    paged AS (
        SELECT *
        FROM visible_rows
        ORDER BY "timestamp" DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        jsonb_build_object(
            'total_amount', (SELECT total_amount FROM active_tot),
            'expense_count', (SELECT expense_count FROM active_tot),
            'avg_amount', (SELECT avg_amount FROM active_tot),
            'reversed_count', (SELECT COUNT(*) FROM period_filtered WHERE is_reversed),
            'current_month_total', v_current_month_total,
            'prev_month_total', v_prev_month_total,
            'period_prev_total', v_period_prev_total,
            'has_custom_prev', (p_start_date IS NOT NULL AND p_end_date IS NOT NULL),
            'top_category_name', COALESCE((SELECT category_name FROM cat_agg LIMIT 1), 'Aucune'),
            'top_category_amount', COALESCE((SELECT total_amount FROM cat_agg LIMIT 1), 0),
            'top_category_share_pct', CASE
                WHEN (SELECT total_amount FROM active_tot) > 0
                    THEN ROUND(COALESCE((SELECT total_amount FROM cat_agg LIMIT 1), 0) / (SELECT total_amount FROM active_tot) * 100.0, 1)
                ELSE 0
            END
        ),
        (SELECT COUNT(*) FROM visible_rows),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'category_id', ca.category_id,
                    'category_name', ca.category_name,
                    'expense_count', ca.expense_count,
                    'total_amount', ca.total_amount,
                    'share_pct', CASE
                        WHEN (SELECT total_amount FROM active_tot) > 0
                            THEN ROUND((ca.total_amount / (SELECT total_amount FROM active_tot)) * 100.0, 1)
                        ELSE 0
                    END
                )
                ORDER BY ca.total_amount DESC, ca.category_name ASC
            )
            FROM cat_agg ca
        ), '[]'::jsonb),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'register_id', p.register_id,
                    'register_type', p.register_type,
                    'register_closed', p.register_closed,
                    'register_label', p.register_label,
                    'transaction_id', p.transaction_id,
                    'amount', p.amount,
                    'timestamp', p."timestamp",
                    'title', p.title,
                    'expense_category_id', p.expense_category_id,
                    'expense_category_name', p.expense_category_name,
                    'driver_id', p.driver_id,
                    'driver_name', p.driver_name,
                    'driver_role', p.driver_role,
                    'is_reversed', p.is_reversed,
                    'reversed_at', p.reversed_at,
                    'reversal_title', p.reversal_title
                )
                ORDER BY p."timestamp" DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_category_breakdown, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(pr.name), ''), 'Système'),
            'label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin (' || ROUND(COALESCE(cr.current_balance, 0), 2)::text || ' DA)'
                ELSE 'Caisse Livreur — ' || COALESCE(NULLIF(BTRIM(pr.name), ''), 'Livreur') || ' (' || ROUND(COALESCE(cr.current_balance, 0), 2)::text || ' DA)'
            END,
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(pr.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'is_closed', COALESCE(cr.is_closed, false),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles pr ON pr.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open';

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(pr.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                WHEN COALESCE(cr.is_closed, false) THEN 'Caisse ' || COALESCE(NULLIF(BTRIM(pr.name), ''), 'Livreur') || ' (Clôturée ' || TO_CHAR(cr.date, 'DD/MM') || ')'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(pr.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'is_closed', COALESCE(cr.is_closed, false),
            'date', cr.date
        )
        ORDER BY COALESCE(cr.is_closed, false) ASC, (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_all_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles pr ON pr.id = cr.driver_id
    WHERE (COALESCE(cr.is_closed, false) = false AND COALESCE(cr.status, 'open') = 'open')
       OR EXISTS (SELECT 1 FROM public.cash_transactions ct WHERE ct.register_id = cr.id AND ct.type = 'expense');

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', ec.id,
            'name', ec.name,
            'is_active', COALESCE(ec.is_active, true),
            'created_at', ec.created_at
        )
        ORDER BY LOWER(ec.name) ASC
    ), '[]'::jsonb)
    INTO v_categories
    FROM public.expense_categories ec;

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'category_breakdown', v_category_breakdown,
        'items', v_items,
        'open_registers', v_open_registers,
        'all_registers', v_all_registers,
        'categories', v_categories
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_expenses_workspace(date, date, uuid, uuid, text, boolean, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_expenses_workspace(date, date, uuid, uuid, text, boolean, integer, integer) TO service_role;
