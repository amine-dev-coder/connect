using System;
using System.Collections.Generic;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class CloudBackupService : ICloudBackupService
    {
        private static readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(45) };
        private readonly SupabaseService _supabaseService;

        public CloudBackupService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<bool> EnsureCurrentUserIsAdminAsync()
        {
            var profile = await _supabaseService.GetCurrentUserProfileAsync(forceRefresh: true);
            return profile != null && string.Equals(profile.Role?.Trim(), "admin", StringComparison.OrdinalIgnoreCase);
        }

        public async Task<CloudBackupListResult> ListBackupsAsync(CancellationToken cancellationToken = default)
        {
            var root = await InvokeBackupAdminAsync(new { action = "list" }, cancellationToken);
            var result = new CloudBackupListResult
            {
                FolderName = root.Value<string>("folderName") ?? "StoreFlow-Backups"
            };

            if (root["files"] is JArray filesArr)
            {
                foreach (var item in filesArr.OfType<JObject>())
                {
                    result.Files.Add(new CloudBackupFileItem
                    {
                        Id = item.Value<string>("id") ?? string.Empty,
                        Name = item.Value<string>("name") ?? string.Empty,
                        Size = item.Value<long?>("size") ?? 0L,
                        ModifiedTime = item.Value<DateTime?>("modifiedTime")
                    });
                }
            }

            return result;
        }

        public async Task<CloudBackupDispatchResult> TriggerBackupAsync(CancellationToken cancellationToken = default)
        {
            var root = await InvokeBackupAdminAsync(new { action = "backup" }, cancellationToken);
            return new CloudBackupDispatchResult
            {
                Message = root.Value<string>("message") ?? "Sauvegarde déclenchée.",
                Job = ParseJobToken(root["job"] as JObject)
            };
        }

        public async Task<CloudBackupDispatchResult> TriggerRestoreAsync(string backupFilename, CancellationToken cancellationToken = default)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(backupFilename);
            var root = await InvokeBackupAdminAsync(new
            {
                action = "restore",
                backup_filename = backupFilename.Trim()
            }, cancellationToken);

            return new CloudBackupDispatchResult
            {
                Message = root.Value<string>("message") ?? "Restauration lancée.",
                Job = ParseJobToken(root["job"] as JObject)
            };
        }

        public async Task SyncActiveJobsAsync(CancellationToken cancellationToken = default)
        {
            await InvokeBackupAdminAsync(new { action = "sync_jobs" }, cancellationToken);
        }

        public async Task<List<BackupJobRecord>> GetRecentJobsAsync(int limit = 25)
        {
            var resp = await _supabaseService.Client.From<BackupJobRecord>()
                .Select("id, action, status, backup_filename, pre_restore_filename, requested_by, requested_by_name, github_run_id, error_message, created_at, started_at, completed_at")
                .Order(j => j.CreatedAt, Postgrest.Constants.Ordering.Descending)
                .Range(0, Math.Max(limit - 1, 0))
                .Get();

            return resp?.Models ?? new List<BackupJobRecord>();
        }

        private async Task<JObject> InvokeBackupAdminAsync(object payload, CancellationToken cancellationToken)
        {
            if (!await EnsureCurrentUserIsAdminAsync())
                throw new UnauthorizedAccessException("Accès refusé : seul un administrateur peut accéder aux sauvegardes et restaurations.");

            var accessToken = _supabaseService.Client.Auth.CurrentSession?.AccessToken;
            if (string.IsNullOrWhiteSpace(accessToken))
                throw new UnauthorizedAccessException("Session expirée. Veuillez vous reconnecter.");

            var endpoint = $"{Constants.SupabaseUrl.TrimEnd('/')}/functions/v1/backup-admin";
            using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
            req.Headers.Add("apikey", Constants.SupabaseAnonKey);
            req.Content = new StringContent(JsonConvert.SerializeObject(payload), Encoding.UTF8, "application/json");

            using var resp = await _http.SendAsync(req, cancellationToken);
            string body = await resp.Content.ReadAsStringAsync(cancellationToken);

            JObject? parsed = null;
            if (!string.IsNullOrWhiteSpace(body))
            {
                try { parsed = JObject.Parse(body); }
                catch { parsed = null; }
            }

            if (!resp.IsSuccessStatusCode)
            {
                string errMsg = parsed?.Value<string>("error")
                    ?? parsed?.Value<string>("message")
                    ?? (string.IsNullOrWhiteSpace(body) ? $"Erreur HTTP {(int)resp.StatusCode}" : body);
                throw new InvalidOperationException(errMsg);
            }

            return parsed ?? new JObject();
        }

        private static BackupJobRecord? ParseJobToken(JObject? jobObj)
        {
            if (jobObj == null) return null;
            if (!Guid.TryParse(jobObj.Value<string>("id"), out var jobId)) return null;

            return new BackupJobRecord
            {
                Id = jobId,
                Action = jobObj.Value<string>("action") ?? string.Empty,
                Status = jobObj.Value<string>("status") ?? "queued",
                BackupFilename = jobObj.Value<string>("backup_filename"),
                PreRestoreFilename = jobObj.Value<string>("pre_restore_filename"),
                RequestedBy = Guid.TryParse(jobObj.Value<string>("requested_by"), out var rb) ? rb : null,
                RequestedByName = jobObj.Value<string>("requested_by_name"),
                GithubRunId = jobObj.Value<long?>("github_run_id"),
                ErrorMessage = jobObj.Value<string>("error_message"),
                CreatedAt = jobObj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                StartedAt = jobObj.Value<DateTime?>("started_at"),
                CompletedAt = jobObj.Value<DateTime?>("completed_at")
            };
        }
    }
}
