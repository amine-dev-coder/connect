-- ==============================================================================
-- Migration: 20261217140000_backup_jobs_table.sql
-- Purpose:
--   Create public.backup_jobs to track asynchronous backup & restore jobs
--   orchestrated by Edge Function (backup-admin) and GitHub Actions.
--   - Admins can SELECT job status/history (RLS enforced via profiles.role).
--   - Inserts/updates are restricted exclusively to service_role.
-- ==============================================================================

CREATE TABLE IF NOT EXISTS public.backup_jobs (
    id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    action                TEXT NOT NULL CHECK (action IN ('list', 'backup', 'restore')),
    status                TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'completed', 'failed')),
    backup_filename       TEXT,
    pre_restore_filename  TEXT,
    requested_by          UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    requested_by_name     TEXT,
    github_run_id         BIGINT,
    error_message         TEXT,
    details               JSONB,
    created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    started_at            TIMESTAMPTZ,
    completed_at          TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_backup_jobs_created_at
    ON public.backup_jobs (created_at DESC);

ALTER TABLE public.backup_jobs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Admins can view backup jobs" ON public.backup_jobs;
CREATE POLICY "Admins can view backup jobs"
ON public.backup_jobs
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = auth.uid() AND role = 'admin'
    )
);

REVOKE ALL ON public.backup_jobs FROM anon, authenticated;
GRANT SELECT ON public.backup_jobs TO authenticated;
GRANT ALL ON public.backup_jobs TO service_role;
