using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Postgrest.Responses;

namespace StoreFlow.Desktop.Services
{
    public class AnalyticsService : IAnalyticsService
    {
        private readonly SupabaseService _supabaseService;

        public AnalyticsService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<BaseResponse> GetDashboardMasterKpiAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_dashboard_master_kpi", parameters);
        }

        public async Task<BaseResponse> GetDashboardAnalyticsAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_dashboard_analytics", parameters);
        }

        public async Task<BaseResponse> GetDriverPerformanceSummaryAsync(DateTime startDate, DateTime endDate)
        {
            var parameters = new Dictionary<string, object>
            {
                { "p_start_date", startDate.Date.ToString("yyyy-MM-dd") },
                { "p_end_date", endDate.Date.ToString("yyyy-MM-dd") }
            };
            return await _supabaseService.Client.Rpc("get_driver_performance_summary", parameters);
        }

        public async Task<BaseResponse> GetActiveClientsForFiltersAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_active_clients_for_filters", parameters);
        }

        public async Task<BaseResponse> GetComprehensiveFinancialReportAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_comprehensive_financial_report", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsPnlAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_pnl", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsSalesAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_sales", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsPurchasesAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_purchases", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsExpensesAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_expenses", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsInventoryAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_inventory", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsLiquidityAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_liquidity", parameters);
        }

        public async Task<BaseResponse> GetAnalyticsDebtsAsync(Dictionary<string, object> parameters)
        {
            ArgumentNullException.ThrowIfNull(parameters);
            return await _supabaseService.Client.Rpc("get_analytics_debts", parameters);
        }

        public async Task<AdminDeficitProductsResult> GetAdminDeficitProductsAsync()
        {
            var res = new AdminDeficitProductsResult();
            var resp = await _supabaseService.Client.Rpc("get_admin_deficit_products", null);
            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return res;

            using var doc = JsonDocument.Parse(resp.Content);
            var root = doc.RootElement;
            res.TotalProductsCount = root.TryGetProperty("total_products_count", out var p1) ? p1.GetInt32() : 0;
            res.TotalDeficitUnits = root.TryGetProperty("total_deficit_units", out var p2) && p2.TryGetDecimal(out var du) ? du : 0m;
            res.UncostedCount = root.TryGetProperty("uncosted_count", out var p3) ? p3.GetInt32() : 0;

            if (root.TryGetProperty("items", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in arr.EnumerateArray())
                {
                    if (!el.TryGetProperty("product_id", out var pidEl) || !Guid.TryParse(pidEl.GetString(), out var pid))
                        continue;

                    DateTime? earliest = null;
                    if (el.TryGetProperty("earliest_deficit_at", out var dtEl) && dtEl.ValueKind == JsonValueKind.String &&
                        DateTime.TryParse(dtEl.GetString(), System.Globalization.CultureInfo.InvariantCulture,
                            System.Globalization.DateTimeStyles.AdjustToUniversal, out var parsedDt))
                    {
                        earliest = parsedDt;
                    }

                    res.Items.Add(new AdminDeficitProductItem
                    {
                        ProductId = pid,
                        ProductName = el.TryGetProperty("product_name", out var nEl) ? nEl.GetString() ?? string.Empty : string.Empty,
                        ProductReference = el.TryGetProperty("product_reference", out var rEl) ? rEl.GetString() ?? string.Empty : string.Empty,
                        ProductBrand = el.TryGetProperty("product_brand", out var bEl) ? bEl.GetString() ?? string.Empty : string.Empty,
                        StockActuel = el.TryGetProperty("stock_actuel", out var sEl) && sEl.TryGetInt32(out var sa) ? sa : 0,
                        BuyingPrice = el.TryGetProperty("buying_price", out var bpEl) && bpEl.TryGetDecimal(out var bp) ? bp : 0m,
                        DeficitQty = el.TryGetProperty("deficit_qty", out var dqEl) && dqEl.TryGetDecimal(out var dq) ? dq : 0m,
                        UncostedQty = el.TryGetProperty("uncosted_qty", out var uqEl) && uqEl.TryGetDecimal(out var uq) ? uq : 0m,
                        ProvisionalUnitCost = el.TryGetProperty("provisional_unit_cost", out var pcEl) && pcEl.TryGetDecimal(out var pc) ? pc : 0m,
                        HasZeroCost = el.TryGetProperty("has_zero_cost", out var zEl) && zEl.ValueKind == JsonValueKind.True,
                        EarliestDeficitAt = earliest,
                        DeficitBatchesCount = el.TryGetProperty("deficit_batches_count", out var bcEl) && bcEl.TryGetInt32(out var bc) ? bc : 0,
                        LatestSaleRef = el.TryGetProperty("latest_sale_ref", out var refEl) ? refEl.GetString() ?? "-" : "-"
                    });
                }
            }

            return res;
        }
    }
}
