using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IInventoryService
    {
        Task<decimal> GetCurrentInventoryValueAsync();
        Task<List<InventoryValueBreakdown>> GetInventoryValueBreakdownAsync();
        Task<List<InventoryTrendItem>> GetInventory30DayTrendAsync();
        Task<decimal> GetPositiveFifoStockAsync(Guid productId, decimal fallback = 0m);
        Task<(bool Success, string Message)> ProcessStockAdjustmentAsync(Guid productId, decimal qty, decimal cost, string reason, Guid driverId, Guid? registerId = null);
    }
}
