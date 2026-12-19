-- ============================================================================
-- Migration: Customer & Supplier Debt RPC Security Hardening + Party Detail RPC
-- Fixes:
--   1. Revoke EXECUTE from PUBLIC and anon on all 6 debt & payment RPCs:
--      - get_debts_workspace(text, text, text, text, integer, integer, integer)
--      - get_total_customer_debts()
--      - get_total_supplier_debts()
--      - process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid)
--      - execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid)
--      - execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid)
--   2. Add get_party_debt_details(uuid, text) SECURITY DEFINER RPC (admin/driver
--      only, PUBLIC/anon revoked) so mobile/desktop party detail screens load
--      party balances, open #FAC-/#ACH- invoices, recent payments, and open
--      registers in a single round-trip with zero unbounded table scans.
-- ============================================================================

-- 1. Revoke PUBLIC and anon on all 6 debt/payment RPCs
REVOKE ALL ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_total_customer_debts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_total_customer_debts() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_total_supplier_debts() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_total_supplier_debts() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated, service_role;

-- 2. Single-party debt detail workspace RPC (strict customer vs supplier isolation)
CREATE OR REPLACE FUNCTION public.get_party_debt_details(
    p_party_id uuid,
    p_party_type text DEFAULT 'customer'::text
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
    v_party_type TEXT;
    v_invoice_cat TEXT;
    v_payment_cat TEXT;
    v_tx_prefix TEXT;
    v_pay_prefix TEXT;
    v_today_dz DATE;
    v_party_rec RECORD;
    v_open_invoices JSONB := '[]'::jsonb;
    v_open_invoices_total NUMERIC(15,2) := 0;
    v_open_invoices_count BIGINT := 0;
    v_oldest_unpaid_date TIMESTAMPTZ := NULL;
    v_max_age_days INT := 0;
    v_recent_payments JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
    v_total_debt NUMERIC(15,2) := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant du tiers requis.';
    END IF;

    v_party_type := LOWER(COALESCE(BTRIM(p_party_type), 'customer'));
    IF v_party_type NOT IN ('customer', 'supplier') THEN
        RAISE EXCEPTION 'Type de tiers invalide (%) : customer ou supplier requis.', v_party_type;
    END IF;

    v_invoice_cat := CASE WHEN v_party_type = 'customer' THEN 'sale' ELSE 'purchase' END;
    v_payment_cat := CASE WHEN v_party_type = 'customer' THEN 'customer_payment' ELSE 'supplier_payment' END;
    v_tx_prefix := CASE WHEN v_party_type = 'customer' THEN '#FAC-' ELSE '#ACH-' END;
    v_pay_prefix := CASE WHEN v_party_type = 'customer' THEN '#PAI-' ELSE '#PAF-' END;
    v_today_dz := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;

    SELECT
        p.id,
        BTRIM(COALESCE(p.name, '')) AS name,
        NULLIF(BTRIM(COALESCE(p.phone, '')), '') AS phone,
        NULLIF(BTRIM(COALESCE(p.email, '')), '') AS email,
        NULLIF(BTRIM(COALESCE(p.address, '')), '') AS address,
        p.wilaya_id,
        w.name_fr AS wilaya_name,
        ROUND(COALESCE(p.total_debt, 0), 2) AS total_debt,
        NULLIF(BTRIM(COALESCE(p.rc, '')), '') AS rc,
        NULLIF(BTRIM(COALESCE(p.nif, '')), '') AS nif,
        NULLIF(BTRIM(COALESCE(p.contact_name, '')), '') AS contact_name
    INTO v_party_rec
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.id = p.wilaya_id
    WHERE p.id = p_party_id
      AND p.role = v_party_type;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tiers (%) introuvable pour le rôle %.', p_party_id, v_party_type;
    END IF;

    v_total_debt := COALESCE(v_party_rec.total_debt, 0);

    SELECT
        COALESCE(jsonb_agg(
            jsonb_build_object(
                'id', t.id,
                'doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
                'created_at', t.created_at,
                'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
                'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
                'remaining_amount', ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2),
                'age_days', GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE)),
                'driver_name', COALESCE(NULLIF(BTRIM(dr.name), ''), NULLIF(BTRIM(cb.name), ''), 'Bureau')
            )
            ORDER BY t.created_at ASC, t.id ASC
        ), '[]'::jsonb),
        ROUND(COALESCE(SUM(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0)), 0), 2),
        COUNT(*),
        MIN(t.created_at),
        COALESCE(MAX(GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE))), 0)
    INTO v_open_invoices, v_open_invoices_total, v_open_invoices_count, v_oldest_unpaid_date, v_max_age_days
    FROM public.transactions t
    LEFT JOIN public.profiles dr ON dr.id = t.driver_id
    LEFT JOIN public.profiles cb ON cb.id = t.created_by
    WHERE t.party_id = p_party_id
      AND t.category = v_invoice_cat
      AND COALESCE(t.is_cancelled, false) = false
      AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2);

    SELECT COALESCE(jsonb_agg(row_obj), '[]'::jsonb)
    INTO v_recent_payments
    FROM (
        SELECT jsonb_build_object(
            'id', pt.id,
            'doc_ref', v_pay_prefix || UPPER(LEFT(REPLACE(pt.id::text, '-', ''), 8)),
            'created_at', pt.created_at,
            'amount', ROUND(COALESCE(pt.total_amount, 0), 2),
            'payment_method', COALESCE(NULLIF(BTRIM(pt.payment_method), ''), 'Espèces'),
            'source', COALESCE(NULLIF(BTRIM(pt.source), ''), 'fifo_payment'),
            'parent_transaction_id', pt.parent_transaction_id,
            'parent_doc_ref', CASE
                WHEN pt.parent_transaction_id IS NOT NULL
                THEN v_tx_prefix || UPPER(LEFT(REPLACE(pt.parent_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END,
            'debt_before', ROUND(COALESCE(pt.debt_before, 0), 2),
            'debt_after', ROUND(COALESCE(pt.debt_after, 0), 2),
            'notes', NULLIF(BTRIM(COALESCE(pt.notes, '')), ''),
            'driver_name', COALESCE(NULLIF(BTRIM(dr.name), ''), NULLIF(BTRIM(cb.name), ''), 'Bureau')
        ) AS row_obj
        FROM public.transactions pt
        LEFT JOIN public.profiles dr ON dr.id = pt.driver_id
        LEFT JOIN public.profiles cb ON cb.id = pt.created_by
        WHERE pt.party_id = p_party_id
          AND pt.category = v_payment_cat
          AND COALESCE(pt.is_cancelled, false) = false
        ORDER BY pt.created_at DESC, pt.id DESC
        LIMIT 15
    ) sub;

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
        'party', jsonb_build_object(
            'id', v_party_rec.id,
            'name', v_party_rec.name,
            'phone', v_party_rec.phone,
            'email', v_party_rec.email,
            'address', v_party_rec.address,
            'wilaya_id', v_party_rec.wilaya_id,
            'wilaya_name', v_party_rec.wilaya_name,
            'total_debt', v_total_debt,
            'rc', v_party_rec.rc,
            'nif', v_party_rec.nif,
            'contact_name', v_party_rec.contact_name,
            'open_invoices_count', v_open_invoices_count,
            'reconciled_open_invoices_total', v_open_invoices_total,
            'unallocated_balance', ROUND(v_total_debt - v_open_invoices_total, 2),
            'oldest_unpaid_date', v_oldest_unpaid_date,
            'max_age_days', v_max_age_days,
            'open_invoices', v_open_invoices
        ),
        'recent_payments', v_recent_payments,
        'open_registers', v_open_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_party_debt_details(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_party_debt_details(uuid, text) TO authenticated, service_role;
