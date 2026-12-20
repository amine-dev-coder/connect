-- ============================================================================
-- Customer Mode Phase 3 (P1/P2): Lightweight Customer Order Stats RPC
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_customer_order_stats()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_total_spent NUMERIC(15,2) := 0;
    v_total_debt NUMERIC(15,2) := 0;
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT ROUND(COALESCE(SUM(o.total_amount), 0), 2)
    INTO v_total_spent
    FROM public.orders o
    WHERE o.customer_id = v_caller
      AND o.status = 'delivered';

    SELECT ROUND(COALESCE(p.total_debt, 0), 2)
    INTO v_total_debt
    FROM public.profiles p
    WHERE p.id = v_caller;

    RETURN jsonb_build_object(
        'total_spent', COALESCE(v_total_spent, 0),
        'total_debt', COALESCE(v_total_debt, 0)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.get_customer_order_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_customer_order_stats() TO authenticated;
