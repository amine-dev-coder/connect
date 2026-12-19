-- ============================================================================
-- Migration: Admin-Only Paginated Purchase Details Workspace & Line/FIFO Drill-Down
-- Fixes:
--   1. Eliminates unbounded SELECT * from transactions_with_parties + profiles pull.
--   2. Excludes cancelled purchases/returns by default and computes Gross Purchases
--      as total_amount + discount (respecting line discounts).
--   3. Trims stray whitespace/newlines from supplier names and aligns period bounds
--      to Africa/Algiers [start, end + 1 day), matching get_purchases_analytics & KPIs.
--   4. Adds get_purchase_transaction_details for line items + FIFO batch status.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_purchase_detail_workspace(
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

    v_gross_purchases NUMERIC(15,2) := 0;
    v_discounts NUMERIC(15,2) := 0;
    v_returns NUMERIC(15,2) := 0;
    v_net_purchases NUMERIC(15,2) := 0;
    v_paid NUMERIC(15,2) := 0;
    v_credit NUMERIC(15,2) := 0;
    v_purchases_count INT := 0;
    v_returns_count INT := 0;
    v_cancelled_count INT := 0;

    v_total_count INT := 0;
    v_items JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.discount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase_return' THEN COALESCE(t.total_amount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) WHEN t.category = 'purchase_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.amount_paid, 0) WHEN t.category = 'purchase_return' THEN -COALESCE(t.amount_paid, 0) ELSE 0 END)
            FILTER (WHERE COALESCE(t.is_cancelled, false) = false), 0), 2),
        COUNT(*) FILTER (WHERE t.category = 'purchase' AND COALESCE(t.is_cancelled, false) = false)::INT,
        COUNT(*) FILTER (WHERE t.category = 'purchase_return' AND COALESCE(t.is_cancelled, false) = false)::INT,
        COUNT(*) FILTER (WHERE COALESCE(t.is_cancelled, false) = true)::INT
    INTO
        v_gross_purchases,
        v_discounts,
        v_returns,
        v_net_purchases,
        v_paid,
        v_purchases_count,
        v_returns_count,
        v_cancelled_count
    FROM public.transactions t
    WHERE t.category IN ('purchase', 'purchase_return')
      AND t.created_at >= v_utc_start
      AND t.created_at < v_utc_end;

    v_credit := ROUND(v_net_purchases - v_paid, 2);

    WITH base AS (
        SELECT
            t.id,
            CASE t.category
                WHEN 'purchase' THEN '#ACH-'
                ELSE '#AVF-'
            END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)) AS doc_ref,
            t.category,
            t.source,
            t.party_id,
            COALESCE(NULLIF(BTRIM(REGEXP_REPLACE(COALESCE(p.name, ''), '\s+', ' ', 'g')), ''), 'Fournisseur') AS party_name,
            COALESCE(BTRIM(p.phone), '') AS party_phone,
            t.created_by,
            COALESCE(NULLIF(BTRIM(REGEXP_REPLACE(COALESCE(cb.name, d.name, ''), '\s+', ' ', 'g')), ''), 'Système') AS created_by_name,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            ROUND(COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0), 2) AS gross_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            CASE
                WHEN t.category = 'purchase'
                    THEN GREATEST(0, ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2))
                ELSE 0.00
            END AS remaining_amount,
            COALESCE(t.payment_method, 'cash') AS payment_method,
            t.notes,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancellation_reason,
            t.created_at,
            COALESCE((
                SELECT COUNT(*)::INT
                FROM public.transaction_items ti
                WHERE ti.transaction_id = t.id
            ), 0) AS items_count
        FROM public.transactions t
        LEFT JOIN public.profiles p ON p.id = t.party_id
        LEFT JOIN public.profiles cb ON cb.id = t.created_by
        LEFT JOIN public.profiles d ON d.id = t.driver_id
        WHERE t.category IN ('purchase', 'purchase_return')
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
              OR (CASE t.category WHEN 'purchase' THEN '#ACH-' ELSE '#AVF-' END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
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
                    'total_amount', p.total_amount,
                    'discount', p.discount,
                    'gross_amount', p.gross_amount,
                    'amount_paid', p.amount_paid,
                    'remaining_amount', p.remaining_amount,
                    'payment_method', p.payment_method,
                    'notes', p.notes,
                    'is_cancelled', p.is_cancelled,
                    'cancellation_reason', p.cancellation_reason,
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
            'gross_purchases', v_gross_purchases,
            'discounts', v_discounts,
            'returns', v_returns,
            'net_purchases', v_net_purchases,
            'paid', v_paid,
            'credit', v_credit,
            'purchases_count', v_purchases_count,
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

REVOKE ALL ON FUNCTION public.get_purchase_detail_workspace(date, date, text, text, boolean, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_detail_workspace(date, date, text, text, boolean, integer, integer) TO authenticated, service_role;

-- 2. Drill-down RPC for a single purchase / supplier return: line items + FIFO batch state
CREATE OR REPLACE FUNCTION public.get_purchase_transaction_details(p_transaction_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_lines JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', ti.id,
            'product_id', ti.product_id,
            'product_name', COALESCE(ti.product_name, 'Produit'),
            'product_brand', COALESCE(ti.product_brand, ''),
            'product_reference', COALESCE(ti.product_reference, ''),
            'quantity', ti.quantity,
            'unit_price', ROUND(COALESCE(ti.unit_price, 0), 2),
            'discount_percent', ROUND(COALESCE(ti.discount_percent, 0), 2),
            'total_price', ROUND(COALESCE(ti.total_price, 0), 2),
            'fifo_actual_cogs', ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2),
            'batch_id', ib.id,
            'batch_original_qty', ib.original_quantity,
            'batch_remaining_qty', ib.remaining_quantity,
            'batch_unit_cost', ib.unit_cost,
            'batch_absorbed_deficit_qty', COALESCE(ib.absorbed_deficit_quantity, 0)
        )
        ORDER BY ti.id ASC
    ), '[]'::jsonb)
    INTO v_lines
    FROM public.transaction_items ti
    LEFT JOIN public.inventory_batches ib ON ib.transaction_item_id = ti.id
    WHERE ti.transaction_id = p_transaction_id;

    RETURN jsonb_build_object('lines', v_lines);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_purchase_transaction_details(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_transaction_details(uuid) TO authenticated, service_role;
