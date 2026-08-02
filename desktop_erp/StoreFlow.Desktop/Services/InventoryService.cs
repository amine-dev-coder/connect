using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Newtonsoft.Json;
using StoreFlow.Desktop.Models;
using Supabase;

namespace StoreFlow.Desktop.Services
{
    public class InventoryService : IInventoryService
    {
        private readonly Client _supabase;

        public InventoryService(SupabaseService supabaseService)
        {
            _supabase = supabaseService.Client;
        }

        public async Task<decimal> GetCurrentInventoryValueAsync()
        {
            try
            {
                var response = await _supabase.Rpc("get_current_inventory_value", null);
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    return Convert.ToDecimal(response.Content);
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"GetCurrentInventoryValueAsync Error: {ex.Message}");
            }
            return 0m;
        }

        public async Task<List<InventoryValueBreakdown>> GetInventoryValueBreakdownAsync()
        {
            try
            {
                var response = await _supabase.Rpc("get_inventory_value_breakdown", null);
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    return JsonConvert.DeserializeObject<List<InventoryValueBreakdown>>(response.Content) ?? new List<InventoryValueBreakdown>();
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"GetInventoryValueBreakdownAsync Error: {ex.Message}");
            }
            return new List<InventoryValueBreakdown>();
        }

        public async Task<List<InventoryTrendItem>> GetInventory30DayTrendAsync()
        {
            try
            {
                var response = await _supabase.Rpc("get_inventory_30_day_trend", null);
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    return JsonConvert.DeserializeObject<List<InventoryTrendItem>>(response.Content) ?? new List<InventoryTrendItem>();
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"GetInventory30DayTrendAsync Error: {ex.Message}");
            }
            return new List<InventoryTrendItem>();
        }

        public async Task<bool> ProcessStockAdjustmentAsync(Guid productId, decimal qty, decimal cost, string reason, Guid driverId, Guid? registerId = null)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_product_id", productId },
                    { "p_adjustment_qty", qty },
                    { "p_unit_cost", cost },
                    { "p_reason", reason },
                    { "p_driver_id", driverId }
                };

                if (registerId.HasValue)
                {
                    parameters.Add("p_register_id", registerId.Value);
                }
                else
                {
                    // Assuming null parameter is accepted by Supabase if it's optional, 
                    // or explicitly pass a null Guid which Postgres will accept as UUID NULL
                    parameters.Add("p_register_id", null);
                }

                var response = await _supabase.Rpc("process_stock_adjustment", parameters);
                return true;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"ProcessStockAdjustmentAsync Error: {ex.Message}");
                return false;
            }
        }
    }
}
