using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public sealed record MonthlyKpiSnapshot(
        int Month,
        decimal Revenue,
        decimal NetProfit,
        decimal PrevRevenue,
        decimal PrevNetProfit);

    public sealed record DriverMonthlyKpiSnapshot(
        int Month,
        decimal Revenue,
        decimal Collections,
        decimal PrevRevenue,
        decimal PrevCollections);

    public sealed record DriverRevenueShare(
        string DriverId,
        string DriverName,
        string DriverEmail,
        decimal Revenue,
        decimal Collections,
        decimal PrevRevenue,
        decimal PrevCollections);

    public sealed record DriverWeightInput(
        string DriverId,
        decimal Weight);

    public sealed record CascadeTargetsResult(
        int Year,
        int DriverCount,
        decimal TeamPoolRatio,
        decimal? CollectionsRatio,
        decimal DistributedTotal,
        int AppliedRevenueRows,
        int SkippedManualRevenueRows,
        int AppliedCollectionsRows,
        int SkippedManualCollectionsRows,
        int DeletedZeroRows);

    public interface IKpiTargetService
    {
        Task<List<KpiTarget>> GetAllTargetsAsync();
        Task<List<Profile>> GetDriversAsync();
        Task<KpiTarget?> AddTargetAsync(KpiTarget target);
        Task<KpiTarget?> UpdateTargetAsync(KpiTarget target);
        Task<List<KpiTarget>> UpsertTargetsAsync(List<KpiTarget> targets);
        Task<bool> DeleteTargetAsync(string id);
        Task<decimal?> GetProratedTargetAsync(string metricType, DateTime filterStartDate, DateTime filterEndDate, string? driverId = null);
        Task<List<MonthlyKpiSnapshot>> GetMonthlyKpiHistoryAsync(int year);
        Task<List<DriverMonthlyKpiSnapshot>> GetDriverMonthlyKpiHistoryAsync(string driverId, int year);
        Task<List<DriverRevenueShare>> GetDriverRevenueSharesAsync(int year);
        Task<CascadeTargetsResult> CascadeCompanyTargetsAsync(
            int year,
            decimal teamPoolRatio,
            List<DriverWeightInput> driverWeights,
            bool includeExceptions,
            bool preserveManual,
            decimal? collectionsRatio);
    }
}
