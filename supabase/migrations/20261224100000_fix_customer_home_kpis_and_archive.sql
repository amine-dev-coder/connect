-- Fix Customer Home KPI stats (Bug 1) and backfill pre-trigger orphan customer profiles
-- 1. Update get_customer_order_stats() so Customer Turnover (total_spent / CA Net)
--    aggregates active transactions (sale - sale_return, is_cancelled = false)
--    plus any delivered mobile orders not yet linked to a transaction row (zero double-counting).
-- 2. Backfill public.profiles for any legacy auth.users rows created before on_auth_user_created existed.

CREATE OR REPLACE FUNCTION public.get_customer_order_stats()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_tx_sales NUMERIC(15,2) := 0;
    v_tx_returns NUMERIC(15,2) := 0;
    v_unlinked_orders NUMERIC(15,2) := 0;
    v_total_spent NUMERIC(15,2) := 0;
    v_total_debt NUMERIC(15,2) := 0;
    v_active_orders_count INTEGER := 0;
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN t.total_amount ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN t.total_amount ELSE 0 END), 0), 2)
    INTO v_tx_sales, v_tx_returns
    FROM public.transactions t
    WHERE t.party_id = v_caller
      AND t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false;

    SELECT ROUND(COALESCE(SUM(o.total_amount), 0), 2)
    INTO v_unlinked_orders
    FROM public.orders o
    WHERE o.customer_id = v_caller
      AND o.status = 'delivered'
      AND NOT EXISTS (
          SELECT 1
          FROM public.transactions tx
          WHERE tx.order_id = o.id
            AND COALESCE(tx.is_cancelled, false) = false
      );

    v_total_spent := ROUND(GREATEST(0, v_tx_sales - v_tx_returns + v_unlinked_orders), 2);

    SELECT ROUND(COALESCE(p.total_debt, 0), 2)
    INTO v_total_debt
    FROM public.profiles p
    WHERE p.id = v_caller;

    SELECT COUNT(*)::INTEGER
    INTO v_active_orders_count
    FROM public.orders o
    WHERE o.customer_id = v_caller
      AND COALESCE(o.status, 'pending') NOT IN ('delivered', 'cancelled');

    RETURN jsonb_build_object(
        'total_spent', COALESCE(v_total_spent, 0),
        'total_debt', COALESCE(v_total_debt, 0),
        'active_orders_count', COALESCE(v_active_orders_count, 0)
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_customer_order_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_customer_order_stats() TO authenticated, service_role;

-- Backfill missing public.profiles rows for legacy auth.users registered prior to on_auth_user_created trigger
INSERT INTO public.profiles (
    id,
    name,
    email,
    phone,
    address,
    role,
    is_active,
    total_debt,
    created_at
)
SELECT
    u.id,
    COALESCE(
        NULLIF(TRIM(u.raw_user_meta_data->>'full_name'), ''),
        NULLIF(TRIM(u.raw_user_meta_data->>'name'), ''),
        NULLIF(split_part(COALESCE(u.email, ''), '@', 1), ''),
        'Client'
    ),
    COALESCE(NULLIF(TRIM(u.email), ''), ''),
    COALESCE(NULLIF(TRIM(u.raw_user_meta_data->>'phone'), ''), NULLIF(TRIM(u.phone), '')),
    NULLIF(TRIM(u.raw_user_meta_data->>'address'), ''),
    COALESCE(
        CASE WHEN (u.raw_app_meta_data->>'role') IN ('customer', 'driver', 'admin', 'supplier')
             THEN u.raw_app_meta_data->>'role'
        END,
        'customer'
    ),
    true,
    0,
    COALESCE(u.created_at, NOW())
FROM auth.users u
LEFT JOIN public.profiles p ON p.id = u.id
WHERE p.id IS NULL
ON CONFLICT (id) DO NOTHING;
