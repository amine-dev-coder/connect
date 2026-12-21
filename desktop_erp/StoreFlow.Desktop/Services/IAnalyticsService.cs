using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Postgrest.Responses;

namespace StoreFlow.Desktop.Services
{
    public sealed class AdminDeficitProductItem
    {
        public Guid ProductId { get; set; }
        public string ProductName { get; set; } = string.Empty;
        public string ProductReference { get; set; } = string.Empty;
        public string ProductBrand { get; set; } = string.Empty;
        public int StockActuel { get; set; }
        public decimal BuyingPrice { get; set; }
        public decimal DeficitQty { get; set; }
        public decimal UncostedQty { get; set; }
        public decimal ProvisionalUnitCost { get; set; }
        public bool HasZeroCost { get; set; }
        public DateTime? EarliestDeficitAt { get; set; }
        public int DeficitBatchesCount { get; set; }
        public string LatestSaleRef { get; set; } = "-";

        public string MetaDisplay => string.Join("  •  ", new[]
        {
            string.IsNullOrWhiteSpace(ProductReference) ? null : $"Réf: {ProductReference}",
            string.IsNullOrWhiteSpace(ProductBrand) ? null : ProductBrand
        }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public string EarliestDateDisplay => EarliestDeficitAt.HasValue
            ? StoreFlow.Desktop.Utils.AlgiersTimeHelper.ToAlgiersTime(
                EarliestDeficitAt.Value.Kind == DateTimeKind.Utc
                    ? EarliestDeficitAt.Value
                    : DateTime.SpecifyKind(EarliestDeficitAt.Value, DateTimeKind.Utc)).ToString("dd/MM/yyyy HH:mm")
            : "-";

        public string CostBadgeText => HasZeroCost
            ? "0,00 DA (À chiffrer)"
            : $"{ProvisionalUnitCost:N2} DA";
    }

    public sealed class AdminDeficitProductsResult
    {
        public int TotalProductsCount { get; set; }
        public decimal TotalDeficitUnits { get; set; }
        public int UncostedCount { get; set; }
        public List<AdminDeficitProductItem> Items { get; set; } = new();
    }

    public interface IAnalyticsService
    {
        Task<BaseResponse> GetDashboardMasterKpiAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetDashboardAnalyticsAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetDriverPerformanceSummaryAsync(DateTime startDate, DateTime endDate);
        Task<BaseResponse> GetActiveClientsForFiltersAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetComprehensiveFinancialReportAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsPnlAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsSalesAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsPurchasesAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsExpensesAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsInventoryAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsLiquidityAsync(Dictionary<string, object> parameters);
        Task<BaseResponse> GetAnalyticsDebtsAsync(Dictionary<string, object> parameters);
        Task<AdminDeficitProductsResult> GetAdminDeficitProductsAsync();
    }
}
