using System;
using System.Threading.Tasks;

namespace StoreFlow.Desktop.Services
{
    public class DebtService : IDebtService
    {
        private readonly SupabaseService _supabaseService;

        public DebtService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<decimal> GetTotalCustomerDebtsAsync()
        {
            try
            {
                var response = await _supabaseService.Client.Rpc("get_total_customer_debts", null);
                if (response != null && decimal.TryParse(response.Content, out var debt))
                {
                    return debt;
                }
                return 0;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error fetching customer debts: {ex.Message}");
                return 0;
            }
        }

        public async Task<decimal> GetTotalSupplierDebtsAsync()
        {
            try
            {
                var response = await _supabaseService.Client.Rpc("get_total_supplier_debts", null);
                if (response != null && decimal.TryParse(response.Content, out var debt))
                {
                    return debt;
                }
                return 0;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error fetching supplier debts: {ex.Message}");
                return 0;
            }
        }
        public async Task<System.Collections.Generic.List<StoreFlow.Desktop.Models.Profile>> GetDebtorsAsync(bool isCustomer)
        {
            try
            {
                var role = isCustomer ? "customer" : "supplier";
                var response = await _supabaseService.Client
                    .From<StoreFlow.Desktop.Models.Profile>()
                    .Select("*")
                    .Where(x => x.Role == role)
                    .Where(x => x.TotalDebt > 0)
                    .Order(x => x.Name, Postgrest.Constants.Ordering.Ascending)
                    .Get();
                
                return response.Models;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error fetching debtors: {ex.Message}");
                return new System.Collections.Generic.List<StoreFlow.Desktop.Models.Profile>();
            }
        }

        public async Task<(bool Success, string Message)> ProcessPaymentAllocationAsync(string partyId, string partyType, decimal amount, string paymentMethod, string notes, string driverId)
        {
            try
            {
                var parameters = new System.Collections.Generic.Dictionary<string, object>
                {
                    { "p_party_id", partyId },
                    { "p_party_type", partyType },
                    { "p_amount", amount },
                    { "p_payment_method", paymentMethod },
                    { "p_notes", notes ?? "" },
                    { "p_driver_id", driverId }
                };

                var response = await _supabaseService.Client.Rpc("process_payment_allocation", parameters);
                
                if (response != null && !string.IsNullOrEmpty(response.Content))
                {
                    var json = Newtonsoft.Json.Linq.JObject.Parse(response.Content);
                    if ((bool?)json["success"] == true)
                    {
                        return (true, "Paiement enregistré avec succès.");
                    }
                    else
                    {
                        return (false, (string?)json["message"] ?? "Erreur inconnue lors du paiement.");
                    }
                }
                
                return (false, "Pas de réponse du serveur.");
            }
            catch (Exception ex)
            {
                return (false, $"Erreur : {ex.Message}");
            }
        }
    }
}
