-- ============================================================================
-- Migration: Admin-Only Paginated Sales Details Workspace RPC
-- Fixes:
--   1. Eliminates unbounded SELECT * from transactions_with_parties + profiles pull.
--   2. Excludes cancelled returns/sales by default (fixes 250 DA mismatch) and
--      uses total_amount + discount for gross sales (respects line discounts).
--   3. Aligns period boundaries to Africa/Algiers [start, end + 1 day) and
--      reconciles 100% with get_sales_analytics, get_profit_and_loss, and
--      get_dashboard_master_kpi.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_sales_detail_workspace(
    p_start_date date DEFAULT NULL,
    p_end_date date DEFAULT NULL,
    p_category text DEFAULT 'all',
    p_search text DEFAULT NULL,
    p_include_cancelled boolean DEFAULT false,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 30
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_cat TEXT := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_category, '')), ''), 'all'));
    v_search TEXT := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_include_cancelled BOOLEAN := COALESCE(p_include_cancelled, false);
    v_page INT := GREATEST(1, COALESCE(p_page, 1));
    v_page_size INT := LEAST(GREATEST(1, COALESCE(p_page_size, 30)), 200);
    v_offset INT := (v_page - 1) * v_page_size;

    v_gross_sales NUMERIC(15,2) := 0;
    v_discounts NUMERIC(15,2) := 0;
    v_returns NUMERIC(15,2) := 0;
    v_net_sales NUMERIC(15,2) := 0;
    v_collected NUMERIC(15,2) := 0;
    v_credit NUMERIC(15,2) := 0;
    v_fifo_cogs NUMERIC(15,2) := 0;
    v_gross_margin NUMERIC(15,2) := 0;
    v_sales_count INT := 0;
    v_returns_count INT := 0;
    v_cancelled_count INT := 0;

    v_total_count INT := 0;
    v_items JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    -- Period KPIs over ACTIVE (is_cancelled = false) sales and returns only
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.discount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(t.total_amount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) WHEN t.category = 'sale_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.amount_paid, 0) WHEN t.category = 'sale_return' THEN -COALESCE(t.amount_paid, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        COUNT(*) FILTER (WHERE t.category = 'sale' AND COALESCE(t.is_cancelled, false) = false)::INT,
        COUNT(*) FILTER (WHERE t.category = 'sale_return' AND COALESCE(t.is_cancelled, false) = false)::INT,
        COUNT(*) FILTER (WHERE COALESCE(t.is_cancelled, false) = true)::INT
    INTO
        v_gross_sales,
        v_discounts,
        v_returns,
        v_net_sales,
        v_collected,
        v_sales_count,
        v_returns_count,
        v_cancelled_count
    FROM public.transactions t
    WHERE t.category IN ('sale', 'sale_return')
      AND t.created_at >= v_utc_start
      AND t.created_at < v_utc_end;

    v_credit := ROUND(v_net_sales - v_collected, 2);

    SELECT ROUND(COALESCE(SUM(
        CASE
            WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0)
            WHEN t.category = 'sale_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
            ELSE 0
        END
    ), 0), 2)
    INTO v_fifo_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON t.id = ti.transaction_id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start
      AND t.created_at < v_utc_end;

    v_gross_margin := ROUND(v_net_sales - v_fifo_cogs, 2);

    -- Filtered & paginated transaction rows
    WITH base AS (
        SELECT
            t.id,
            CASE t.category
                WHEN 'sale' THEN '#FAC-'
                ELSE '#AVR-'
            END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)) AS doc_ref,
            t.category,
            t.source,
            t.party_id,
            COALESCE(p.name, 'Client Comptoir') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            t.created_by,
            COALESCE(cb.name, d.name, 'Système') AS created_by_name,
            t.driver_id,
            COALESCE(d.name, '') AS driver_name,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            ROUND(COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0), 2) AS gross_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            CASE
                WHEN t.category = 'sale'
                    THEN GREATEST(0, ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                ELSE 0.00
            END AS remaining_amount,
            COALESCE(t.payment_method, 'cash') AS payment_method,
            t.notes,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancellation_reason,
            t.created_at,
            COALESCE((
                SELECT ROUND(SUM(COALESCE(ti.fifo_actual_cogs, 0)), 2)
                FROM public.transaction_items ti
                WHERE ti.transaction_id = t.id
            ), 0.00) AS fifo_cogs,
            COALESCE((
                SELECT COUNT(*)::INT
                FROM public.transaction_items ti
                WHERE ti.transaction_id = t.id
            ), 0) AS items_count
        FROM public.transactions t
        LEFT JOIN public.profiles p ON p.id = t.party_id
        LEFT JOIN public.profiles cb ON cb.id = t.created_by
        LEFT JOIN public.profiles d ON d.id = t.driver_id
        WHERE t.category IN ('sale', 'sale_return')
          AND t.created_at >= v_utc_start
          AND t.created_at < v_utc_end
          AND (v_include_cancelled OR COALESCE(t.is_cancelled, false) = false)
          AND (v_cat = 'all' OR t.category = v_cat)
          AND (
              v_search IS NULL
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(cb.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR (CASE t.category WHEN 'sale' THEN '#FAC-' ELSE '#AVR-' END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR t.id::text ILIKE '%' || v_search || '%'
          )
    ),
    paged AS (
        SELECT *
        FROM base
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (SELECT COUNT(*)::INT FROM base),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'doc_ref', p.doc_ref,
                    'category', p.category,
                    'source', p.source,
                    'party_id', p.party_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'created_by', p.created_by,
                    'created_by_name', p.created_by_name,
                    'driver_id', p.driver_id,
                    'driver_name', p.driver_name,
                    'total_amount', p.total_amount,
                    'discount', p.discount,
                    'gross_amount', p.gross_amount,
                    'amount_paid', p.amount_paid,
                    'remaining_amount', p.remaining_amount,
                    'payment_method', p.payment_method,
                    'notes', p.notes,
                    'is_cancelled', p.is_cancelled,
                    'cancellation_reason', p.cancellation_reason,
                    'fifo_cogs', p.fifo_cogs,
                    'margin', CASE
                        WHEN p.category = 'sale' THEN ROUND(p.total_amount - p.fifo_cogs, 2)
                        ELSE ROUND(-(p.total_amount - p.fifo_cogs), 2)
                    END,
                    'items_count', p.items_count,
                    'created_at', p.created_at
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_total_count, v_items;

    RETURN jsonb_build_object(
        'summary', jsonb_build_object(
            'gross_sales', v_gross_sales,
            'discounts', v_discounts,
            'returns', v_returns,
            'net_sales', v_net_sales,
            'collected', v_collected,
            'credit', v_credit,
            'fifo_cogs', v_fifo_cogs,
            'gross_margin', v_gross_margin,
            'sales_count', v_sales_count,
            'returns_count', v_returns_count,
            'cancelled_count', v_cancelled_count
        ),
        'total_count', v_total_count,
        'page', v_page,
        'page_size', v_page_size,
        'has_more', (v_offset + v_page_size) < v_total_count,
        'items', v_items
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_sales_detail_workspace(date, date, text, text, boolean, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_sales_detail_workspace(date, date, text, text, boolean, integer, integer) TO authenticated, service_role;
