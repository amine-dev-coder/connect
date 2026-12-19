-- Fix get_analytics_liquidity: cash_registers uses "date" / "created_at" (no opened_at column)

CREATE OR REPLACE FUNCTION public.get_analytics_liquidity(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_account_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_result JSONB;
    v_interval TEXT;
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
BEGIN
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    WITH register_balances AS (
        SELECT
            cr.id,
            COALESCE(cr.type, 'driver') AS register_type,
            COALESCE(cr.is_closed, false) AS is_closed,
            COALESCE(pr.name, CASE WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin' ELSE 'Livreur' END) AS owner_name,
            COALESCE(cr.opening_balance, 0) AS opening_balance,
            ROUND(COALESCE(cr.opening_balance, 0) + COALESCE((
                SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id
            ), 0), 2) AS live_balance
        FROM public.cash_registers cr
        LEFT JOIN public.profiles pr ON cr.driver_id = pr.id
        WHERE (p_target_account_id IS NULL OR cr.id = p_target_account_id OR cr.driver_id = p_target_account_id)
    ),
    open_totals AS (
        SELECT
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed), 0) AS total_liq,
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed AND register_type = 'admin'), 0) AS admin_bal,
            COALESCE(SUM(live_balance) FILTER (WHERE NOT is_closed AND register_type != 'admin'), 0) AS drivers_bal,
            COUNT(*) FILTER (WHERE NOT is_closed AND register_type != 'admin')::INT AS open_drivers
        FROM register_balances
    ),
    daily_cash_flows AS (
        SELECT d_date, SUM(delta) AS daily_net
        FROM (
            SELECT
                COALESCE(cr.date, (cr.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS d_date,
                COALESCE(cr.opening_balance, 0) AS delta
            FROM public.cash_registers cr
            WHERE COALESCE(cr.opening_balance, 0) <> 0
              AND (p_target_account_id IS NULL OR cr.id = p_target_account_id OR cr.driver_id = p_target_account_id)

            UNION ALL

            SELECT
                (t.timestamp AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END AS delta
            FROM public.cash_transactions t
            LEFT JOIN public.cash_registers r ON t.register_id = r.id
            WHERE (p_target_account_id IS NULL OR t.register_id = p_target_account_id OR r.driver_id = p_target_account_id)
        ) flows
        GROUP BY 1
    ),
    buckets AS (
        SELECT
            gs::DATE AS bucket_date,
            ((gs::DATE + v_step) - INTERVAL '1 day')::DATE AS bucket_close_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    line_series AS (
        SELECT
            b.bucket_date,
            ROUND((SELECT total_liq FROM open_totals) - COALESCE((
                SELECT SUM(f.daily_net)
                FROM daily_cash_flows f
                WHERE f.d_date > b.bucket_close_date
            ), 0), 2) AS balance
        FROM buckets b
    )
    SELECT jsonb_build_object(
        'summary', (
            SELECT jsonb_build_object(
                'total_liquidity', total_liq,
                'admin_balance', admin_bal,
                'drivers_balance', drivers_bal,
                'open_driver_count', open_drivers
            )
            FROM open_totals
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', bucket_date, 'balance', balance) ORDER BY bucket_date ASC)
            FROM line_series
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'balance', balance))
            FROM (
                SELECT
                    CASE
                        WHEN register_type = 'admin' THEN owner_name || ' (Admin)'
                        ELSE owner_name
                    END AS label,
                    ROUND(SUM(live_balance), 2) AS balance
                FROM register_balances
                WHERE NOT is_closed AND live_balance > 0
                GROUP BY 1
                ORDER BY balance DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),
        'active_registers', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'label', owner_name,
                'register_type', CASE WHEN register_type = 'admin' THEN 'Caisse Admin' ELSE 'Caisse Livreur' END,
                'opening_balance', opening_balance,
                'balance', live_balance
            ) ORDER BY live_balance DESC)
            FROM register_balances
            WHERE NOT is_closed
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_analytics_liquidity(date, date, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_analytics_liquidity(date, date, text, uuid) TO authenticated;
