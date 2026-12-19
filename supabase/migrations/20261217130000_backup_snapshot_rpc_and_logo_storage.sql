-- ==============================================================================
-- Migration: 20261217130000_backup_snapshot_rpc_and_logo_storage.sql
-- Purpose:
--   1. Create durable 'company-assets' Storage bucket + Admin RLS policies
--      so company logo persists across PCs & backups.
--   2. Add logo_url & backup_folder_path columns to public.company_settings.
--   3. Create Admin-only SECURITY DEFINER RPC get_admin_excel_backup_snapshot()
--      allowing StoreFlow.Desktop to export a full logical Excel snapshot using
--      only the authenticated Admin JWT (zero service_role or DB password).
-- ==============================================================================

-- 1. Storage bucket for company branding assets (logo.png)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'company-assets',
    'company-assets',
    true,
    5242880,
    ARRAY['image/png', 'image/jpeg', 'image/jpg', 'image/webp']
)
ON CONFLICT (id) DO UPDATE SET
    public = EXCLUDED.public,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Public read company assets" ON storage.objects;
CREATE POLICY "Public read company assets"
ON storage.objects
FOR SELECT
TO public
USING (bucket_id = 'company-assets');

DROP POLICY IF EXISTS "Admins manage company assets insert" ON storage.objects;
CREATE POLICY "Admins manage company assets insert"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'company-assets'
    AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
);

DROP POLICY IF EXISTS "Admins manage company assets update" ON storage.objects;
CREATE POLICY "Admins manage company assets update"
ON storage.objects
FOR UPDATE
TO authenticated
USING (
    bucket_id = 'company-assets'
    AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
)
WITH CHECK (
    bucket_id = 'company-assets'
    AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
);

DROP POLICY IF EXISTS "Admins manage company assets delete" ON storage.objects;
CREATE POLICY "Admins manage company assets delete"
ON storage.objects
FOR DELETE
TO authenticated
USING (
    bucket_id = 'company-assets'
    AND EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')
);

-- 2. Extend public.company_settings with logo_url & backup_folder_path
ALTER TABLE public.company_settings
    ADD COLUMN IF NOT EXISTS logo_url TEXT,
    ADD COLUMN IF NOT EXISTS backup_folder_path TEXT;

-- 3. Admin-only full logical backup snapshot RPC
DROP FUNCTION IF EXISTS public.get_admin_excel_backup_snapshot();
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
            'inventory_consumptions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.inventory_consumptions ORDER BY created_at DESC) t), '[]'::jsonb),
            'transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_items ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'pre_order_items', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.pre_order_items ORDER BY id) t), '[]'::jsonb),
            'cash_registers', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_registers ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_transactions', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_transactions ORDER BY created_at DESC) t), '[]'::jsonb),
            'cash_register_audit_log', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.cash_register_audit_log ORDER BY created_at DESC) t), '[]'::jsonb),
            'expense_categories', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.expense_categories ORDER BY name) t), '[]'::jsonb),
            'kpi_targets', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.kpi_targets ORDER BY start_date DESC) t), '[]'::jsonb),
            'collection_reminders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.collection_reminders ORDER BY created_at DESC) t), '[]'::jsonb),
            'transaction_logs', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.transaction_logs ORDER BY created_at DESC) t), '[]'::jsonb),
            'orders', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.orders ORDER BY created_at DESC) t), '[]'::jsonb),
            'wilayas', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.wilayas ORDER BY id) t), '[]'::jsonb),
            'communes', COALESCE((SELECT jsonb_agg(t) FROM (SELECT * FROM public.communes ORDER BY id) t), '[]'::jsonb)
        )
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_admin_excel_backup_snapshot() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_admin_excel_backup_snapshot() TO service_role;
