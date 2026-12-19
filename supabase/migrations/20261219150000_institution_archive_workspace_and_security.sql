-- ============================================================================
-- Migration: Institution Archive Workspace RPC & View Security Hardening
-- Fixes:
--   1. Set security_invoker = true on public.transactions_with_parties and
--      REVOKE ALL privileges from PUBLIC and anon (preventing RLS bypass).
--   2. Create Admin-only get_institution_archive_workspace(...) RPC unifying
--      transactions, cash expenses (#DEP-), stock adjustments (#AJU-), optional
--      Devis (#PRO-) / Bons de Cmd (#BC-), accurate French doc refs & status,
--      COALESCE(driver_id, created_by) operator filter, Africa/Algiers [start,
--      end + 1 day) date bounds, escaped ILIKE search, and hidden cancelled /
--      internal FIFO variance entries by default.
--   3. Create Admin-only get_archive_entry_details(uuid, text) RPC for drill-down
--      bottom sheets without direct client table/view SELECT * pulls.
-- ============================================================================

-- 1. Lock down transactions_with_parties view
ALTER VIEW public.transactions_with_parties SET (security_invoker = true);
REVOKE ALL ON public.transactions_with_parties FROM PUBLIC, anon;
GRANT SELECT ON public.transactions_with_parties TO authenticated, service_role;

-- 2. Admin-only paginated Institution Archive workspace RPC
CREATE OR REPLACE FUNCTION public.get_institution_archive_workspace(
    p_category text DEFAULT 'all'::text,
    p_operator_id uuid DEFAULT NULL::uuid,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_include_cancelled boolean DEFAULT false,
    p_include_internal boolean DEFAULT false,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 40
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_category TEXT;
    v_search TEXT;
    v_search_escaped TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count BIGINT := 0;
    v_items JSONB := '[]'::jsonb;
    v_operators JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    v_category := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_category, '')), ''), 'all'));
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    IF v_search IS NOT NULL THEN
        v_search_escaped := regexp_replace(v_search, '([%_\\])', '\\\1', 'g');
    END IF;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 40), 1), 100);
    v_offset := (v_page - 1) * v_page_size;

    WITH raw_unified AS (
        -- A. Core ledger transactions
        SELECT
            t.id,
            'transaction'::text AS entry_table,
            CASE
                WHEN t.category = 'sale' THEN 'sale'
                WHEN t.category = 'purchase' THEN 'purchase'
                WHEN t.category = 'sale_return' THEN 'sale_return'
                WHEN t.category = 'purchase_return' THEN 'purchase_return'
                WHEN t.category IN ('customer_payment', 'payment') THEN 'customer_payment'
                WHEN t.category = 'supplier_payment' THEN 'supplier_payment'
                WHEN t.category IN ('income', 'expense') AND COALESCE(t.source, '') = 'inventory' THEN 'stock_adjustment'
                WHEN COALESCE(t.source, '') IN ('cogs_variance', 'return_variance') THEN 'internal_fifo'
                WHEN t.category = 'expense' THEN 'expense'
                ELSE 'income'
            END AS doc_kind,
            t.category AS raw_category,
            NULLIF(BTRIM(COALESCE(t.source, '')), '') AS source,
            CASE
                WHEN t.category = 'sale' THEN '#FAC-'
                WHEN t.category = 'purchase' THEN '#ACH-'
                WHEN t.category = 'sale_return' THEN '#AVR-'
                WHEN t.category = 'purchase_return' THEN '#AVF-'
                WHEN t.category IN ('customer_payment', 'payment') THEN '#PAI-'
                WHEN t.category = 'supplier_payment' THEN '#PAF-'
                WHEN t.category IN ('income', 'expense') AND COALESCE(t.source, '') = 'inventory' THEN '#AJU-'
                WHEN COALESCE(t.source, '') IN ('cogs_variance', 'return_variance') THEN '#REG-'
                WHEN t.category = 'expense' THEN '#DEP-'
                ELSE '#REC-'
            END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)) AS doc_ref,
            CASE
                WHEN NULLIF(BTRIM(COALESCE(p.name, s.name, '')), '') IS NOT NULL
                    THEN BTRIM(COALESCE(p.name, s.name))
                WHEN t.category IN ('income', 'expense') AND COALESCE(t.source, '') = 'inventory'
                    THEN COALESCE(NULLIF(BTRIM(t.notes), ''), CASE WHEN t.category = 'income' THEN 'Surplus inventaire' ELSE 'Perte inventaire' END)
                WHEN COALESCE(t.source, '') = 'cogs_variance'
                    THEN COALESCE(NULLIF(BTRIM(t.notes), ''), 'Régularisation COGS FIFO')
                WHEN COALESCE(t.source, '') = 'return_variance'
                    THEN COALESCE(NULLIF(BTRIM(t.notes), ''), 'Écart avoir FIFO')
                WHEN t.category = 'expense'
                    THEN COALESCE(NULLIF(BTRIM(ec.name), ''), NULLIF(BTRIM(t.notes), ''), 'Dépense')
                ELSE COALESCE(NULLIF(BTRIM(t.notes), ''), 'Opération interne')
            END AS party_name,
            NULLIF(BTRIM(COALESCE(p.phone, s.phone, '')), '') AS party_phone,
            t.party_type,
            COALESCE(t.driver_id, t.created_by) AS operator_id,
            COALESCE(NULLIF(BTRIM(dr.name), ''), NULLIF(BTRIM(cb.name), ''), 'Système') AS operator_name,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            COALESCE(NULLIF(BTRIM(t.payment_method), ''), 'Espèces') AS payment_method,
            t.parent_transaction_id,
            CASE
                WHEN t.parent_transaction_id IS NULL THEN NULL
                WHEN t.category IN ('supplier_payment', 'purchase_return') THEN '#ACH-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                WHEN t.category IN ('customer_payment', 'payment', 'sale_return') THEN '#FAC-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                ELSE UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
            END AS parent_doc_ref,
            CASE
                WHEN cr.id IS NULL THEN NULL
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(regp.name), ''), 'Livreur')
            END AS register_label,
            NULLIF(BTRIM(COALESCE(t.notes, '')), '') AS notes,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            NULLIF(BTRIM(COALESCE(t.cancellation_reason, '')), '') AS cancellation_reason,
            (COALESCE(t.source, '') IN ('cogs_variance', 'return_variance')) AS is_internal,
            (t.category IN ('sale', 'purchase', 'sale_return', 'purchase_return', 'customer_payment', 'payment', 'supplier_payment')) AS is_printable,
            NULL::text AS status_label,
            t.created_at
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id AND t.party_type = 'customer'
        LEFT JOIN public.profiles s ON t.party_id = s.id AND t.party_type = 'supplier' AND s.role = 'supplier'
        LEFT JOIN public.profiles dr ON dr.id = t.driver_id
        LEFT JOIN public.profiles cb ON cb.id = t.created_by
        LEFT JOIN public.expense_categories ec ON ec.id = t.expense_category_id
        LEFT JOIN public.cash_registers cr ON cr.id = t.cash_register_id
        LEFT JOIN public.profiles regp ON regp.id = cr.driver_id

        UNION ALL

        -- B. Cash expenses (#DEP-) without a duplicate transactions row
        SELECT
            ct.id,
            'cash_transaction'::text AS entry_table,
            'expense'::text AS doc_kind,
            'expense'::text AS raw_category,
            'cash_expense'::text AS source,
            '#DEP-' || UPPER(LEFT(REPLACE(ct.id::text, '-', ''), 8)) AS doc_ref,
            CASE
                WHEN NULLIF(BTRIM(ec.name), '') IS NOT NULL AND NULLIF(BTRIM(ct.title), '') IS NOT NULL
                     AND LOWER(BTRIM(ec.name)) != LOWER(BTRIM(ct.title))
                    THEN BTRIM(ec.name) || ' — ' || BTRIM(ct.title)
                ELSE COALESCE(NULLIF(BTRIM(ec.name), ''), NULLIF(BTRIM(ct.title), ''), 'Dépense caisse')
            END AS party_name,
            NULL::text AS party_phone,
            NULL::text AS party_type,
            cr.driver_id AS operator_id,
            COALESCE(NULLIF(BTRIM(pr.name), ''), 'Admin') AS operator_name,
            ROUND(COALESCE(ct.amount, 0), 2) AS total_amount,
            ROUND(COALESCE(ct.amount, 0), 2) AS amount_paid,
            0.00::numeric AS debt_before,
            0.00::numeric AS debt_after,
            'Espèces'::text AS payment_method,
            NULL::uuid AS parent_transaction_id,
            NULL::text AS parent_doc_ref,
            CASE
                WHEN cr.id IS NULL THEN NULL
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(pr.name), ''), 'Livreur')
            END AS register_label,
            NULLIF(BTRIM(COALESCE(ct.title, '')), '') AS notes,
            EXISTS (
                SELECT 1 FROM public.cash_transactions rev
                WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
            ) AS is_cancelled,
            (
                SELECT NULLIF(BTRIM(rev.title), '')
                FROM public.cash_transactions rev
                WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                ORDER BY rev."timestamp" DESC
                LIMIT 1
            ) AS cancellation_reason,
            false AS is_internal,
            false AS is_printable,
            NULL::text AS status_label,
            ct."timestamp" AS created_at
        FROM public.cash_transactions ct
        LEFT JOIN public.expense_categories ec ON ec.id = ct.expense_category_id
        LEFT JOIN public.cash_registers cr ON cr.id = ct.register_id
        LEFT JOIN public.profiles pr ON pr.id = cr.driver_id
        WHERE ct.type = 'expense'
          AND ct.amount > 0
          AND (
              ct.transaction_id IS NULL
              OR NOT EXISTS (SELECT 1 FROM public.transactions t WHERE t.id = ct.transaction_id)
          )

        UNION ALL

        -- C. Unconverted commercial pre-orders (Devis #PRO- & Bons de Commande #BC-)
        SELECT
            po.id,
            'pre_order'::text AS entry_table,
            po.type AS doc_kind,
            po.type AS raw_category,
            'pre_order'::text AS source,
            CASE WHEN po.type = 'bon_commande' THEN '#BC-' ELSE '#PRO-' END
                || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(NULLIF(BTRIM(COALESCE(p.name, s.name, '')), ''), 'Tiers inconnu') AS party_name,
            NULLIF(BTRIM(COALESCE(p.phone, s.phone, '')), '') AS party_phone,
            po.party_type,
            po.created_by AS operator_id,
            COALESCE(NULLIF(BTRIM(cb.name), ''), 'Système') AS operator_name,
            ROUND(COALESCE(po.total_amount, 0), 2) AS total_amount,
            0.00::numeric AS amount_paid,
            0.00::numeric AS debt_before,
            0.00::numeric AS debt_after,
            'Document commercial'::text AS payment_method,
            po.converted_transaction_id AS parent_transaction_id,
            NULL::text AS parent_doc_ref,
            NULL::text AS register_label,
            NULLIF(BTRIM(COALESCE(po.notes, '')), '') AS notes,
            (po.status = 'Annulé') AS is_cancelled,
            NULL::text AS cancellation_reason,
            false AS is_internal,
            true AS is_printable,
            po.status AS status_label,
            po.created_at
        FROM public.pre_orders po
        LEFT JOIN public.profiles p ON po.party_id = p.id AND po.party_type = 'customer'
        LEFT JOIN public.profiles s ON po.party_id = s.id AND po.party_type = 'supplier' AND s.role = 'supplier'
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        WHERE po.type IN ('devis', 'bon_commande')
          AND COALESCE(po.status, 'Brouillon') != 'Converti'
    ),
    scoped AS (
        SELECT *
        FROM raw_unified r
        WHERE (
            (v_category = 'all' AND r.entry_table != 'pre_order')
            OR (v_category = 'avoirs' AND r.doc_kind IN ('sale_return', 'purchase_return'))
            OR (v_category = 'payments' AND r.doc_kind IN ('customer_payment', 'supplier_payment'))
            OR (v_category NOT IN ('all', 'avoirs', 'payments') AND r.doc_kind = v_category)
        )
        AND (p_operator_id IS NULL OR r.operator_id = p_operator_id)
        AND (v_utc_start IS NULL OR r.created_at >= v_utc_start)
        AND (v_utc_end IS NULL OR r.created_at < v_utc_end)
        AND (
            v_search IS NULL
            OR r.doc_ref ILIKE '%' || v_search_escaped || '%' ESCAPE '\'
            OR r.party_name ILIKE '%' || v_search_escaped || '%' ESCAPE '\'
            OR r.operator_name ILIKE '%' || v_search_escaped || '%' ESCAPE '\'
            OR COALESCE(r.notes, '') ILIKE '%' || v_search_escaped || '%' ESCAPE '\'
            OR COALESCE(r.parent_doc_ref, '') ILIKE '%' || v_search_escaped || '%' ESCAPE '\'
        )
    ),
    filtered AS (
        SELECT *
        FROM scoped s
        WHERE (p_include_cancelled OR NOT s.is_cancelled)
          AND (p_include_internal OR NOT s.is_internal)
    ),
    paged AS (
        SELECT *
        FROM filtered f
        ORDER BY f.created_at DESC, f.id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        jsonb_build_object(
            'active_count', COUNT(*) FILTER (WHERE NOT s.is_cancelled AND NOT s.is_internal),
            'active_volume', ROUND(COALESCE(SUM(
                CASE
                    WHEN s.is_cancelled OR s.is_internal THEN 0
                    WHEN s.doc_kind IN ('sale_return', 'purchase_return') THEN -s.total_amount
                    ELSE s.total_amount
                END
            ), 0), 2),
            'cancelled_count', COUNT(*) FILTER (WHERE s.is_cancelled),
            'internal_count', COUNT(*) FILTER (WHERE s.is_internal)
        ),
        (SELECT COUNT(*) FROM filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'entry_table', p.entry_table,
                    'doc_kind', p.doc_kind,
                    'raw_category', p.raw_category,
                    'source', p.source,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_type', p.party_type,
                    'operator_id', p.operator_id,
                    'operator_name', p.operator_name,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'payment_method', p.payment_method,
                    'parent_transaction_id', p.parent_transaction_id,
                    'parent_doc_ref', p.parent_doc_ref,
                    'register_label', p.register_label,
                    'notes', p.notes,
                    'is_cancelled', p.is_cancelled,
                    'cancellation_reason', p.cancellation_reason,
                    'is_internal', p.is_internal,
                    'is_printable', p.is_printable,
                    'status_label', p.status_label,
                    'created_at', p.created_at
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_items
    FROM scoped s;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', pr.id,
            'name', BTRIM(COALESCE(pr.name, pr.email, 'Opérateur')),
            'role', pr.role
        )
        ORDER BY (CASE WHEN pr.role = 'admin' THEN 0 ELSE 1 END) ASC, LOWER(COALESCE(pr.name, '')) ASC
    ), '[]'::jsonb)
    INTO v_operators
    FROM public.profiles pr
    WHERE pr.role IN ('admin', 'driver');

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'items', v_items,
        'operators', v_operators
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_institution_archive_workspace(text, uuid, date, date, text, boolean, boolean, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_institution_archive_workspace(text, uuid, date, date, text, boolean, boolean, integer, integer) TO authenticated, service_role;

-- 3. Admin-only single entry detail RPC (for card tap modal + PDF generation)
CREATE OR REPLACE FUNCTION public.get_archive_entry_details(
    p_entry_id uuid,
    p_entry_table text DEFAULT 'transaction'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_items JSONB := '[]'::jsonb;
    v_discount NUMERIC(15,2) := 0;
    v_valid_until TIMESTAMPTZ := NULL;
BEGIN
    PERFORM public._require_admin_caller();

    IF p_entry_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant requis.';
    END IF;

    IF p_entry_table = 'pre_order' THEN
        SELECT
            ROUND(COALESCE(po.discount, 0), 2),
            po.valid_until
        INTO v_discount, v_valid_until
        FROM public.pre_orders po
        WHERE po.id = p_entry_id;

        SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
                'product_name', COALESCE(NULLIF(BTRIM(poi.product_name), ''), 'Article'),
                'product_brand', NULLIF(BTRIM(COALESCE(poi.product_brand, '')), ''),
                'product_reference', NULLIF(BTRIM(COALESCE(poi.product_reference, '')), ''),
                'quantity', poi.quantity,
                'unit_price', ROUND(COALESCE(poi.unit_price, 0), 2),
                'discount_percent', ROUND(COALESCE(poi.discount_percent, 0), 2),
                'total_price', ROUND(COALESCE(poi.total_price, 0), 2)
            )
            ORDER BY poi.id ASC
        ), '[]'::jsonb)
        INTO v_items
        FROM public.pre_order_items poi
        WHERE poi.pre_order_id = p_entry_id;
    ELSIF p_entry_table = 'transaction' THEN
        SELECT ROUND(COALESCE(t.discount, 0), 2)
        INTO v_discount
        FROM public.transactions t
        WHERE t.id = p_entry_id;

        SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
                'product_name', COALESCE(NULLIF(BTRIM(ti.product_name), ''), 'Article'),
                'product_brand', NULLIF(BTRIM(COALESCE(ti.product_brand, '')), ''),
                'product_reference', NULLIF(BTRIM(COALESCE(ti.product_reference, '')), ''),
                'quantity', ti.quantity,
                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                'unit_price', ROUND(COALESCE(ti.unit_price, 0), 2),
                'discount_percent', ROUND(COALESCE(ti.discount_percent, 0), 2),
                'total_price', ROUND(COALESCE(ti.total_price, 0), 2)
            )
            ORDER BY ti.created_at ASC, ti.id ASC
        ), '[]'::jsonb)
        INTO v_items
        FROM public.transaction_items ti
        WHERE ti.transaction_id = p_entry_id;
    END IF;

    RETURN jsonb_build_object(
        'discount', COALESCE(v_discount, 0),
        'valid_until', v_valid_until,
        'items', v_items
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_archive_entry_details(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_archive_entry_details(uuid, text) TO authenticated, service_role;
