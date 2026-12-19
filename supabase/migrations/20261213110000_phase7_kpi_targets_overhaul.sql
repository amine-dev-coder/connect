-- Phase 7: KPI Targets Overhaul
-- 1. Harden public.kpi_targets with CHECK constraints and unique period index.
-- 2. Refactor get_monthly_kpi_history(p_year) into a single-pass grouped SQL query
--    returning both current-year (Réalisé N) and previous-year (Réalisé N-1) metrics.
-- 3. Add get_prorated_kpi_target(p_metric_type, p_start_date, p_end_date) where
--    shorter/exceptional periods override overlapping days of monthly targets.

-- =====================================================================
-- 1. TABLE INTEGRITY CONSTRAINTS ON public.kpi_targets
-- =====================================================================
DO $$
BEGIN
    -- Defensive cleanup of any invalid/duplicate rows before applying constraints
    DELETE FROM public.kpi_targets a
    USING public.kpi_targets b
    WHERE a.id <> b.id
      AND a.metric_type = b.metric_type
      AND a.start_date = b.start_date
      AND a.end_date = b.end_date
      AND (a.updated_at < b.updated_at OR (a.updated_at = b.updated_at AND a.id < b.id));

    UPDATE public.kpi_targets SET target_value = 0 WHERE target_value < 0;
    UPDATE public.kpi_targets SET end_date = start_date WHERE end_date < start_date;
END $$;

ALTER TABLE public.kpi_targets
    DROP CONSTRAINT IF EXISTS kpi_targets_date_range_check,
    DROP CONSTRAINT IF EXISTS kpi_targets_value_nonnegative_check,
    DROP CONSTRAINT IF EXISTS kpi_targets_metric_type_check,
    DROP CONSTRAINT IF EXISTS uq_kpi_targets_metric_period;

ALTER TABLE public.kpi_targets
    ADD CONSTRAINT kpi_targets_date_range_check CHECK (end_date >= start_date),
    ADD CONSTRAINT kpi_targets_value_nonnegative_check CHECK (target_value >= 0),
    ADD CONSTRAINT kpi_targets_metric_type_check CHECK (metric_type IN ('Revenue', 'NetProfit')),
    ADD CONSTRAINT uq_kpi_targets_metric_period UNIQUE (metric_type, start_date, end_date);

-- =====================================================================
-- 2. SINGLE-PASS get_monthly_kpi_history(p_year) (N and N-1)
-- =====================================================================
DROP FUNCTION IF EXISTS public.get_monthly_kpi_history(integer);

CREATE OR REPLACE FUNCTION public.get_monthly_kpi_history(p_year integer)
RETURNS TABLE(
    month_num integer,
    revenue numeric,
    net_profit numeric,
    prev_revenue numeric,
    prev_net_profit numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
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
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'sale'), 0), 2) AS gross_sales,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'sale_return'), 0), 2) AS sales_returns,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND t.source = 'inventory'), 0), 2) AS inv_gains,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND COALESCE(t.source, '') NOT IN ('inventory', 'return_variance')), 0), 2) AS other_inc,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'income' AND t.source = 'return_variance'), 0), 2) AS cust_ret_fees,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'expense' AND t.source = 'inventory'), 0), 2) AS inv_losses,
            ROUND(COALESCE(SUM(t.total_amount) FILTER (WHERE t.category = 'expense' AND t.source = 'return_variance'), 0), 2) AS supp_ret_var
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
          AND t.category IN ('sale', 'sale_return', 'income', 'expense')
        GROUP BY 1, 2
    ),
    cogs_agg AS (
        SELECT
            EXTRACT(YEAR FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM t.created_at AT TIME ZONE 'Africa/Algiers')::INT AS mo,
            ROUND(COALESCE(SUM(COALESCE(ti.fifo_actual_cogs, 0)) FILTER (WHERE t.category = 'sale'), 0), 2) AS gross_cogs,
            ROUND(COALESCE(SUM(COALESCE(ti.fifo_actual_cogs, 0)) FILTER (WHERE t.category = 'sale_return'), 0), 2) AS returns_cogs
        FROM public.transaction_items ti
        JOIN public.transactions t ON ti.transaction_id = t.id
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.category IN ('sale', 'sale_return')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
        GROUP BY 1, 2
    ),
    cash_agg AS (
        SELECT
            EXTRACT(YEAR FROM ct.timestamp AT TIME ZONE 'Africa/Algiers')::INT AS yr,
            EXTRACT(MONTH FROM ct.timestamp AT TIME ZONE 'Africa/Algiers')::INT AS mo,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.category = 'surplus' AND ct.title LIKE 'Ajustement:%'), 0), 2) AS reg_surpluses,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.category = 'expense' AND ct.title LIKE 'Ajustement:%'), 0), 2) AS reg_shortages,
            ROUND(COALESCE(SUM(ct.amount) FILTER (WHERE ct.type = 'expense'), 0), 2) AS op_expenses
        FROM public.cash_transactions ct
        WHERE ct.timestamp >= v_utc_start
          AND ct.timestamp < v_utc_end
          AND NOT EXISTS (
              SELECT 1 FROM public.cash_transactions rev
              WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
          )
        GROUP BY 1, 2
    ),
    monthly_calc AS (
        SELECT
            y.yr,
            m.m AS mo,
            ROUND(COALESCE(tx.gross_sales, 0) - COALESCE(tx.sales_returns, 0), 2) AS net_sales,
            ROUND(
                (
                    COALESCE(tx.gross_sales, 0) - COALESCE(tx.sales_returns, 0)
                    + COALESCE(tx.cust_ret_fees, 0)
                    + COALESCE(tx.inv_gains, 0)
                    + COALESCE(ca.reg_surpluses, 0)
                    + COALESCE(tx.other_inc, 0)
                )
                - (COALESCE(cg.gross_cogs, 0) - COALESCE(cg.returns_cogs, 0))
                - (
                    COALESCE(tx.inv_losses, 0)
                    + COALESCE(ca.reg_shortages, 0)
                    + COALESCE(tx.supp_ret_var, 0)
                    + COALESCE(ca.op_expenses, 0)
                ),
                2
            ) AS net_profit_val
        FROM months m
        CROSS JOIN (VALUES (p_year), (p_year - 1)) AS y(yr)
        LEFT JOIN tx_agg tx ON tx.yr = y.yr AND tx.mo = m.m
        LEFT JOIN cogs_agg cg ON cg.yr = y.yr AND cg.mo = m.m
        LEFT JOIN cash_agg ca ON ca.yr = y.yr AND ca.mo = m.m
    )
    SELECT
        m.m AS month_num,
        COALESCE(cur.net_sales, 0.00) AS revenue,
        COALESCE(cur.net_profit_val, 0.00) AS net_profit,
        COALESCE(prv.net_sales, 0.00) AS prev_revenue,
        COALESCE(prv.net_profit_val, 0.00) AS prev_net_profit
    FROM months m
    LEFT JOIN monthly_calc cur ON cur.yr = p_year AND cur.mo = m.m
    LEFT JOIN monthly_calc prv ON prv.yr = (p_year - 1) AND prv.mo = m.m
    ORDER BY m.m ASC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_monthly_kpi_history(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_monthly_kpi_history(integer) TO authenticated;

-- =====================================================================
-- 3. SERVER-SIDE EXCEPTION-OVERRIDE TARGET PRORATION RPC
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_prorated_kpi_target(
    p_metric_type text,
    p_start_date date,
    p_end_date date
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
BEGIN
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
                -- Shorter (more specific / exceptional) targets override broader monthly ones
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

REVOKE ALL ON FUNCTION public.get_prorated_kpi_target(text, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_prorated_kpi_target(text, date, date) TO authenticated;
