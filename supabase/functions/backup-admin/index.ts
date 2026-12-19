import { createClient } from 'npm:@supabase/supabase-js@2';

const corsHeaders: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

interface BackupAdminRequest {
  action?: 'list' | 'backup' | 'restore' | 'sync_jobs';
  backup_filename?: string;
}

interface DriveFileItem {
  id: string;
  name: string;
  size: number;
  modifiedTime: string;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      'Content-Type': 'application/json; charset=utf-8',
    },
  });
}

function requireEnv(name: string): string {
  let val = Deno.env.get(name)?.trim() || '';
  if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
    val = val.slice(1, -1).trim();
  }
  if (!val) {
    throw new Error(`Secret Edge manquant : ${name}`);
  }
  return val;
}

function extractRefreshToken(raw: string): string {
  const cleaned = raw.trim();
  if (cleaned.startsWith('{')) {
    try {
      const parsed = JSON.parse(cleaned);
      if (parsed && typeof parsed.refresh_token === 'string' && parsed.refresh_token.trim()) {
        return parsed.refresh_token.trim();
      }
    } catch {
      // Fall through if not valid JSON
    }
  }
  return cleaned;
}

async function getGoogleAccessToken(): Promise<string> {
  const clientId = requireEnv('GDRIVE_CLIENT_ID');
  const clientSecret = requireEnv('GDRIVE_CLIENT_SECRET');
  const refreshToken = extractRefreshToken(requireEnv('GDRIVE_REFRESH_TOKEN'));

  const body = new URLSearchParams({
    client_id: clientId,
    client_secret: clientSecret,
    refresh_token: refreshToken,
    grant_type: 'refresh_token',
  });

  const resp = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: body.toString(),
  });

  const data = await resp.json();
  if (!resp.ok || !data?.access_token) {
    const errCode = data?.error ? String(data.error) : `HTTP ${resp.status}`;
    const errDesc = data?.error_description ? String(data.error_description) : '';
    const detail = errDesc ? `${errCode} (${errDesc})` : errCode;
    throw new Error(`Échec rafraîchissement token Google Drive : ${detail}`);
  }

  return String(data.access_token);
}

async function resolveDriveFolderId(accessToken: string): Promise<{ folderId: string; folderName: string }> {
  const explicitId = Deno.env.get('GDRIVE_FOLDER_ID')?.trim();
  const folderName = Deno.env.get('GDRIVE_FOLDER_NAME')?.trim() || 'StoreFlow-Backups';

  if (explicitId) {
    return { folderId: explicitId, folderName };
  }

  const escapedName = folderName.replace(/\\/g, '\\\\').replace(/'/g, "\\'");
  const q = `name = '${escapedName}' and mimeType = 'application/vnd.google-apps.folder' and trashed = false`;
  const url = new URL('https://www.googleapis.com/drive/v3/files');
  url.searchParams.set('q', q);
  url.searchParams.set('fields', 'files(id,name)');
  url.searchParams.set('pageSize', '5');

  const resp = await fetch(url.toString(), {
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  const data = await resp.json();

  if (!resp.ok) {
    throw new Error(`Erreur recherche dossier Drive : ${data?.error?.message || resp.status}`);
  }

  const folder = Array.isArray(data?.files) && data.files.length > 0 ? data.files[0] : null;
  if (!folder?.id) {
    throw new Error(`Dossier Google Drive '${folderName}' introuvable.`);
  }

  return { folderId: String(folder.id), folderName };
}

async function listDriveBackups(accessToken: string, folderId: string): Promise<DriveFileItem[]> {
  const q = `'${folderId}' in parents and trashed = false and mimeType != 'application/vnd.google-apps.folder'`;
  const url = new URL('https://www.googleapis.com/drive/v3/files');
  url.searchParams.set('q', q);
  url.searchParams.set('orderBy', 'modifiedTime desc');
  url.searchParams.set('pageSize', '100');
  url.searchParams.set('fields', 'files(id,name,size,modifiedTime)');

  const resp = await fetch(url.toString(), {
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  const data = await resp.json();

  if (!resp.ok) {
    throw new Error(`Erreur listage Google Drive : ${data?.error?.message || resp.status}`);
  }

  const rawFiles: Array<Record<string, unknown>> = Array.isArray(data?.files) ? data.files : [];
  return rawFiles
    .filter((f) => {
      const name = String(f.name || '').toLowerCase();
      return name.endsWith('.sql.gz.enc') || name.endsWith('.dump.enc') || name.endsWith('.enc');
    })
    .map((f) => ({
      id: String(f.id || ''),
      name: String(f.name || ''),
      size: Number(f.size ?? 0),
      modifiedTime: String(f.modifiedTime || ''),
    }))
    .sort((a, b) => new Date(b.modifiedTime).getTime() - new Date(a.modifiedTime).getTime());
}

function normalizeGitHubTarget(): { token: string; owner: string; repo: string; explicitRef?: string } {
  const token = requireEnv('GITHUB_PAT');
  let owner = requireEnv('GITHUB_OWNER').replace(/^https?:\/\/github\.com\//i, '').replace(/^\/+|\/+$/g, '');
  let repo = requireEnv('GITHUB_REPO').replace(/^https?:\/\/github\.com\//i, '').replace(/^\/+|\/+$/g, '').replace(/\.git$/i, '');
  if (repo.includes('/')) {
    repo = repo.split('/').pop() || repo;
  }
  const explicitRef = Deno.env.get('GITHUB_REF')?.trim() || undefined;
  return { token, owner, repo, explicitRef };
}

function buildGitHubHeaders(token: string): Record<string, string> {
  return {
    Authorization: `Bearer ${token}`,
    Accept: 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'Content-Type': 'application/json',
    'User-Agent': 'StoreFlow-Backup-Admin',
  };
}

async function fetchWorkflowRuns(
  token: string,
  owner: string,
  repo: string,
  workflowFile: string
): Promise<Array<Record<string, unknown>>> {
  const cleanWorkflow = workflowFile.trim().replace(/^.*[\\/]/, '');
  const url = `https://api.github.com/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/actions/workflows/${encodeURIComponent(cleanWorkflow)}/runs?per_page=15`;
  const resp = await fetch(url, { method: 'GET', headers: buildGitHubHeaders(token) });
  if (!resp.ok) return [];
  const data = await resp.json().catch(() => ({}));
  return Array.isArray(data?.workflow_runs) ? data.workflow_runs : [];
}

async function syncPendingJobs(
  adminClient: ReturnType<typeof createClient>,
  preloadedFiles?: DriveFileItem[]
): Promise<void> {
  const { data: activeJobs, error: fetchErr } = await adminClient
    .from('backup_jobs')
    .select('id, action, status, backup_filename, github_run_id, created_at')
    .in('status', ['queued', 'running'])
    .order('created_at', { ascending: true })
    .limit(15);

  if (fetchErr || !activeJobs || activeJobs.length === 0) {
    return;
  }

  let ghTarget: { token: string; owner: string; repo: string; explicitRef?: string };
  try {
    ghTarget = normalizeGitHubTarget();
  } catch {
    return;
  }

  const backupWorkflow = Deno.env.get('GITHUB_BACKUP_WORKFLOW')?.trim() || 'backup.yml';
  const restoreWorkflow = Deno.env.get('GITHUB_RESTORE_WORKFLOW')?.trim() || 'supabase_restore.yml';

  const hasBackupJobs = activeJobs.some((j) => j.action === 'backup');
  const hasRestoreJobs = activeJobs.some((j) => j.action === 'restore');

  const [backupRuns, restoreRuns, recentJobsResp] = await Promise.all([
    hasBackupJobs ? fetchWorkflowRuns(ghTarget.token, ghTarget.owner, ghTarget.repo, backupWorkflow) : Promise.resolve([]),
    hasRestoreJobs ? fetchWorkflowRuns(ghTarget.token, ghTarget.owner, ghTarget.repo, restoreWorkflow) : Promise.resolve([]),
    adminClient.from('backup_jobs').select('github_run_id').not('github_run_id', 'is', null).limit(50),
  ]);

  const claimedRunIds = new Set<number>(
    (recentJobsResp.data || [])
      .map((r) => Number(r.github_run_id))
      .filter((n) => Number.isFinite(n) && n > 0)
  );

  let driveFiles = preloadedFiles;
  const loadDriveFilesOnce = async (): Promise<DriveFileItem[]> => {
    if (driveFiles) return driveFiles;
    try {
      const accessToken = await getGoogleAccessToken();
      const { folderId } = await resolveDriveFolderId(accessToken);
      driveFiles = await listDriveBackups(accessToken, folderId);
      return driveFiles;
    } catch {
      return [];
    }
  };

  for (const job of activeJobs) {
    const runs = job.action === 'restore' ? restoreRuns : backupRuns;
    if (runs.length === 0) continue;

    let matchedRun: Record<string, unknown> | undefined;
    if (job.github_run_id) {
      matchedRun = runs.find((r) => Number(r.id) === Number(job.github_run_id));
    } else {
      const jobCreatedMs = new Date(String(job.created_at)).getTime();
      const candidates = runs
        .filter((r) => {
          const rid = Number(r.id);
          if (!Number.isFinite(rid) || claimedRunIds.has(rid)) return false;
          const runCreatedMs = new Date(String(r.created_at || '')).getTime();
          return runCreatedMs >= jobCreatedMs - 15_000;
        })
        .sort((a, b) => new Date(String(a.created_at)).getTime() - new Date(String(b.created_at)).getTime());

      matchedRun = candidates[0];
      if (matchedRun?.id) {
        claimedRunIds.add(Number(matchedRun.id));
      }
    }

    if (!matchedRun) continue;

    const runId = Number(matchedRun.id);
    const ghStatus = String(matchedRun.status || '').toLowerCase();
    const ghConclusion = matchedRun.conclusion ? String(matchedRun.conclusion).toLowerCase() : null;
    const runStartedAt = matchedRun.run_started_at ? String(matchedRun.run_started_at) : String(matchedRun.created_at);
    const runUpdatedAt = matchedRun.updated_at ? String(matchedRun.updated_at) : new Date().toISOString();

    if (ghStatus === 'in_progress') {
      await adminClient
        .from('backup_jobs')
        .update({
          status: 'running',
          github_run_id: runId,
          started_at: runStartedAt,
        })
        .eq('id', job.id);
    } else if (ghStatus === 'completed') {
      if (ghConclusion === 'success') {
        let resolvedFilename = job.backup_filename ? String(job.backup_filename) : null;
        if (job.action === 'backup' && !resolvedFilename) {
          const files = await loadDriveFilesOnce();
          const jobStartMs = new Date(String(job.created_at)).getTime();
          const runEndMs = new Date(runUpdatedAt).getTime();
          const matchedFile = files
            .filter((f) => {
              if (f.name.startsWith('pre_restore_')) return false;
              const modMs = new Date(f.modifiedTime).getTime();
              return modMs >= jobStartMs - 15_000 && modMs <= runEndMs + 180_000;
            })
            .sort((a, b) => new Date(a.modifiedTime).getTime() - new Date(b.modifiedTime).getTime())[0];

          if (matchedFile) {
            resolvedFilename = matchedFile.name;
          }
        }

        await adminClient
          .from('backup_jobs')
          .update({
            status: 'completed',
            github_run_id: runId,
            started_at: runStartedAt,
            completed_at: runUpdatedAt,
            backup_filename: resolvedFilename,
            error_message: null,
          })
          .eq('id', job.id);
      } else {
        await adminClient
          .from('backup_jobs')
          .update({
            status: 'failed',
            github_run_id: runId,
            started_at: runStartedAt,
            completed_at: runUpdatedAt,
            error_message: `Workflow GitHub Actions terminé avec statut : ${ghConclusion || 'failure'} (Run #${runId})`,
          })
          .eq('id', job.id);
      }
    } else if (!job.github_run_id) {
      await adminClient
        .from('backup_jobs')
        .update({ github_run_id: runId })
        .eq('id', job.id);
    }
  }
}

async function dispatchGitHubWorkflow(
  workflowFile: string,
  inputs?: Record<string, string>
): Promise<void> {
  const { token, owner, repo, explicitRef } = normalizeGitHubTarget();
  const cleanWorkflow = workflowFile.trim().replace(/^.*[\\/]/, '');

  const ghHeaders = {
    Authorization: `Bearer ${token}`,
    Accept: 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'Content-Type': 'application/json',
    'User-Agent': 'StoreFlow-Backup-Admin',
  };

  // 1. Verify repository visibility / PAT access & resolve default_branch
  const repoUrl = `https://api.github.com/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}`;
  const repoResp = await fetch(repoUrl, { method: 'GET', headers: ghHeaders });
  if (!repoResp.ok) {
    const repoErr = await repoResp.text();
    throw new Error(
      `Dépôt GitHub '${owner}/${repo}' inaccessible (${repoResp.status}) : vérifiez GITHUB_OWNER, GITHUB_REPO et les droits du GITHUB_PAT sur ce dépôt. Détail : ${repoErr}`
    );
  }
  const repoData = await repoResp.json().catch(() => ({}));
  const ref = explicitRef || String(repoData?.default_branch || 'main');

  // 2. Dispatch workflow
  const dispatchUrl = `https://api.github.com/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/actions/workflows/${encodeURIComponent(cleanWorkflow)}/dispatches`;

  const payload: Record<string, unknown> = { ref };
  if (inputs && Object.keys(inputs).length > 0) {
    payload.inputs = inputs;
  }

  const resp = await fetch(dispatchUrl, {
    method: 'POST',
    headers: ghHeaders,
    body: JSON.stringify(payload),
  });

  if (!resp.ok) {
    const errText = await resp.text();
    if (resp.status === 404) {
      throw new Error(
        `Workflow '${cleanWorkflow}' introuvable ou sans permission Actions dans '${owner}/${repo}' (branche '${ref}'). Vérifiez que '.github/workflows/${cleanWorkflow}' est bien poussé sur '${ref}' et que GITHUB_PAT a 'Actions: Read and write'.`
      );
    }
    throw new Error(`Échec déclenchement GitHub Actions (${resp.status}) sur ${owner}/${repo}@${ref} (${cleanWorkflow}) : ${errText}`);
  }
}

function validateBackupFilename(filename: unknown): string {
  if (typeof filename !== 'string') {
    throw new Error('Paramètre backup_filename requis.');
  }
  const clean = filename.trim();
  if (!clean) {
    throw new Error('Nom de fichier de sauvegarde vide.');
  }
  if (clean.includes('..') || clean.includes('/') || clean.includes('\\')) {
    throw new Error('Nom de fichier invalide (caractères de chemin interdits).');
  }
  if (!/^[A-Za-z0-9._-]+$/.test(clean) || !clean.toLowerCase().endsWith('.enc')) {
    throw new Error('Format de fichier invalide : seul un fichier chiffré (.enc) est accepté.');
  }
  return clean;
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return jsonResponse({ error: 'Méthode non autorisée. Utilisez POST.' }, 405);
  }

  try {
    const supabaseUrl = requireEnv('SUPABASE_URL');
    const supabaseAnonKey = requireEnv('SUPABASE_ANON_KEY');
    const serviceRoleKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY');

    const authHeader = req.headers.get('Authorization');
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      return jsonResponse({ error: 'Jeton d\'authentification manquant.' }, 401);
    }

    // 1. Verify caller JWT
    const userClient = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: userData, error: userErr } = await userClient.auth.getUser();
    if (userErr || !userData?.user) {
      return jsonResponse({ error: 'Session invalide ou expirée.' }, 401);
    }

    const user = userData.user;

    // 2. Enforce strict Admin role via service_role lookup
    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: profile, error: profileErr } = await adminClient
      .from('profiles')
      .select('id, role, name')
      .eq('id', user.id)
      .maybeSingle();

    if (profileErr) {
      return jsonResponse({ error: `Erreur vérification profil : ${profileErr.message}` }, 500);
    }

    if (!profile || String(profile.role || '').toLowerCase() !== 'admin') {
      return jsonResponse({ error: 'Accès refusé : rôle administrateur requis.' }, 403);
    }

    const body: BackupAdminRequest = await req.json().catch(() => ({}));
    const action = body?.action;

    if (!action || !['list', 'backup', 'restore', 'sync_jobs'].includes(action)) {
      return jsonResponse({ error: "Action invalide. Valeurs autorisées : 'list', 'backup', 'restore', 'sync_jobs'." }, 400);
    }

    const requesterName = profile.name || user.email || 'Admin';

    // Action: sync_jobs
    if (action === 'sync_jobs') {
      await syncPendingJobs(adminClient);
      return jsonResponse({ success: true });
    }

    // Action: list
    if (action === 'list') {
      const accessToken = await getGoogleAccessToken();
      const { folderId, folderName } = await resolveDriveFolderId(accessToken);
      const files = await listDriveBackups(accessToken, folderId);
      await syncPendingJobs(adminClient, files);

      return jsonResponse({
        success: true,
        folderName,
        files,
      });
    }

    // Action: backup
    if (action === 'backup') {
      const workflowFile = Deno.env.get('GITHUB_BACKUP_WORKFLOW')?.trim() || 'backup.yml';

      const { data: job, error: insertErr } = await adminClient
        .from('backup_jobs')
        .insert({
          action: 'backup',
          status: 'queued',
          requested_by: user.id,
          requested_by_name: requesterName,
        })
        .select()
        .single();

      if (insertErr || !job) {
        return jsonResponse({ error: `Impossible de créer la tâche de sauvegarde : ${insertErr?.message}` }, 500);
      }

      try {
        await dispatchGitHubWorkflow(workflowFile);
      } catch (dispatchErr) {
        const msg = dispatchErr instanceof Error ? dispatchErr.message : String(dispatchErr);
        await adminClient
          .from('backup_jobs')
          .update({
            status: 'failed',
            error_message: msg,
            completed_at: new Date().toISOString(),
          })
          .eq('id', job.id);

        return jsonResponse({ error: msg }, 502);
      }

      return jsonResponse({
        success: true,
        message: 'Sauvegarde manuelle déclenchée sur GitHub Actions.',
        job,
      });
    }

    // Action: restore
    const backupFilename = validateBackupFilename(body?.backup_filename);
    const restoreWorkflow = Deno.env.get('GITHUB_RESTORE_WORKFLOW')?.trim() || 'supabase_restore.yml';

    // Prevent concurrent restore jobs
    const { data: activeRestores } = await adminClient
      .from('backup_jobs')
      .select('id, status')
      .eq('action', 'restore')
      .in('status', ['queued', 'running'])
      .limit(1);

    if (activeRestores && activeRestores.length > 0) {
      return jsonResponse({ error: 'Une restauration est déjà en cours. Veuillez patienter qu\'elle se termine.' }, 409);
    }

    // Verify file exists in Google Drive before queuing restore
    const accessToken = await getGoogleAccessToken();
    const { folderId } = await resolveDriveFolderId(accessToken);
    const files = await listDriveBackups(accessToken, folderId);
    const targetExists = files.some((f) => f.name === backupFilename);
    if (!targetExists) {
      return jsonResponse({ error: `Fichier '${backupFilename}' introuvable dans Google Drive.` }, 404);
    }

    const { data: job, error: insertErr } = await adminClient
      .from('backup_jobs')
      .insert({
        action: 'restore',
        status: 'queued',
        backup_filename: backupFilename,
        requested_by: user.id,
        requested_by_name: requesterName,
      })
      .select()
      .single();

    if (insertErr || !job) {
      return jsonResponse({ error: `Impossible de créer la tâche de restauration : ${insertErr?.message}` }, 500);
    }

    try {
      await dispatchGitHubWorkflow(restoreWorkflow, {
        backup_filename: backupFilename,
        job_id: String(job.id),
      });
    } catch (dispatchErr) {
      const msg = dispatchErr instanceof Error ? dispatchErr.message : String(dispatchErr);
      await adminClient
        .from('backup_jobs')
        .update({
          status: 'failed',
          error_message: msg,
          completed_at: new Date().toISOString(),
        })
        .eq('id', job.id);

      return jsonResponse({ error: msg }, 502);
    }

    return jsonResponse({
      success: true,
      message: `Restauration de '${backupFilename}' lancée.`,
      job,
    });
  } catch (err) {
    const message = err instanceof Error ? err.message : 'Erreur interne inattendue.';
    return jsonResponse({ error: message }, 500);
  }
});
