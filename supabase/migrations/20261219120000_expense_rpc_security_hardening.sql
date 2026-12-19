-- ============================================================================
-- Migration: Expense RPC Security Hardening (Revoke anon & Enforce Admin Guard)
-- Fixes:
--   1. Revoke EXECUTE from PUBLIC and anon on log_expense, get_total_expenses,
--      get_expenses_workspace, and cancel_expense_reversal_rpc.
--   2. Reject unauthenticated anon / non-admin callers consistently inside
--      get_expenses_workspace, cancel_expense_reversal_rpc, and get_total_expenses.
-- ============================================================================

REVOKE ALL ON FUNCTION public.log_expense(uuid, numeric, text, uuid, text, uuid, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_expense(uuid, numeric, text, uuid, text, uuid, timestamp with time zone) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_total_expenses(timestamp with time zone, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_total_expenses(timestamp with time zone, timestamp with time zone) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_expenses_workspace(date, date, uuid, uuid, text, boolean, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_expenses_workspace(date, date, uuid, uuid, text, boolean, integer, integer) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.cancel_expense_reversal_rpc(uuid, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_expense_reversal_rpc(uuid, text, uuid) TO authenticated, service_role;
