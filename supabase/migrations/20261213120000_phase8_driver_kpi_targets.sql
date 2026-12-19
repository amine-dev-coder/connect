-- Phase 8: Driver-Scoped KPI Targets & Real-Time Mobile Driver Progress
-- 1. Adds nullable driver_id column to public.kpi_targets (NULL = Company, UUID = Driver).
-- 2. Enforces NULL-safe unique index and metric scope rules (NetProfit is Admin/Company only).
-- 3. Updates RLS so drivers can read ONLY their own assigned targets (driver_id = auth.uid()).
-- 4. Adds p_driver_id to get_prorated_kpi_target + adds get_driver_monthly_kpi_history
--    and get_driver_kpi_progress RPCs for Desktop & Flutter Driver Mode.

-- =====================================================================
-- 1. SCHEMA, CONSTRAINTS & RLS ON public.kpi_targets
-- =====================================================================
ALTER TABLE public.kpi_targets
    ADD COLUMN IF NOT EXISTS driver_id UUID NULL REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE public.kpi_targets
    DROP CONSTRAINT IF EXISTS uq_kpi_targets_metric_period,
    DROP CONSTRAINT IF EXISTS kpi_targets_metric_type_check,
    DROP CONSTRAINT IF EXISTS kpi_targets_driver_metric_scope_check;

ALTER TABLE public.kpi_targets
    ADD CONSTRAINT kpi_targets_metric_type_check
        CHECK (metric_type IN ('Revenue', 'NetProfit', 'Collections')),
    ADD CONSTRAINT kpi_targets_driver_metric_scope_check
        CHECK (driver_id IS NULL OR metric_type IN ('Revenue', 'Collections'));

DROP INDEX IF EXISTS public.uq_kpi_targets_scope_period;
CREATE UNIQUE INDEX uq_kpi_targets_scope_period
    ON public.kpi_targets (
        metric_type,
        COALESCE(driver_id, '00000000-0000-0000-0000-000000000000'::uuid),
        start_date,
        end_date
    );

CREATE INDEX IF NOT EXISTS idx_kpi_targets_driver_dates
    ON public.kpi_targets (driver_id, metric_type, start_date, end_date);

-- Privacy-strict SELECT policy: Admins read all, Drivers read ONLY their own rows
DROP POLICY IF EXISTS "Admins can view kpi targets" ON public.kpi_targets;
DROP POLICY IF EXISTS "Scoped read kpi targets" ON public.kpi_targets;

CREATE POLICY "Scoped read kpi targets"
    ON public.kpi_targets
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = (SELECT auth.uid()) AND p.role = 'admin'
        )
        OR driver_id = (SELECT auth.uid())
    );

-- =====================================================================
-- 2. SCOPED PRORATION RPC: get_prorated_kpi_target
-- =====================================================================
DROP FUNCTION IF EXISTS public.get_prorated_kpi_target(text, date, date);

CREATE OR REPLACE FUNCTION public.get_prorated_kpi_target(
    p_metric_type text,
    p_start_date date,
    p_end_date date,
    p_driver_id uuid DEFAULT NULL::uuid
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_start DATE;
    v_end DATE;
    v_total NUMERIC(15,2) := 0;
    v_caller UUID;
    v_is_admin BOOLEAN := false;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles p WHERE p.id = v_caller AND p.role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin AND (p_driver_id IS NULL OR p_driver_id <> v_caller) THEN
            RAISE EXCEPTION 'Accès non autorisé aux objectifs KPI.';
        END IF;
    END IF;

    v_start := COALESCE(p_start_date, CURRENT_DATE);
    v_end := COALESCE(p_end_date, v_start);
    IF v_end < v_start THEN
        v_end := v_start;
    END IF;

    WITH days AS (
        SELECT gs::DATE AS d_date
        FROM generate_series(v_start::timestamp, v_end::timestamp, '1 day'::interval) AS gs
    ),
    candidate_targets AS (
        SELECT
            kt.start_date,
            kt.end_date,
            kt.target_value,
            ((kt.end_date - kt.start_date) + 1)::NUMERIC AS dur_days,
            kt.updated_at
        FROM public.kpi_targets kt
        WHERE kt.metric_type = p_metric_type
          AND kt.driver_id IS NOT DISTINCT FROM p_driver_id
          AND kt.target_value > 0
          AND kt.start_date <= v_end
          AND kt.end_date >= v_start
    ),
    daily_winning_target AS (
        SELECT
            d.d_date,
            COALESCE((
                SELECT (ct.target_value / ct.dur_days)
                FROM candidate_targets ct
                WHERE d.d_date BETWEEN ct.start_date AND ct.end_date
                ORDER BY ct.dur_days ASC, ct.updated_at DESC
                LIMIT 1
            ), 0) AS daily_target
        FROM days d
    )
    SELECT ROUND(COALESCE(SUM(daily_target), 0), 2)
    INTO v_total
    FROM daily_winning_target;

    RETURN COALESCE(v_total, 0.00);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_prorated_kpi_target(text, date, date, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_prorated_kpi_target(text, date, date, uuid) TO authenticated;

-- =====================================================================
-- 3. DRIVER MONTHLY HISTORY (N and N-1 for Desktop Planning & Mobile)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_driver_monthly_kpi_history(
    p_driver_id uuid,
    p_year integer
)
RETURNS TABLE(
    month_num integer,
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
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_caller UUID;
    v_is_admin BOOLEAN := false;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles p WHERE p.id = v_caller AND p.role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin AND p_driver_id <> v_caller THEN
            RAISE EXCEPTION 'Accès non autorisé à l''historique d''un autre livreur.';
        END IF;
    END IF;

    v_utc_start := make_date(p_year - 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := make_date(p_year + 1, 1, 1)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    RETURN QUERY
    WITH months AS (
        SELECT generate_series(1, 12) AS m
    ),
    tx_agg AS (
        SELECT
            EXTRACT(YEAR FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS mo,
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
          AND COALESCE(t.driver_id, t.created_by) = p_driver_id
          AND t.category IN ('sale', 'sale_return', 'customer_payment')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
        GROUP BY 1, 2
    )
    SELECT
        m.m AS month_num,
        COALESCE(cur.net_rev, 0.00) AS revenue,
        COALESCE(cur.net_col, 0.00) AS collections,
        COALESCE(prv.net_rev, 0.00) AS prev_revenue,
        COALESCE(prv.net_col, 0.00) AS prev_collections
    FROM months m
    LEFT JOIN tx_agg cur ON cur.yr = p_year AND cur.mo = m.m
    LEFT JOIN tx_agg prv ON prv.yr = (p_year - 1) AND prv.mo = m.m
    ORDER BY m.m ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_driver_monthly_kpi_history(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_driver_monthly_kpi_history(uuid, integer) TO authenticated;

-- =====================================================================
-- 4. CONSOLIDATED REAL-TIME DRIVER PROGRESS RPC (Flutter Mobile App)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_driver_kpi_progress(
    p_driver_id uuid DEFAULT NULL::uuid,
    p_as_of_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_driver_id UUID;
    v_today DATE;
    v_month_start DATE;
    v_month_end DATE;
    v_year INT;
    v_days_in_month INT;
    v_days_elapsed INT;
    v_days_remaining INT;
    v_today_rev NUMERIC(15,2) := 0;
    v_today_col NUMERIC(15,2) := 0;
    v_month_rev NUMERIC(15,2) := 0;
    v_month_col NUMERIC(15,2) := 0;
    v_today_rev_target NUMERIC(15,2) := 0;
    v_today_col_target NUMERIC(15,2) := 0;
    v_month_rev_target NUMERIC(15,2) := 0;
    v_month_col_target NUMERIC(15,2) := 0;
    v_has_any_target BOOLEAN := false;
    v_active_exception JSONB := NULL;
    v_monthly_breakdown JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    v_driver_id := COALESCE(p_driver_id, v_caller);
    IF v_driver_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant livreur manquant.';
    END IF;

    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles p WHERE p.id = v_caller AND p.role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin AND v_driver_id <> v_caller THEN
            RAISE EXCEPTION 'Accès non autorisé aux objectifs d''un autre livreur.';
        END IF;
    END IF;

    v_today := COALESCE(p_as_of_date, (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE);
    v_month_start := date_trunc('month', v_today)::DATE;
    v_month_end := (v_month_start + INTERVAL '1 month - 1 day')::DATE;
    v_year := EXTRACT(YEAR FROM v_today)::INT;

    v_days_in_month := (v_month_end - v_month_start) + 1;
    v_days_elapsed := GREATEST(1, (v_today - v_month_start) + 1);
    v_days_remaining := GREATEST(1, (v_month_end - v_today) + 1);

    -- Check whether driver has any target > 0 covering this month or year
    SELECT EXISTS (
        SELECT 1 FROM public.kpi_targets kt
        WHERE kt.driver_id = v_driver_id
          AND kt.target_value > 0
          AND kt.end_date >= make_date(v_year, 1, 1)
          AND kt.start_date <= make_date(v_year, 12, 31)
    ) INTO v_has_any_target;

    -- Actuals for today and month-to-date (Algiers timezone)
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN d_date = v_today THEN net_rev ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN d_date = v_today THEN net_col ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(net_rev), 0), 2),
        ROUND(COALESCE(SUM(net_col), 0), 2)
    INTO v_today_rev, v_today_col, v_month_rev, v_month_col
    FROM (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            CASE
                WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0)
                WHEN t.category = 'sale_return' THEN -COALESCE(t.total_amount, 0)
                ELSE 0
            END AS net_rev,
            CASE
                WHEN t.category = 'sale' THEN COALESCE(t.amount_paid, 0)
                WHEN t.category = 'sale_return' THEN -COALESCE(t.amount_paid, 0)
                WHEN t.category = 'customer_payment' THEN COALESCE(t.total_amount, 0)
                ELSE 0
            END AS net_col
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND COALESCE(t.driver_id, t.created_by) = v_driver_id
          AND t.category IN ('sale', 'sale_return', 'customer_payment')
          AND t.created_at >= (v_month_start::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
          AND t.created_at < ((v_today + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
    ) scoped;

    -- Prorated targets for today and full month
    v_today_rev_target := public.get_prorated_kpi_target('Revenue', v_today, v_today, v_driver_id);
    v_today_col_target := public.get_prorated_kpi_target('Collections', v_today, v_today, v_driver_id);
    v_month_rev_target := public.get_prorated_kpi_target('Revenue', v_month_start, v_month_end, v_driver_id);
    v_month_col_target := public.get_prorated_kpi_target('Collections', v_month_start, v_month_end, v_driver_id);

    -- Active exceptional period (non-exact-calendar-month covering v_today)
    SELECT jsonb_build_object(
        'metric_type', ex.metric_type,
        'start_date', ex.start_date,
        'end_date', ex.end_date,
        'target_value', ROUND(ex.target_value, 2),
        'duration_days', ex.dur_days,
        'actual_value', ROUND(COALESCE((
            SELECT SUM(
                CASE
                    WHEN ex.metric_type = 'Revenue' THEN
                        CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0)
                             WHEN t.category = 'sale_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END
                    ELSE
                        CASE WHEN t.category = 'sale' THEN COALESCE(t.amount_paid, 0)
                             WHEN t.category = 'sale_return' THEN -COALESCE(t.amount_paid, 0)
                             WHEN t.category = 'customer_payment' THEN COALESCE(t.total_amount, 0) ELSE 0 END
                END
            )
            FROM public.transactions t
            WHERE COALESCE(t.is_cancelled, false) = false
              AND COALESCE(t.driver_id, t.created_by) = v_driver_id
              AND t.category IN ('sale', 'sale_return', 'customer_payment')
              AND t.created_at >= (ex.start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
              AND t.created_at < ((ex.end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers')
        ), 0), 2)
    )
    INTO v_active_exception
    FROM (
        SELECT
            kt.metric_type,
            kt.start_date,
            kt.end_date,
            kt.target_value,
            ((kt.end_date - kt.start_date) + 1)::INT AS dur_days,
            kt.updated_at
        FROM public.kpi_targets kt
        WHERE kt.driver_id = v_driver_id
          AND kt.target_value > 0
          AND v_today BETWEEN kt.start_date AND kt.end_date
          AND NOT (
              EXTRACT(DAY FROM kt.start_date) = 1
              AND kt.end_date = (date_trunc('month', kt.start_date) + INTERVAL '1 month - 1 day')::DATE
          )
        ORDER BY ((kt.end_date - kt.start_date) + 1) ASC, kt.updated_at DESC
        LIMIT 1
    ) ex;

    -- 12-month history + targets for active year
    WITH hist AS (
        SELECT * FROM public.get_driver_monthly_kpi_history(v_driver_id, v_year)
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'month_num', h.month_num,
        'revenue_actual', h.revenue,
        'collections_actual', h.collections,
        'revenue_target', public.get_prorated_kpi_target(
            'Revenue',
            make_date(v_year, h.month_num, 1),
            (make_date(v_year, h.month_num, 1) + INTERVAL '1 month - 1 day')::DATE,
            v_driver_id
        ),
        'collections_target', public.get_prorated_kpi_target(
            'Collections',
            make_date(v_year, h.month_num, 1),
            (make_date(v_year, h.month_num, 1) + INTERVAL '1 month - 1 day')::DATE,
            v_driver_id
        )
    ) ORDER BY h.month_num ASC), '[]'::jsonb)
    INTO v_monthly_breakdown
    FROM hist h;

    RETURN jsonb_build_object(
        'driver_id', v_driver_id,
        'as_of_date', v_today,
        'year', v_year,
        'has_any_target', v_has_any_target,
        'has_active_month_target', (v_month_rev_target > 0 OR v_month_col_target > 0 OR v_active_exception IS NOT NULL),
        'days_in_month', v_days_in_month,
        'days_elapsed', v_days_elapsed,
        'days_remaining', v_days_remaining,
        'revenue', jsonb_build_object(
            'today_actual', v_today_rev,
            'today_target', v_today_rev_target,
            'month_actual', v_month_rev,
            'month_target', v_month_rev_target
        ),
        'collections', jsonb_build_object(
            'today_actual', v_today_col,
            'today_target', v_today_col_target,
            'month_actual', v_month_col,
            'month_target', v_month_col_target
        ),
        'active_exception', v_active_exception,
        'monthly_breakdown', v_monthly_breakdown
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_driver_kpi_progress(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_driver_kpi_progress(uuid, date) TO authenticated;
