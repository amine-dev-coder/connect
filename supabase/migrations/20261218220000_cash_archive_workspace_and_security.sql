-- ============================================================================
-- Migration: Cash Archive Workspace RPC, Details RPC & Anon Execute Revocation
-- ============================================================================

-- 1. Tighten execute privileges on cash register RPCs (block anon/PUBLIC)
REVOKE ALL ON FUNCTION public.process_register_closure(uuid, uuid, numeric, numeric, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_register_closure(uuid, uuid, numeric, numeric, text, text, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.close_driver_register_strict(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_driver_register_strict(uuid, numeric) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.reopen_cash_register(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_cash_register(uuid, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.transfer_cash_between_registers(uuid, uuid, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_cash_between_registers(uuid, uuid, numeric, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.process_cash_transfer(uuid, uuid, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_cash_transfer(uuid, uuid, numeric, text, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_user_cash_balance(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_user_cash_balance(uuid) TO authenticated, service_role;

-- 2. Single-call Admin Cash Archive Workspace RPC (eliminates N+1 and SELECT *)
CREATE OR REPLACE FUNCTION public.get_cash_archive_workspace(p_limit integer DEFAULT 120)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_safe_limit INT := GREATEST(1, LEAST(COALESCE(p_limit, 120), 500));
    v_admin_balance NUMERIC(15,2) := 0;
    v_open_drivers_balance NUMERIC(15,2) := 0;
    v_open_drivers_count INT := 0;
    v_discrepancies_count INT := 0;
    v_total_count INT := 0;
    v_registers JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    -- Summary KPIs across ALL registers (unbounded accurately on server)
    SELECT
        COALESCE(SUM(ROUND(COALESCE(cr.opening_balance, 0) + COALESCE(tx.net_sum, 0), 2))
            FILTER (WHERE cr.type = 'admin' AND NOT cr.is_closed), 0),
        COALESCE(SUM(ROUND(COALESCE(cr.opening_balance, 0) + COALESCE(tx.net_sum, 0), 2))
            FILTER (WHERE COALESCE(cr.type, 'driver') != 'admin' AND NOT cr.is_closed), 0),
        COUNT(*) FILTER (WHERE COALESCE(cr.type, 'driver') != 'admin' AND NOT cr.is_closed)::INT,
        COUNT(*) FILTER (
            WHERE COALESCE(cr.discrepancy_amount, 0) != 0
               OR NULLIF(BTRIM(COALESCE(cr.discrepancy_reason, '')), '') IS NOT NULL
        )::INT,
        COUNT(*)::INT
    INTO
        v_admin_balance,
        v_open_drivers_balance,
        v_open_drivers_count,
        v_discrepancies_count,
        v_total_count
    FROM public.cash_registers cr
    LEFT JOIN LATERAL (
        SELECT COALESCE(SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END), 0) AS net_sum
        FROM public.cash_transactions ct
        WHERE ct.register_id = cr.id
    ) tx ON true;

    SELECT COALESCE(jsonb_agg(row_json ORDER BY is_admin_sort ASC, sort_date DESC, created_at DESC), '[]'::jsonb)
    INTO v_registers
    FROM (
        SELECT
            CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END AS is_admin_sort,
            COALESCE((cr.closed_at AT TIME ZONE 'Africa/Algiers')::date, cr.date) AS sort_date,
            cr.created_at,
            jsonb_build_object(
                'id', cr.id,
                'driver_id', cr.driver_id,
                'driver_name', COALESCE(p.name, CASE WHEN cr.type = 'admin' THEN 'Administration' ELSE 'Livreur' END),
                'driver_role', p.role,
                'date', cr.date,
                'type', COALESCE(cr.type, 'driver'),
                'status', COALESCE(cr.status, CASE WHEN cr.is_closed THEN 'closed' ELSE 'open' END),
                'is_closed', COALESCE(cr.is_closed, false),
                'opening_balance', ROUND(COALESCE(cr.opening_balance, 0), 2),
                'current_balance', ROUND(COALESCE(cr.opening_balance, 0) + COALESCE(tx.net_sum, 0), 2),
                'actual_closing_balance', cr.actual_closing_balance,
                'discrepancy_amount', ROUND(COALESCE(cr.discrepancy_amount, 0), 2),
                'discrepancy_reason', cr.discrepancy_reason,
                'created_at', cr.created_at,
                'closed_at', cr.closed_at,
                'reopened_at', cr.reopened_at,
                'reopened_by', cr.reopened_by,
                'total_inflows', ROUND(COALESCE(tx.total_inflows, 0), 2),
                'total_outflows', ROUND(COALESCE(tx.total_outflows, 0), 2),
                'operational_inflows', ROUND(COALESCE(tx.op_inflows, 0), 2),
                'operational_outflows', ROUND(COALESCE(tx.op_outflows, 0), 2),
                'transfers_in', ROUND(COALESCE(tx.transfers_in, 0), 2),
                'transfers_out', ROUND(COALESCE(tx.transfers_out, 0), 2),
                'expected_before_close', CASE
                    WHEN COALESCE(cr.is_closed, false) AND cr.actual_closing_balance IS NOT NULL
                        THEN ROUND(cr.actual_closing_balance - COALESCE(cr.discrepancy_amount, 0), 2)
                    ELSE ROUND(COALESCE(cr.opening_balance, 0) + COALESCE(tx.net_sum, 0), 2)
                END,
                'tx_count', COALESCE(tx.tx_count, 0),
                'audit_count', COALESCE(aud.audit_count, 0)
            ) AS row_json
        FROM public.cash_registers cr
        LEFT JOIN public.profiles p ON p.id = cr.driver_id
        LEFT JOIN LATERAL (
            SELECT
                COUNT(*)::INT AS tx_count,
                COALESCE(SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE 0 END), 0) AS total_inflows,
                COALESCE(SUM(CASE WHEN NOT ct.is_inflow THEN ct.amount ELSE 0 END), 0) AS total_outflows,
                COALESCE(SUM(CASE WHEN ct.is_inflow AND COALESCE(ct.type, ct.category, '') NOT IN ('transfer_in') THEN ct.amount ELSE 0 END), 0) AS op_inflows,
                COALESCE(SUM(CASE WHEN NOT ct.is_inflow AND COALESCE(ct.type, ct.category, '') NOT IN ('transfer_out') THEN ct.amount ELSE 0 END), 0) AS op_outflows,
                COALESCE(SUM(CASE WHEN ct.is_inflow AND COALESCE(ct.type, ct.category, '') = 'transfer_in' THEN ct.amount ELSE 0 END), 0) AS transfers_in,
                COALESCE(SUM(CASE WHEN NOT ct.is_inflow AND COALESCE(ct.type, ct.category, '') = 'transfer_out' THEN ct.amount ELSE 0 END), 0) AS transfers_out,
                COALESCE(SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END), 0) AS net_sum
            FROM public.cash_transactions ct
            WHERE ct.register_id = cr.id
        ) tx ON true
        LEFT JOIN LATERAL (
            SELECT COUNT(*)::INT AS audit_count
            FROM public.cash_register_audit_log al
            WHERE al.cash_register_id = cr.id
        ) aud ON true
        ORDER BY
            CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END ASC,
            COALESCE((cr.closed_at AT TIME ZONE 'Africa/Algiers')::date, cr.date) DESC,
            cr.created_at DESC
        LIMIT v_safe_limit
    ) sub;

    RETURN jsonb_build_object(
        'summary', jsonb_build_object(
            'total_liquidity', ROUND(v_admin_balance + v_open_drivers_balance, 2),
            'admin_balance', ROUND(v_admin_balance, 2),
            'open_drivers_balance', ROUND(v_open_drivers_balance, 2),
            'open_drivers_count', v_open_drivers_count,
            'discrepancies_count', v_discrepancies_count,
            'total_count', v_total_count
        ),
        'registers', v_registers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_cash_archive_workspace(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_cash_archive_workspace(integer) TO authenticated, service_role;

-- 3. Single-call Details Bundle RPC (transactions + audit log with actor names)
CREATE OR REPLACE FUNCTION public.get_cash_register_details(
    p_register_id uuid,
    p_tx_limit integer DEFAULT 200
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_safe_limit INT := GREATEST(1, LEAST(COALESCE(p_tx_limit, 200), 500));
    v_transactions JSONB := '[]'::jsonb;
    v_audit_logs JSONB := '[]'::jsonb;
BEGIN
    PERFORM public._require_admin_caller();

    SELECT COALESCE(jsonb_agg(tx_obj ORDER BY ts DESC), '[]'::jsonb)
    INTO v_transactions
    FROM (
        SELECT
            ct.timestamp AS ts,
            jsonb_build_object(
                'id', ct.id,
                'register_id', ct.register_id,
                'title', ct.title,
                'amount', ROUND(COALESCE(ct.amount, 0), 2),
                'is_inflow', COALESCE(ct.is_inflow, false),
                'type', ct.type,
                'category', ct.category,
                'expense_category_id', ct.expense_category_id,
                'transaction_id', ct.transaction_id,
                'order_id', ct.order_id,
                'timestamp', ct.timestamp
            ) AS tx_obj
        FROM public.cash_transactions ct
        WHERE ct.register_id = p_register_id
        ORDER BY ct.timestamp DESC
        LIMIT v_safe_limit
    ) sub_tx;

    SELECT COALESCE(jsonb_agg(aud_obj ORDER BY performed_at DESC), '[]'::jsonb)
    INTO v_audit_logs
    FROM (
        SELECT
            al.performed_at,
            jsonb_build_object(
                'id', al.id,
                'cash_register_id', al.cash_register_id,
                'action_type', al.action_type,
                'performed_by', al.performed_by,
                'performed_by_name', COALESCE(p.name, 'Système'),
                'performed_at', al.performed_at,
                'reason', al.reason,
                'metadata', al.metadata
            ) AS aud_obj
        FROM public.cash_register_audit_log al
        LEFT JOIN public.profiles p ON p.id = al.performed_by
        WHERE al.cash_register_id = p_register_id
        ORDER BY al.performed_at DESC
        LIMIT 100
    ) sub_aud;

    RETURN jsonb_build_object(
        'transactions', v_transactions,
        'audit_logs', v_audit_logs
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_cash_register_details(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_cash_register_details(uuid, integer) TO authenticated, service_role;
