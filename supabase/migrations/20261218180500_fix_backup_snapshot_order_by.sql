-- Fix remaining ORDER BY column names in get_admin_excel_backup_snapshot() (wilaya_id, commune_id)
CREATE OR REPLACE FUNCTION public.get_admin_excel_backup_snapshot()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_uid UUID;
    v_role TEXT;
BEGIN
    v_uid := auth.uid();
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentification requise pour exporter une sauvegarde.';
    END IF;

    SELECT role INTO v_role
    FROM public.profiles
    WHERE id = v_uid;

    IF COALESCE(v_role, '') != 'admin' THEN
        RAISE EXCEPTION 'Accès refusé : seul un administrateur peut exporter la sauvegarde complète.';
    END IF;

    RETURN jsonb_build_object(
        'exported_at_utc', NOW(),
        'exported_at_algiers', TO_CHAR(NOW() AT TIME ZONE 'Africa/Algiers', 'YYYY-MM-DD HH24:MI:SS'),
        'tables', jsonb_build_object(
            'company_settings', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.company_settings) t), '[]'::jsonb),
            'profiles', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.profiles ORDER BY role, name) t), '[]'::jsonb),
            'categories', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.categories ORDER BY name) t), '[]'::jsonb),
            'products', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.products ORDER BY name) t), '[]'::jsonb),
            'inventory_batches', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.inventory_batches ORDER BY created_at DESC) t), '[]'::jsonb),
            'inventory_consumptions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.inventory_consumptions ORDER BY consumed_at DESC) t), '[]'::jsonb),
            'transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_items ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_order_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_order_items ORDER BY id) t), '[]'::jsonb),
            'cash_registers', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_registers ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_register_audit_log', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_register_audit_log ORDER BY performed_at DESC) t), '[]'::jsonb),
            'expense_categories', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.expense_categories ORDER BY name) t), '[]'::jsonb),
            'kpi_targets', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.kpi_targets ORDER BY start_date DESC) t), '[]'::jsonb),
            'collection_reminders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.collection_reminders ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_logs', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_logs ORDER BY created_at DESC) t), '[]'::jsonb),
            'orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'wilayas', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.wilayas ORDER BY wilaya_id) t), '[]'::jsonb),
            'communes', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.communes ORDER BY commune_id) t), '[]'::jsonb)
        )
    );
END;
$function$;
