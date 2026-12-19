-- Phase 10: Executive Sales History (Historique des Ventes) Overhaul
-- 1. Appends driver_name and created_by_name to public.transactions_with_parties view
--    (fixing DriverName = "Aucun" in TransactionDetailsWindow and avoiding full profiles scans).
-- 2. Adds public.get_sales_history_workspace RPC for server-side pagination, Africa/Algiers
--    date filtering, multi-criteria filtering (search/#FAC, status, payment method, source,
--    driver), single-pass active/cancelled KPI summary metrics, and pre-hydrated line items
--    + pre_order_id + driver dropdown list.

-- =====================================================================
-- 1. EXTEND public.transactions_with_parties (APPEND COLUMNS ONLY)
-- =====================================================================
CREATE OR REPLACE VIEW public.transactions_with_parties AS
SELECT
    t.id,
    t.category,
    t.party_id,
    t.party_type,
    t.total_amount,
    t.amount_paid,
    t.debt_before,
    t.debt_after,
    t.created_by,
    t.driver_id,
    t.source,
    t.notes,
    t.discount,
    t.order_id,
    t.payment_method,
    t.created_at,
    t.parent_transaction_id,
    t.is_cancelled,
    t.cancelled_at,
    t.cancelled_by,
    t.cancellation_reason,
    t.expense_category_id,
    t.cash_register_id,
    COALESCE((
        SELECT SUM(ti.quantity::numeric * ti.unit_price)
        FROM public.transaction_items ti
        WHERE ti.transaction_id = t.id
    ), 0::numeric) AS gross_line_total,
    COALESCE(p.name, s.name) AS party_name,
    COALESCE(p.phone, s.phone) AS party_phone,
    CASE
        WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
        WHEN t.category = 'sale'::text THEN ROUND(COALESCE(t.total_amount, 0::numeric) + COALESCE(t.discount, 0::numeric), 2)
        WHEN t.category = 'sale_return'::text THEN -ROUND(COALESCE(t.total_amount, 0::numeric), 2)
        ELSE COALESCE(t.total_amount, 0::numeric)
    END AS gross_revenue,
    CASE
        WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
        WHEN t.category = 'sale'::text THEN ROUND(COALESCE(t.total_amount, 0::numeric), 2)
        WHEN t.category = 'sale_return'::text THEN -ROUND(COALESCE(t.total_amount, 0::numeric), 2)
        ELSE COALESCE(t.total_amount, 0::numeric)
    END AS net_revenue,
    d.name AS driver_name,
    cb.name AS created_by_name
FROM public.transactions t
LEFT JOIN public.profiles p ON t.party_id = p.id AND t.party_type = 'customer'::text
LEFT JOIN public.profiles s ON t.party_id = s.id AND t.party_type = 'supplier'::text AND s.role = 'supplier'::text
LEFT JOIN public.profiles d ON t.driver_id = d.id
LEFT JOIN public.profiles cb ON t.created_by = cb.id;

-- =====================================================================
-- 2. SERVER-SIDE SALES HISTORY WORKSPACE RPC
-- =====================================================================
CREATE OR REPLACE FUNCTION public.get_sales_history_workspace(
    p_category text DEFAULT 'sale'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_driver_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_drivers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'sale')) IN ('sale', 'sale_return', 'customer_payment')
            THEN LOWER(p_category)
        ELSE 'sale'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    -- Single-pass filtered dataset for sales-side categories
    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            t.source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'sale_return' THEN 'Validé'
                WHEN t.category = 'customer_payment' THEN 'Encaissé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (p_driver_id IS NULL OR t.driver_id = p_driver_id)
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Vente Bureau (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_sale')
              OR (v_source = 'Vente Directe Mobile' AND LOWER(COALESCE(t.source, '')) = 'direct_sale')
              OR (v_source = 'Commande Mobile' AND LOWER(COALESCE(t.source, '')) IN ('order', 'mobile_order'))
              OR (v_source = 'Encaissement Manuel' AND LOWER(COALESCE(t.source, '')) = 'manual_payment')
              OR (v_source = 'Avoir / Retour' AND (LOWER(COALESCE(t.source, '')) LIKE '%avoir%' OR LOWER(COALESCE(t.source, '')) LIKE '%return%'))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#FAC-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AV-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAI-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'net_ca', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0)
                          - COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'sales_collected_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'sales_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND NOT is_cancelled),
                'cancelled_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND is_cancelled),
                'cancelled_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', dr.id, 'name', COALESCE(dr.name, dr.email, 'Livreur'))
        ORDER BY COALESCE(dr.name, dr.email)
    ), '[]'::jsonb)
    INTO v_drivers
    FROM public.profiles dr
    WHERE dr.role IN ('driver', 'admin')
      AND (
          dr.role = 'driver'
          OR EXISTS (
              SELECT 1 FROM public.transactions t_d
              WHERE t_d.driver_id = dr.id
                AND t_d.category IN ('sale', 'sale_return', 'customer_payment')
          )
      );

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'drivers', v_drivers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated;
