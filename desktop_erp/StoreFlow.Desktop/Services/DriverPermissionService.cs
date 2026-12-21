using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class DriverPermissionService : IDriverPermissionService
    {
        private readonly SupabaseService _supabaseService;

        public DriverPermissionService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<MyDriverPermissionsResult> GetMyDriverPermissionsAsync(CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var response = await _supabaseService.Client.Rpc("get_my_driver_permissions", new Dictionary<string, object?>());
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide lors du chargement des droits utilisateur.");

            var root = JObject.Parse(response.Content);
            var parsed = ParseMyPermissions(root);
            _supabaseService.SetUserPermissions(parsed.Permissions, parsed.Preset);
            return parsed;
        }

        public async Task<DriverPermissionsWorkspaceResult> GetAdminWorkspaceAsync(CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var response = await _supabaseService.Client.Rpc("get_admin_driver_permissions_workspace", new Dictionary<string, object?>());
            cancellationToken.ThrowIfCancellationRequested();

            var result = new DriverPermissionsWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["defaults"] is JObject defObj)
            {
                result.Defaults = ParsePermissionMap(defObj, DriverPermissionKeys.BuildDefaultDriverPermissions());
            }

            if (root["presets"] is JObject presetsObj)
            {
                foreach (var prop in presetsObj.Properties())
                {
                    if (prop.Value is JObject pObj)
                    {
                        result.Presets[prop.Name] = ParsePermissionMap(pObj, result.Defaults);
                    }
                }
            }

            if (root["drivers"] is JArray driversArr)
            {
                foreach (var row in driversArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("driver_id"), out var did))
                        continue;

                    result.Drivers.Add(new DriverPermissionSummaryDto
                    {
                        DriverId = did,
                        Name = row.Value<string?>("name") ?? "Vendeur",
                        Email = row.Value<string?>("email") ?? string.Empty,
                        Phone = row.Value<string?>("phone") ?? string.Empty,
                        IsActive = row.Value<bool?>("is_active") ?? true,
                        Preset = row.Value<string?>("preset") ?? "standard_driver",
                        UpdatedAt = row.Value<DateTime?>("updated_at"),
                        UpdatedByName = row.Value<string?>("updated_by_name"),
                        Permissions = ParsePermissionMap(row["permissions"] as JObject, result.Defaults)
                    });
                }
            }

            if (root["audit_logs"] is JArray logsArr)
            {
                foreach (var row in logsArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var logId))
                        continue;
                    Guid.TryParse(row.Value<string?>("driver_id"), out var did);
                    Guid? changedBy = Guid.TryParse(row.Value<string?>("changed_by"), out var cb) ? cb : null;

                    var oldMap = ParsePermissionMap(row["old_permissions"] as JObject, null);
                    var newMap = ParsePermissionMap(row["new_permissions"] as JObject, result.Defaults);

                    result.AuditLogs.Add(new DriverPermissionAuditDto
                    {
                        Id = logId,
                        DriverId = did,
                        DriverName = row.Value<string?>("driver_name") ?? "Vendeur",
                        ChangedBy = changedBy,
                        ChangedByName = row.Value<string?>("changed_by_name") ?? "Système",
                        OldPreset = row.Value<string?>("old_preset"),
                        NewPreset = row.Value<string?>("new_preset") ?? "custom",
                        OldPermissions = oldMap,
                        NewPermissions = newMap,
                        Reason = row.Value<string?>("reason"),
                        ChangedAt = row.Value<DateTime?>("changed_at") ?? DateTime.UtcNow,
                        ChangesSummaryText = BuildDiffSummary(oldMap, newMap)
                    });
                }
            }

            return result;
        }

        public async Task<UpsertDriverPermissionsResult> UpsertDriverPermissionsAsync(
            Guid driverId,
            string preset,
            IDictionary<string, bool> permissions,
            string? reason = null,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var cleanPerms = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            foreach (var key in DriverPermissionKeys.AllKeys)
            {
                cleanPerms[key] = permissions != null && permissions.TryGetValue(key, out bool val) && val;
            }

            var parameters = new Dictionary<string, object?>
            {
                { "p_driver_id", driverId },
                { "p_preset", string.IsNullOrWhiteSpace(preset) ? "custom" : preset.Trim().ToLowerInvariant() },
                { "p_permissions", cleanPerms },
                { "p_reason", string.IsNullOrWhiteSpace(reason) ? null : reason.Trim() }
            };

            var response = await _supabaseService.Client.Rpc("upsert_driver_permissions", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide lors de l'enregistrement des droits vendeur.");

            var root = JObject.Parse(response.Content);
            return new UpsertDriverPermissionsResult
            {
                Success = root.Value<bool?>("success") ?? false,
                DriverId = Guid.TryParse(root.Value<string?>("driver_id"), out var did) ? did : driverId,
                Preset = root.Value<string?>("preset") ?? preset,
                UpdatedAt = root.Value<DateTime?>("updated_at") ?? DateTime.UtcNow,
                Permissions = ParsePermissionMap(root["permissions"] as JObject, cleanPerms)
            };
        }

        public static MyDriverPermissionsResult ParseMyPermissions(JObject root)
        {
            var isAdmin = root.Value<bool?>("is_admin") ?? string.Equals(root.Value<string?>("role"), "admin", StringComparison.OrdinalIgnoreCase);
            var fallback = isAdmin
                ? DriverPermissionKeys.BuildAdminFullPermissions()
                : DriverPermissionKeys.BuildDefaultDriverPermissions();

            return new MyDriverPermissionsResult
            {
                UserId = root.Value<string?>("user_id") ?? string.Empty,
                Role = root.Value<string?>("role") ?? string.Empty,
                IsAdmin = isAdmin,
                Preset = root.Value<string?>("preset") ?? (isAdmin ? "admin_full" : "standard_driver"),
                UpdatedAt = root.Value<DateTime?>("updated_at"),
                Permissions = ParsePermissionMap(root["permissions"] as JObject, fallback)
            };
        }

        public static Dictionary<string, bool> ParsePermissionMap(JObject? obj, Dictionary<string, bool>? fallback)
        {
            var result = fallback != null
                ? new Dictionary<string, bool>(fallback, StringComparer.OrdinalIgnoreCase)
                : new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);

            if (obj == null) return result;
            foreach (var prop in obj.Properties())
            {
                if (prop.Value.Type == JTokenType.Boolean)
                {
                    result[prop.Name] = prop.Value.Value<bool>();
                }
            }
            return result;
        }

        private static string BuildDiffSummary(Dictionary<string, bool> oldMap, Dictionary<string, bool> newMap)
        {
            if (oldMap == null || oldMap.Count == 0)
            {
                int enabled = newMap.Count(kv => kv.Value);
                return $"{enabled} droit(s) actif(s)";
            }

            var added = new List<string>();
            var removed = new List<string>();
            foreach (var key in DriverPermissionKeys.AllKeys)
            {
                bool oldVal = oldMap.TryGetValue(key, out var ov) && ov;
                bool newVal = newMap.TryGetValue(key, out var nv) && nv;
                if (oldVal == newVal) continue;
                if (newVal) added.Add($"+{key}");
                else removed.Add($"-{key}");
            }

            if (added.Count == 0 && removed.Count == 0)
                return "Aucun changement de bascule (motif / profil mis à jour)";

            var parts = new List<string>();
            if (added.Count > 0) parts.Add($"Activés: {string.Join(", ", added)}");
            if (removed.Count > 0) parts.Add($"Révoqués: {string.Join(", ", removed)}");
            return string.Join(" | ", parts);
        }
    }
}
