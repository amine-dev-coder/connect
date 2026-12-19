using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class PaymentService : IPaymentService
    {
        private readonly SupabaseService _supabaseService;

        public PaymentService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<List<CashTransaction>> GetPaymentsByTransactionIdAsync(string transactionId)
        {
            var response = await _supabaseService.Client.From<CashTransaction>()
                .Where(c => c.TransactionId == transactionId)
                .Get();
                
            return response.Models.OrderByDescending(c => c.Timestamp).ToList();
        }

        public async Task<(bool Success, string Message)> CancelPaymentAsync(string cashTransactionId, string userId, string reason)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_cash_transaction_id", cashTransactionId },
                    { "p_user_id", userId },
                    { "p_reason", reason }
                };

                var response = await _supabaseService.Client.Rpc("cancel_payment_atomic", parameters);
                if (!string.IsNullOrWhiteSpace(response?.Content))
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                    if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object &&
                        doc.RootElement.TryGetProperty("success", out var successProp) &&
                        successProp.ValueKind == System.Text.Json.JsonValueKind.False)
                    {
                        var msg = doc.RootElement.TryGetProperty("message", out var m) ? m.GetString() : "Annulation refusée par le serveur.";
                        return (false, msg ?? "Annulation refusée par le serveur.");
                    }
                }

                return (true, "Paiement annulé avec succès.");
            }
            catch (Exception ex)
            {
                return (false, $"Erreur lors de l'annulation: {ex.Message}");
            }
        }
    }
}
