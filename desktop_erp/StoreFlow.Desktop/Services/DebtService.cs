using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using Postgrest;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class DebtService : IDebtService
    {
        private readonly SupabaseService _supabaseService;

        public DebtService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<DebtWorkspaceResult> GetDebtsWorkspaceAsync(
            string partyType,
            string filterMode = "debtors",
            string? search = null,
            string sortBy = "debt_desc",
            int minAgeDays = 0,
            int page = 1,
            int pageSize = 50,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_party_type", string.Equals(partyType, "supplier", StringComparison.OrdinalIgnoreCase) ? "supplier" : "customer" },
                { "p_filter_mode", string.IsNullOrWhiteSpace(filterMode) ? "debtors" : filterMode },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_sort_by", string.IsNullOrWhiteSpace(sortBy) ? "debt_desc" : sortBy },
                { "p_min_age_days", Math.Max(minAgeDays, 0) },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 5000) }
            };

            var response = await _supabaseService.Client.Rpc("get_debts_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new DebtWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["summary"] is JObject sumObj)
            {
                result.Summary = new DebtWorkspaceSummaryDto
                {
                    TotalReceivable = sumObj.Value<decimal?>("total_debt")
                        ?? sumObj.Value<decimal?>("total_receivable")
                        ?? 0m,
                    DebtorCount = sumObj.Value<int?>("debtor_count") ?? 0,
                    OpenInvoicesCount = sumObj.Value<int?>("open_invoices_count") ?? 0,
                    OpenInvoicesTotal = sumObj.Value<decimal?>("reconciled_open_invoices_total")
                        ?? sumObj.Value<decimal?>("open_invoices_total")
                        ?? 0m,
                    Overdue30Amount = sumObj.Value<decimal?>("overdue_30_total")
                        ?? sumObj.Value<decimal?>("overdue_30_amount")
                        ?? 0m,
                    Overdue30Count = sumObj.Value<int?>("overdue_30_count") ?? 0,
                    Overdue60Amount = sumObj.Value<decimal?>("overdue_60_total")
                        ?? sumObj.Value<decimal?>("overdue_60_amount")
                        ?? 0m,
                    AdvanceCreditTotal = sumObj.Value<decimal?>("advance_credit_total") ?? 0m,
                    AdvanceCreditCount = sumObj.Value<int?>("advance_credit_count") ?? 0
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.FilteredDebtSum = root.Value<decimal?>("filtered_debt_sum") ?? 0m;

            if (root["items"] is JArray itemsArr)
            {
                foreach (var obj in itemsArr.OfType<JObject>())
                {
                    var item = new DebtorWorkspaceItemDto
                    {
                        Id = obj.Value<string?>("id") ?? string.Empty,
                        Name = obj.Value<string?>("name") ?? "Tiers",
                        Phone = obj.Value<string?>("phone"),
                        Email = obj.Value<string?>("email"),
                        Address = obj.Value<string?>("address"),
                        WilayaId = obj.Value<int?>("wilaya_id"),
                        WilayaName = obj.Value<string?>("wilaya_name") ?? string.Empty,
                        TotalDebt = obj.Value<decimal?>("total_debt") ?? 0m,
                        RC = obj.Value<string?>("rc"),
                        NIF = obj.Value<string?>("nif"),
                        ContactName = obj.Value<string?>("contact_name"),
                        OpenInvoicesCount = obj.Value<int?>("open_invoices_count") ?? 0,
                        ReconciledOpenInvoicesTotal = obj.Value<decimal?>("reconciled_open_invoices_total") ?? 0m,
                        OldestUnpaidDate = obj.Value<DateTime?>("oldest_unpaid_date"),
                        MaxAgeDays = obj.Value<int?>("max_age_days") ?? 0,
                        LastPaymentDate = obj.Value<DateTime?>("last_payment_date"),
                        LastPaymentAmount = obj.Value<decimal?>("last_payment_amount") ?? 0m,
                        OpenInvoices = new List<OpenInvoiceItemDto>()
                    };

                    if (obj["open_invoices"] is JArray invArr)
                    {
                        foreach (var invObj in invArr.OfType<JObject>())
                        {
                            if (!Guid.TryParse(invObj.Value<string?>("id"), out var invId))
                                continue;

                            item.OpenInvoices.Add(new OpenInvoiceItemDto
                            {
                                Id = invId,
                                DocRef = invObj.Value<string?>("doc_ref") ?? string.Empty,
                                CreatedAt = invObj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                                TotalAmount = invObj.Value<decimal?>("total_amount") ?? 0m,
                                AmountPaid = invObj.Value<decimal?>("amount_paid") ?? 0m,
                                RemainingAmount = invObj.Value<decimal?>("remaining_amount") ?? 0m,
                                AgeDays = invObj.Value<int?>("age_days") ?? 0,
                                DriverName = invObj.Value<string?>("driver_name") ?? "Bureau"
                            });
                        }
                    }

                    result.Items.Add(item);
                }
            }

            if (root["open_registers"] is JArray regArr)
            {
                foreach (var r in regArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(r.Value<string?>("id"), out var rid))
                        continue;

                    result.OpenRegisters.Add(new ExpenseRegisterOptionDto
                    {
                        Id = rid,
                        Type = r.Value<string?>("type") ?? "driver",
                        DriverId = Guid.TryParse(r.Value<string?>("driver_id"), out var did) ? did : null,
                        DriverName = r.Value<string?>("driver_name") ?? string.Empty,
                        ShortLabel = r.Value<string?>("short_label") ?? "Caisse",
                        CurrentBalance = r.Value<decimal?>("current_balance") ?? 0m,
                        IsClosed = false,
                        Date = r.Value<DateTime?>("date")
                    });
                }
            }

            return result;
        }

        public async Task<decimal> GetTotalCustomerDebtsAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_total_customer_debts", new Dictionary<string, object>());
            if (response != null && decimal.TryParse(response.Content, System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var debt))
            {
                return debt;
            }
            throw new InvalidOperationException("Réponse invalide lors du chargement du total des créances clients.");
        }

        public async Task<decimal> GetTotalSupplierDebtsAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_total_supplier_debts", new Dictionary<string, object>());
            if (response != null && decimal.TryParse(response.Content, System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var debt))
            {
                return debt;
            }
            throw new InvalidOperationException("Réponse invalide lors du chargement du total des dettes fournisseurs.");
        }

        public async Task<(bool Success, string Message)> ProcessPaymentAllocationAsync(
            string partyId,
            string partyType,
            decimal amount,
            string paymentMethod,
            string notes,
            string driverId,
            Guid? registerId = null,
            string? clientRequestId = null,
            decimal discount = 0m)
        {
            var res = await ProcessPaymentAllocationDetailedAsync(partyId, partyType, amount, paymentMethod, notes, driverId, registerId, clientRequestId, discount);
            return (res.Success, res.Message);
        }

        public async Task<DebtPaymentAllocationResult> ProcessPaymentAllocationDetailedAsync(
            string partyId,
            string partyType,
            decimal amount,
            string paymentMethod,
            string notes,
            string driverId,
            Guid? registerId = null,
            string? clientRequestId = null,
            decimal discount = 0m)
        {
            try
            {
                var reqId = string.IsNullOrWhiteSpace(clientRequestId) ? Guid.NewGuid().ToString("N") : clientRequestId.Trim();
                var parameters = new Dictionary<string, object?>
                {
                    { "p_party_id", partyId },
                    { "p_party_type", partyType },
                    { "p_amount", Math.Round(amount, 2) },
                    { "p_payment_method", paymentMethod },
                    { "p_notes", notes ?? string.Empty },
                    { "p_driver_id", driverId },
                    { "p_register_id", registerId?.ToString() },
                    { "p_client_request_id", reqId },
                    { "p_discount", Math.Round(discount, 2) }
                };

                var response = await RpcRetryHelper.ExecuteIdempotentRpcAsync(
                    _supabaseService.Client,
                    "process_payment_allocation",
                    parameters!);

                if (response != null && !string.IsNullOrEmpty(response.Content))
                {
                    var json = JObject.Parse(response.Content);
                    if (json.Value<bool?>("success") == true)
                    {
                        (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.InvalidateParties(partyType);
                        return new DebtPaymentAllocationResult
                        {
                            Success = true,
                            Message = "Paiement enregistré avec succès.",
                            TransactionId = json.Value<string?>("transaction_id"),
                            OldDebt = json.Value<decimal?>("old_debt") ?? 0m,
                            NewDebt = json.Value<decimal?>("new_debt") ?? 0m,
                            AmountAllocated = json.Value<decimal?>("amount_allocated") ?? 0m,
                            UnallocatedCredit = json.Value<decimal?>("unallocated_credit") ?? 0m,
                            RegisterId = json.Value<string?>("register_id")
                        };
                    }

                    return new DebtPaymentAllocationResult
                    {
                        Success = false,
                        Message = json.Value<string?>("message") ?? "Erreur inconnue lors du paiement."
                    };
                }

                return new DebtPaymentAllocationResult
                {
                    Success = false,
                    Message = "Pas de réponse du serveur."
                };
            }
            catch (Exception ex)
            {
                return new DebtPaymentAllocationResult
                {
                    Success = false,
                    Message = $"Erreur : {ex.Message}"
                };
            }
        }
    }
}
