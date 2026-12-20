using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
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
                var response = await _supabase.Rpc("get_current_inventory_value", new Dictionary<string, object>());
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
                var response = await _supabase.Rpc("get_inventory_value_breakdown", new Dictionary<string, object>());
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
                var response = await _supabase.Rpc("get_inventory_30_day_trend", new Dictionary<string, object>());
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

        public async Task<decimal> GetPositiveFifoStockAsync(Guid productId, decimal fallback = 0m)
        {
            try
            {
                var response = await _supabase.Rpc("get_product_positive_fifo_qty", new Dictionary<string, object>
                {
                    { "p_product_id", productId }
                });
                var raw = response?.Content?.Trim().Trim('"');
                if (!string.IsNullOrWhiteSpace(raw) &&
                    decimal.TryParse(raw, System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var qty))
                {
                    return qty;
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"GetPositiveFifoStockAsync Error: {ex.Message}");
            }
            return Math.Max(0m, fallback);
        }

        public async Task<(bool Success, string Message)> ProcessStockAdjustmentAsync(Guid productId, decimal qty, decimal cost, string reason, Guid driverId, Guid? registerId = null)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_product_id", productId },
                    { "p_adjustment_qty", qty },
                    { "p_unit_cost", cost },
                    { "p_reason", reason },
                    { "p_driver_id", driverId },
                    { "p_register_id", registerId.HasValue ? registerId.Value : null! }
                };

                await _supabase.Rpc("process_stock_adjustment", parameters);
                (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.InvalidateProducts();
                return (true, "Ajustement de stock enregistré avec succès.");
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"ProcessStockAdjustmentAsync Error: {ex.Message}");
                return (false, ExtractReadableError(ex.Message));
            }
        }

        private static string ExtractReadableError(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
                return "Une erreur s'est produite lors de l'ajustement du stock.";

            try
            {
                int braceStart = raw.IndexOf('{');
                int braceEnd = raw.LastIndexOf('}');
                if (braceStart >= 0 && braceEnd > braceStart)
                {
                    var obj = JObject.Parse(raw[braceStart..(braceEnd + 1)]);
                    var msg = obj["message"]?.ToString();
                    if (!string.IsNullOrWhiteSpace(msg))
                        return FormatKnownStockError(msg);
                }
            }
            catch
            {
                // Ignore JSON parse fallback
            }

            return FormatKnownStockError(raw);
        }

        private static string FormatKnownStockError(string msg)
        {
            if (msg.Contains("Insufficient stock in FIFO batches", StringComparison.OrdinalIgnoreCase))
                return "Stock FIFO insuffisant dans les lots ouverts pour déduire cette quantité.";
            return msg;
        }
    }
}
