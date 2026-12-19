-- ============================================================================
-- Seller / Driver Dashboard Option B Hardening:
-- 1. Atomic order acceptance RPC (prevents race condition between drivers)
-- 2. Enhance get_driver_dashboard_workspace with customer_debt, driver_id,
--    items, today_net_revenue, and closed-today register state
-- ============================================================================

CREATE OR REPLACE FUNCTION public.accept_order_atomic(
    p_order_id uuid,
    p_delivery_date timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_role TEXT;
    v_order RECORD;
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    SELECT role INTO v_role FROM public.profiles WHERE id = v_caller;
    IF v_role IS NULL OR v_role NOT IN ('admin', 'driver') THEN
        RAISE EXCEPTION 'Accès refusé : rôle vendeur ou administrateur requis.';
    END IF;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande introuvable.';
    END IF;

    IF v_order.status IS DISTINCT FROM 'pending' THEN
        RAISE EXCEPTION 'Cette commande a déjà été acceptée ou traitée (statut : %).', v_order.status;
    END IF;

    IF v_order.driver_id IS NOT NULL AND v_order.driver_id IS DISTINCT FROM v_caller AND v_role <> 'admin' THEN
        RAISE EXCEPTION 'Cette commande est déjà assignée à un autre vendeur.';
    END IF;

    UPDATE public.orders
    SET driver_id = COALESCE(v_order.driver_id, v_caller),
        status = 'confirmed',
        delivery_date = p_delivery_date
    WHERE id = p_order_id;

    RETURN jsonb_build_object(
        'success', true,
        'order_id', p_order_id,
        'customer_id', v_order.customer_id,
        'driver_id', COALESCE(v_order.driver_id, v_caller),
        'status', 'confirmed',
        'delivery_date', p_delivery_date
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.accept_order_atomic(uuid, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_order_atomic(uuid, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_order_atomic(uuid, timestamptz) TO service_role;


CREATE OR REPLACE FUNCTION public.get_driver_dashboard_workspace(p_as_of_date date DEFAULT NULL::date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_today DATE;
    v_utc_today_start TIMESTAMPTZ;
    v_utc_tomorrow_start TIMESTAMPTZ;
    v_utc_week_start TIMESTAMPTZ;
    v_utc_month_start TIMESTAMPTZ;

    v_kpi JSONB := '{}'::jsonb;
    v_register JSONB := NULL;
    v_reg_id UUID;
    v_stats JSONB := '{}'::jsonb;
    v_orders JSONB := '[]'::jsonb;
    v_today_txs JSONB := '[]'::jsonb;
    v_reminders JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NULL THEN
        SELECT id INTO v_caller FROM public.profiles WHERE role = 'driver' ORDER BY created_at ASC LIMIT 1;
    ELSE
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
    END IF;

    v_today := COALESCE(p_as_of_date, (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE);
    v_utc_today_start := v_today::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_tomorrow_start := (v_today + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_week_start := (v_today - INTERVAL '6 days')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_month_start := date_trunc('month', v_today)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    v_kpi := public.get_driver_kpi_progress(v_caller, v_today);

    -- Prefer active open register; otherwise check if driver closed one today
    SELECT cr.id
    INTO v_reg_id
    FROM public.cash_registers cr
    WHERE cr.driver_id = v_caller
      AND COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open'
    ORDER BY cr.date DESC, cr.created_at DESC
    LIMIT 1;

    IF v_reg_id IS NULL THEN
        SELECT cr.id
        INTO v_reg_id
        FROM public.cash_registers cr
        WHERE cr.driver_id = v_caller
          AND COALESCE(cr.is_closed, false) = true
          AND (
              cr.date = v_today
              OR (cr.closed_at IS NOT NULL AND (cr.closed_at AT TIME ZONE 'Africa/Algiers')::date = v_today)
          )
        ORDER BY cr.closed_at DESC NULLS LAST, cr.date DESC, cr.created_at DESC
        LIMIT 1;
    END IF;

    IF v_reg_id IS NOT NULL THEN
        SELECT jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'date', cr.date,
            'closed_at', cr.closed_at,
            'opening_balance', ROUND(COALESCE(cr.opening_balance, 0), 2),
            'current_balance', CASE
                WHEN COALESCE(cr.is_closed, false) THEN 0.00
                ELSE ROUND(
                    COALESCE(cr.opening_balance, 0) + COALESCE((
                        SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                        FROM public.cash_transactions ct
                        WHERE ct.register_id = cr.id
                    ), 0),
                    2
                )
            END,
            'actual_closing_balance', cr.actual_closing_balance,
            'is_closed', COALESCE(cr.is_closed, false),
            'created_at', cr.created_at,
            'inflows_total', ROUND(COALESCE((
                SELECT SUM(ct.amount) FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id AND ct.is_inflow = true
            ), 0), 2),
            'outflows_total', ROUND(COALESCE((
                SELECT SUM(ct.amount) FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id AND ct.is_inflow = false
            ), 0), 2)
        )
        INTO v_register
        FROM public.cash_registers cr
        WHERE cr.id = v_reg_id;
    END IF;

    SELECT jsonb_build_object(
        'today_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'today_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ),
        'today_returns_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale_return' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'today_net_revenue', ROUND(
            COALESCE(SUM(total_amount) FILTER (
                WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0)
            - COALESCE(SUM(total_amount) FILTER (
                WHERE category = 'sale_return' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0),
        2),
        'today_collected', ROUND(
            COALESCE(SUM(amount_paid) FILTER (
                WHERE category = 'sale' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0)
            + COALESCE(SUM(total_amount) FILTER (
                WHERE category = 'customer_payment' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0)
            - COALESCE(SUM(amount_paid) FILTER (
                WHERE category = 'sale_return' AND created_at >= v_utc_today_start AND created_at < v_utc_tomorrow_start
            ), 0),
        2),
        'week_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_week_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'week_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_week_start AND created_at < v_utc_tomorrow_start
        ),
        'month_sales_amount', ROUND(COALESCE(SUM(total_amount) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_month_start AND created_at < v_utc_tomorrow_start
        ), 0), 2),
        'month_sales_count', COUNT(*) FILTER (
            WHERE category = 'sale' AND created_at >= v_utc_month_start AND created_at < v_utc_tomorrow_start
        )
    )
    INTO v_stats
    FROM public.transactions t
    WHERE COALESCE(t.is_cancelled, false) = false
      AND (t.driver_id = v_caller OR t.created_by = v_caller)
      AND t.category IN ('sale', 'sale_return', 'customer_payment')
      AND t.created_at >= LEAST(v_utc_week_start, v_utc_month_start)
      AND t.created_at < v_utc_tomorrow_start;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', o.id,
            'doc_ref', '#CMD-' || UPPER(LEFT(REPLACE(o.id::text, '-', ''), 8)),
            'customer_id', o.customer_id,
            'driver_id', o.driver_id,
            'customer_name', COALESCE(c.name, 'Client'),
            'customer_phone', COALESCE(c.phone, ''),
            'customer_address', COALESCE(c.address, ''),
            'customer_debt', ROUND(COALESCE(c.total_debt, 0), 2),
            'customer', jsonb_build_object(
                'id', c.id,
                'name', COALESCE(c.name, 'Client'),
                'phone', COALESCE(c.phone, ''),
                'address', COALESCE(c.address, ''),
                'total_debt', ROUND(COALESCE(c.total_debt, 0), 2)
            ),
            'status', o.status,
            'total_amount', ROUND(COALESCE(o.total_amount, 0), 2),
            'paid_amount', ROUND(COALESCE(o.paid_amount, 0), 2),
            'items', COALESCE(o.items, '[]'::jsonb),
            'items_count', CASE WHEN jsonb_typeof(o.items) = 'array' THEN jsonb_array_length(o.items) ELSE 0 END,
            'delivery_date', o.delivery_date,
            'created_at', o.created_at,
            'is_assigned_to_me', (o.driver_id = v_caller)
        )
        ORDER BY (CASE WHEN o.driver_id = v_caller THEN 0 ELSE 1 END), o.created_at DESC
    ), '[]'::jsonb)
    INTO v_orders
    FROM public.orders o
    LEFT JOIN public.profiles c ON c.id = o.customer_id
    WHERE (o.driver_id = v_caller OR o.driver_id IS NULL)
      AND o.status IN ('pending', 'confirmed', 'delivering');

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', t.id,
            'category', t.category,
            'doc_ref', CASE t.category
                WHEN 'sale' THEN '#FAC-'
                WHEN 'sale_return' THEN '#AVR-'
                WHEN 'customer_payment' THEN '#PAI-'
                WHEN 'purchase' THEN '#ACH-'
                WHEN 'purchase_return' THEN '#AVF-'
                WHEN 'supplier_payment' THEN '#PAF-'
                ELSE '#TX-'
            END || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
            'party_id', t.party_id,
            'party_name', COALESCE(p.name, 'Tiers'),
            'party_phone', COALESCE(p.phone, ''),
            'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
            'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
            'remaining_amount', GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0),
            'payment_method', t.payment_method,
            'source', t.source,
            'created_at', t.created_at
        )
        ORDER BY t.created_at DESC
    ), '[]'::jsonb)
    INTO v_today_txs
    FROM public.transactions t
    LEFT JOIN public.profiles p ON p.id = t.party_id
    WHERE COALESCE(t.is_cancelled, false) = false
      AND (t.driver_id = v_caller OR t.created_by = v_caller)
      AND t.created_at >= v_utc_today_start
      AND t.created_at < v_utc_tomorrow_start;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', r.id,
            'customer_id', r.customer_id,
            'customer_name', COALESCE(c.name, 'Client'),
            'customer_phone', COALESCE(c.phone, ''),
            'customer_debt', ROUND(COALESCE(c.total_debt, 0), 2),
            'amount', ROUND(COALESCE(r.amount, 0), 2),
            'due_date', r.due_date,
            'notes', r.notes,
            'status', r.status
        )
        ORDER BY r.due_date ASC, r.created_at DESC
    ), '[]'::jsonb)
    INTO v_reminders
    FROM public.collection_reminders r
    JOIN public.profiles c ON c.id = r.customer_id
    WHERE r.assigned_driver_id = v_caller
      AND COALESCE(LOWER(r.status), 'pending') IN ('pending', 'scheduled')
      AND r.due_date <= v_today;

    RETURN jsonb_build_object(
        'as_of_date', v_today,
        'kpi_progress', v_kpi,
        'cash_register', v_register,
        'stats', v_stats,
        'assigned_orders', v_orders,
        'today_transactions', v_today_txs,
        'today_reminders', v_reminders
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_driver_dashboard_workspace(date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_driver_dashboard_workspace(date) TO service_role;

NOTIFY pgrst, 'reload schema';
