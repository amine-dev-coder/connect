using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class KpiTargetService : IKpiTargetService
    {
        private readonly SupabaseService _supabaseService;

        public KpiTargetService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<List<KpiTarget>> GetAllTargetsAsync()
        {
            var response = await _supabaseService.Client.From<KpiTarget>().Get();
            return response.Models
                .OrderBy(t => t.StartDate.Date)
                .ThenByDescending(t => t.UpdatedAt)
                .ToList();
        }

        public async Task<List<Profile>> GetDriversAsync()
        {
            var response = await _supabaseService.Client.From<Profile>()
                .Select("id, name, email, role, is_active")
                .Filter("role", Postgrest.Constants.Operator.Equals, "driver")
                .Get();

            return response.Models
                .Where(d => d.IsActive != false)
                .OrderBy(d => d.Name ?? d.Email ?? string.Empty)
                .ToList();
        }

        public async Task<KpiTarget?> AddTargetAsync(KpiTarget target)
        {
            target.StartDate = target.StartDate.Date;
            target.EndDate = target.EndDate.Date;
            target.CreatedAt = DateTime.UtcNow;
            target.UpdatedAt = DateTime.UtcNow;
            var response = await _supabaseService.Client.From<KpiTarget>().Insert(target);
            return response.Models.FirstOrDefault();
        }

        public async Task<KpiTarget?> UpdateTargetAsync(KpiTarget target)
        {
            target.StartDate = target.StartDate.Date;
            target.EndDate = target.EndDate.Date;
            target.UpdatedAt = DateTime.UtcNow;
            var response = await _supabaseService.Client.From<KpiTarget>().Update(target);
            return response.Models.FirstOrDefault();
        }

        public async Task<List<KpiTarget>> UpsertTargetsAsync(List<KpiTarget> targets)
        {
            if (targets.Count == 0) return new List<KpiTarget>();

            // Resolve existing primary key IDs by (metric_type, driver_id, start_date, end_date)
            // because uq_kpi_targets_scope_period is a NULL-safe expression index.
            var existing = await GetAllTargetsAsync();
            var now = DateTime.UtcNow;

            foreach (var t in targets)
            {
                t.StartDate = t.StartDate.Date;
                t.EndDate = t.EndDate.Date;

                var match = existing.FirstOrDefault(e =>
                    e.MetricType == t.MetricType &&
                    string.Equals(e.DriverId, t.DriverId, StringComparison.OrdinalIgnoreCase) &&
                    e.StartDate.Date == t.StartDate &&
                    e.EndDate.Date == t.EndDate);

                if (match != null)
                {
                    t.Id = match.Id;
                    t.CreatedAt = match.CreatedAt;
                }
                else if (t.CreatedAt == default)
                {
                    t.CreatedAt = now;
                }

                t.UpdatedAt = now;
            }

            var response = await _supabaseService.Client.From<KpiTarget>().Upsert(targets);
            return response.Models;
        }

        public async Task<bool> DeleteTargetAsync(string id)
        {
            if (string.IsNullOrWhiteSpace(id)) return false;
            await _supabaseService.Client.From<KpiTarget>().Where(x => x.Id == id).Delete();
            return true;
        }

        public async Task<decimal?> GetProratedTargetAsync(
            string metricType,
            DateTime filterStartDate,
            DateTime filterEndDate,
            string? driverId = null)
        {
            try
            {
                var start = filterStartDate.Date;
                var end = filterEndDate.Date < start ? start : filterEndDate.Date;

                var parameters = new Dictionary<string, object>
                {
                    { "p_metric_type", metricType },
                    { "p_start_date", start.ToString("yyyy-MM-dd") },
                    { "p_end_date", end.ToString("yyyy-MM-dd") }
                };

                if (!string.IsNullOrWhiteSpace(driverId) && Guid.TryParse(driverId, out var driverGuid))
                {
                    parameters["p_driver_id"] = driverGuid;
                }

                var response = await _supabaseService.Client.Rpc("get_prorated_kpi_target", parameters);
                if (string.IsNullOrWhiteSpace(response?.Content)) return 0m;

                using var doc = JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                return root.ValueKind switch
                {
                    JsonValueKind.Number => root.TryGetDecimal(out var val) ? val : (decimal)root.GetDouble(),
                    JsonValueKind.String => decimal.TryParse(root.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var parsed) ? parsed : 0m,
                    _ => 0m
                };
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"GetProratedTargetAsync error ({metricType}): {ex.Message}");
                return null;
            }
        }

        public async Task<List<MonthlyKpiSnapshot>> GetMonthlyKpiHistoryAsync(int year)
        {
            var results = new List<MonthlyKpiSnapshot>();
            var parameters = new Dictionary<string, object> { { "p_year", year } };
            var response = await _supabaseService.Client.Rpc("get_monthly_kpi_history", parameters);

            if (string.IsNullOrWhiteSpace(response?.Content)) return results;

            using var doc = JsonDocument.Parse(response.Content);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return results;

            foreach (var el in doc.RootElement.EnumerateArray())
            {
                results.Add(new MonthlyKpiSnapshot(
                    Month: ReadInt(el, "month_num"),
                    Revenue: ReadDecimal(el, "revenue"),
                    NetProfit: ReadDecimal(el, "net_profit"),
                    PrevRevenue: ReadDecimal(el, "prev_revenue"),
                    PrevNetProfit: ReadDecimal(el, "prev_net_profit")));
            }
            return results;
        }

        public async Task<List<DriverMonthlyKpiSnapshot>> GetDriverMonthlyKpiHistoryAsync(string driverId, int year)
        {
            var results = new List<DriverMonthlyKpiSnapshot>();
            if (!Guid.TryParse(driverId, out var driverGuid)) return results;

            var parameters = new Dictionary<string, object>
            {
                { "p_driver_id", driverGuid },
                { "p_year", year }
            };
            var response = await _supabaseService.Client.Rpc("get_driver_monthly_kpi_history", parameters);

            if (string.IsNullOrWhiteSpace(response?.Content)) return results;

            using var doc = JsonDocument.Parse(response.Content);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return results;

            foreach (var el in doc.RootElement.EnumerateArray())
            {
                results.Add(new DriverMonthlyKpiSnapshot(
                    Month: ReadInt(el, "month_num"),
                    Revenue: ReadDecimal(el, "revenue"),
                    Collections: ReadDecimal(el, "collections"),
                    PrevRevenue: ReadDecimal(el, "prev_revenue"),
                    PrevCollections: ReadDecimal(el, "prev_collections")));
            }
            return results;
        }

        public async Task<List<DriverRevenueShare>> GetDriverRevenueSharesAsync(int year)
        {
            var results = new List<DriverRevenueShare>();
            var parameters = new Dictionary<string, object> { { "p_year", year } };
            var response = await _supabaseService.Client.Rpc("get_driver_revenue_shares", parameters);

            if (string.IsNullOrWhiteSpace(response?.Content)) return results;

            using var doc = JsonDocument.Parse(response.Content);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return results;

            foreach (var el in doc.RootElement.EnumerateArray())
            {
                results.Add(new DriverRevenueShare(
                    DriverId: el.TryGetProperty("driver_id", out var idEl) ? (idEl.GetString() ?? string.Empty) : string.Empty,
                    DriverName: el.TryGetProperty("driver_name", out var nameEl) ? (nameEl.GetString() ?? "Livreur") : "Livreur",
                    DriverEmail: el.TryGetProperty("driver_email", out var mailEl) ? (mailEl.GetString() ?? string.Empty) : string.Empty,
                    Revenue: ReadDecimal(el, "revenue"),
                    Collections: ReadDecimal(el, "collections"),
                    PrevRevenue: ReadDecimal(el, "prev_revenue"),
                    PrevCollections: ReadDecimal(el, "prev_collections")));
            }
            return results;
        }

        public async Task<CascadeTargetsResult> CascadeCompanyTargetsAsync(
            int year,
            decimal teamPoolRatio,
            List<DriverWeightInput> driverWeights,
            bool includeExceptions,
            bool preserveManual,
            decimal? collectionsRatio)
        {
            var weightsPayload = driverWeights
                .Where(w => !string.IsNullOrWhiteSpace(w.DriverId) && w.Weight > 0m)
                .Select(w => new Dictionary<string, object>
                {
                    { "driver_id", w.DriverId },
                    { "weight", Math.Round(w.Weight, 6) }
                })
                .ToList();

            var parameters = new Dictionary<string, object>
            {
                { "p_year", year },
                { "p_team_pool_ratio", Math.Round(teamPoolRatio, 4) },
                { "p_driver_weights", weightsPayload },
                { "p_include_exceptions", includeExceptions },
                { "p_preserve_manual", preserveManual }
            };

            if (collectionsRatio.HasValue)
            {
                parameters["p_collections_ratio"] = Math.Round(collectionsRatio.Value, 4);
            }

            var response = await _supabaseService.Client.Rpc("cascade_company_kpi_targets", parameters);
            if (string.IsNullOrWhiteSpace(response?.Content))
            {
                throw new InvalidOperationException("Réponse vide du serveur lors de la répartition des objectifs.");
            }

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            decimal? parsedColRatio = null;
            if (root.TryGetProperty("collections_ratio", out var colEl) &&
                colEl.ValueKind != JsonValueKind.Null &&
                colEl.ValueKind != JsonValueKind.Undefined)
            {
                parsedColRatio = ReadDecimal(root, "collections_ratio");
            }

            return new CascadeTargetsResult(
                Year: ReadInt(root, "year"),
                DriverCount: ReadInt(root, "driver_count"),
                TeamPoolRatio: ReadDecimal(root, "team_pool_ratio"),
                CollectionsRatio: parsedColRatio,
                DistributedTotal: ReadDecimal(root, "distributed_total"),
                AppliedRevenueRows: ReadInt(root, "applied_revenue_rows"),
                SkippedManualRevenueRows: ReadInt(root, "skipped_manual_revenue_rows"),
                AppliedCollectionsRows: ReadInt(root, "applied_collections_rows"),
                SkippedManualCollectionsRows: ReadInt(root, "skipped_manual_collections_rows"),
                DeletedZeroRows: ReadInt(root, "deleted_zero_rows"));
        }

        private static decimal ReadDecimal(JsonElement el, string prop)
        {
            if (!el.TryGetProperty(prop, out var val)) return 0m;
            return val.ValueKind switch
            {
                JsonValueKind.Number => val.TryGetDecimal(out var d) ? d : (decimal)val.GetDouble(),
                JsonValueKind.String => decimal.TryParse(val.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var d2) ? d2 : 0m,
                _ => 0m
            };
        }

        private static int ReadInt(JsonElement el, string prop)
        {
            if (!el.TryGetProperty(prop, out var val)) return 0;
            return val.ValueKind switch
            {
                JsonValueKind.Number => val.TryGetInt32(out var i) ? i : (int)Math.Round(val.GetDouble()),
                JsonValueKind.String => int.TryParse(val.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var i2) ? i2 : 0,
                _ => 0
            };
        }
    }
}
