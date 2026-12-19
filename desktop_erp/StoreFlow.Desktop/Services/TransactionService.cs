using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using Supabase;
using static Postgrest.Constants;

namespace StoreFlow.Desktop.Services
{
    public class TransactionService : ITransactionService
    {
        private readonly Client _supabase;

        public TransactionService(SupabaseService supabaseService)
        {
            _supabase = supabaseService.Client;
        }

        public async Task<(SalesTotalDTO? Data, string DebugRaw)> GetTotalSalesAsync(string? startDate = null, string? endDate = null)
        {
            try
            {
                var parameters = new Dictionary<string, object>();
                if (!string.IsNullOrEmpty(startDate)) parameters["p_start_date"] = startDate;
                if (!string.IsNullOrEmpty(endDate)) parameters["p_end_date"] = endDate;

                var response = await _supabase.Rpc("get_sales_analytics", parameters);
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    System.Console.WriteLine($"RPC Response Content: {response.Content}");
                    var obj = System.Text.Json.JsonSerializer.Deserialize<SalesTotalDTO>(response.Content);
                    return (obj, response.Content);
                }
                return (null, "Response or Content is null");
            }
            catch (Exception ex)
            {
                System.Console.WriteLine($"Error getting total sales: {ex.Message}");
                return (null, ex.Message);
            }
        }

        public async Task<(PurchasesTotalDTO? Data, string DebugRaw)> GetTotalPurchasesAsync(string? startDate = null, string? endDate = null)
        {
            try
            {
                var parameters = new Dictionary<string, object>();
                if (!string.IsNullOrEmpty(startDate)) parameters["p_start_date"] = startDate;
                if (!string.IsNullOrEmpty(endDate)) parameters["p_end_date"] = endDate;

                var response = await _supabase.Rpc("get_purchases_analytics", parameters);
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    var obj = System.Text.Json.JsonSerializer.Deserialize<PurchasesTotalDTO>(response.Content);
                    return (obj, response.Content);
                }
                return (null, "Response or Content is null");
            }
            catch (Exception ex)
            {
                System.Console.WriteLine($"Error getting total purchases: {ex.Message}");
                return (null, ex.Message);
            }
        }

        public async Task<List<TransactionWithParty>> GetTransactionsAsync()
        {
            try
            {
                // 1. Fetch from the view directly with pagination
                var response = await _supabase.From<TransactionWithParty>()
                    .Order(t => t.CreatedAt, Ordering.Descending)
                    .Range(0, 99)
                    .Get();
                var transactions = response.Models;

                if (transactions.Count == 0) return transactions;

                var txIds = transactions.Select(t => (object)t.Id.ToString()).ToList();
                var itemsTask = _supabase.From<TransactionItem>().Filter("transaction_id", Operator.In, transactionIdsForFilter(txIds)).Get();

                var creatorIds = transactions
                    .Where(t => t.CreatedBy.HasValue && t.CreatedBy.Value != Guid.Empty)
                    .Select(t => (object)t.CreatedBy!.Value.ToString())
                    .Distinct()
                    .ToList();

                Task<Postgrest.Responses.ModeledResponse<Profile>>? profilesTask = creatorIds.Count > 0
                    ? _supabase.From<Profile>().Select("id, name").Filter("id", Operator.In, creatorIds).Get()
                    : null;

                if (profilesTask != null)
                    await Task.WhenAll(itemsTask, profilesTask);
                else
                    await itemsTask;

                var items = (await itemsTask).Models;
                var profileNames = profilesTask != null
                    ? (await profilesTask).Models
                        .Where(p => !string.IsNullOrEmpty(p.Id))
                        .ToDictionary(p => p.Id!, p => p.Name)
                    : new Dictionary<string, string?>();

                foreach (var tx in transactions)
                {
                    var txIdStr = tx.Id.ToString();
                    tx.Items = items.Where(i => i.TransactionId == txIdStr).ToList();

                    if (tx.CreatedBy.HasValue &&
                        profileNames.TryGetValue(tx.CreatedBy.Value.ToString(), out var creatorName) &&
                        !string.IsNullOrWhiteSpace(creatorName))
                    {
                        tx.SalespersonName = creatorName;
                    }
                    else if (!string.IsNullOrWhiteSpace(tx.CreatedByName))
                    {
                        tx.SalespersonName = tx.CreatedByName;
                    }
                }

                return transactions;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching transactions: {ex.Message}");
                throw;
            }
        }

        private static List<object> transactionIdsForFilter(List<object> ids) => ids;

        public async Task<SalesHistoryWorkspaceResult> GetSalesHistoryWorkspaceAsync(
            string category = "sale",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            string status = "Tous",
            string paymentMethod = "Tous",
            string source = "Tous",
            Guid? driverId = null,
            int page = 1,
            int pageSize = 25,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_category", string.IsNullOrWhiteSpace(category) ? "sale" : category },
                { "p_start_date", startDate?.ToString("yyyy-MM-dd") },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd") },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_status", string.IsNullOrWhiteSpace(status) ? "Tous" : status },
                { "p_payment_method", string.IsNullOrWhiteSpace(paymentMethod) ? "Tous" : paymentMethod },
                { "p_source", string.IsNullOrWhiteSpace(source) ? "Tous" : source },
                { "p_driver_id", driverId?.ToString() },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 10000) }
            };

            var response = await _supabase.Rpc("get_sales_history_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new SalesHistoryWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            var summaryToken = root["summary"] as JObject;
            if (summaryToken != null)
            {
                result.Summary = new SalesHistorySummaryDto
                {
                    ActiveSalesTotal = summaryToken.Value<decimal?>("active_sales_total") ?? 0m,
                    ActiveReturnsTotal = summaryToken.Value<decimal?>("active_returns_total") ?? 0m,
                    NetCa = summaryToken.Value<decimal?>("net_ca") ?? 0m,
                    SalesCollectedTotal = summaryToken.Value<decimal?>("sales_collected_total") ?? 0m,
                    SalesRemainingTotal = summaryToken.Value<decimal?>("sales_remaining_total") ?? 0m,
                    ActiveSalesCount = summaryToken.Value<int?>("active_sales_count") ?? 0,
                    CancelledSalesCount = summaryToken.Value<int?>("cancelled_sales_count") ?? 0,
                    CancelledSalesTotal = summaryToken.Value<decimal?>("cancelled_sales_total") ?? 0m,
                    ReturnsCount = summaryToken.Value<int?>("returns_count") ?? 0,
                    PaymentsCount = summaryToken.Value<int?>("payments_count") ?? 0,
                    PaymentsTotal = summaryToken.Value<decimal?>("payments_total") ?? 0m
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.TabTotalAmount = root.Value<decimal?>("tab_total_amount") ?? 0m;

            if (root["drivers"] is JArray driversArr)
            {
                foreach (var dTok in driversArr.OfType<JObject>())
                {
                    var dIdStr = dTok.Value<string?>("id");
                    if (Guid.TryParse(dIdStr, out var dId))
                    {
                        result.Drivers.Add(new SalesHistoryDriverOption
                        {
                            Id = dId,
                            Name = dTok.Value<string?>("name") ?? "Livreur"
                        });
                    }
                }
            }

            if (root["items"] is JArray itemsArr)
            {
                foreach (var row in itemsArr.OfType<JObject>())
                {
                    var tx = ParseTransactionWithPartyRow(row);
                    if (tx != null) result.Items.Add(tx);
                }
            }

            return result;
        }

        public async Task<PurchaseHistoryWorkspaceResult> GetPurchaseHistoryWorkspaceAsync(
            string category = "purchase",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            string status = "Tous",
            string paymentMethod = "Tous",
            string source = "Tous",
            Guid? supplierId = null,
            int page = 1,
            int pageSize = 25,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_category", string.IsNullOrWhiteSpace(category) ? "purchase" : category },
                { "p_start_date", startDate?.ToString("yyyy-MM-dd") },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd") },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_status", string.IsNullOrWhiteSpace(status) ? "Tous" : status },
                { "p_payment_method", string.IsNullOrWhiteSpace(paymentMethod) ? "Tous" : paymentMethod },
                { "p_source", string.IsNullOrWhiteSpace(source) ? "Tous" : source },
                { "p_supplier_id", supplierId?.ToString() },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 10000) }
            };

            var response = await _supabase.Rpc("get_purchase_history_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new PurchaseHistoryWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            var summaryToken = root["summary"] as JObject;
            if (summaryToken != null)
            {
                result.Summary = new PurchaseHistorySummaryDto
                {
                    ActivePurchasesTotal = summaryToken.Value<decimal?>("active_purchases_total") ?? 0m,
                    ActiveReturnsTotal = summaryToken.Value<decimal?>("active_returns_total") ?? 0m,
                    NetPurchases = summaryToken.Value<decimal?>("net_purchases") ?? 0m,
                    PurchasesPaidTotal = summaryToken.Value<decimal?>("purchases_paid_total") ?? 0m,
                    PurchasesRemainingTotal = summaryToken.Value<decimal?>("purchases_remaining_total") ?? 0m,
                    ActivePurchasesCount = summaryToken.Value<int?>("active_purchases_count") ?? 0,
                    CancelledPurchasesCount = summaryToken.Value<int?>("cancelled_purchases_count") ?? 0,
                    CancelledPurchasesTotal = summaryToken.Value<decimal?>("cancelled_purchases_total") ?? 0m,
                    ReturnsCount = summaryToken.Value<int?>("returns_count") ?? 0,
                    PaymentsCount = summaryToken.Value<int?>("payments_count") ?? 0,
                    PaymentsTotal = summaryToken.Value<decimal?>("payments_total") ?? 0m
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.TabTotalAmount = root.Value<decimal?>("tab_total_amount") ?? 0m;

            if (root["suppliers"] is JArray suppliersArr)
            {
                foreach (var sTok in suppliersArr.OfType<JObject>())
                {
                    var sIdStr = sTok.Value<string?>("id");
                    if (Guid.TryParse(sIdStr, out var sId))
                    {
                        var cleanName = (sTok.Value<string?>("name") ?? "Fournisseur")
                            .Replace("\r", " ")
                            .Replace("\n", " ")
                            .Trim();

                        result.Suppliers.Add(new PurchaseHistorySupplierOption
                        {
                            Id = sId,
                            Name = string.IsNullOrWhiteSpace(cleanName) ? "Fournisseur" : cleanName
                        });
                    }
                }
            }

            if (root["items"] is JArray itemsArr)
            {
                foreach (var row in itemsArr.OfType<JObject>())
                {
                    var tx = ParseTransactionWithPartyRow(row);
                    if (tx != null) result.Items.Add(tx);
                }
            }

            return result;
        }

        private static TransactionWithParty? ParseTransactionWithPartyRow(JObject row)
        {
            if (!Guid.TryParse(row.Value<string?>("id"), out var txId))
                return null;

            var rawPartyName = (row.Value<string?>("party_name") ?? string.Empty)
                .Replace("\r", " ")
                .Replace("\n", " ")
                .Trim();

            var tx = new TransactionWithParty
            {
                Id = txId,
                Category = row.Value<string?>("category"),
                PartyId = Guid.TryParse(row.Value<string?>("party_id"), out var pid) ? pid : null,
                PartyType = row.Value<string?>("party_type"),
                TotalAmount = row.Value<decimal?>("total_amount") ?? 0m,
                AmountPaid = row.Value<decimal?>("amount_paid") ?? 0m,
                DebtBefore = row.Value<decimal?>("debt_before") ?? 0m,
                DebtAfter = row.Value<decimal?>("debt_after") ?? 0m,
                CreatedBy = Guid.TryParse(row.Value<string?>("created_by"), out var cbId) ? cbId : null,
                DriverId = Guid.TryParse(row.Value<string?>("driver_id"), out var drId) ? drId : null,
                Source = row.Value<string?>("source"),
                Notes = row.Value<string?>("notes"),
                Discount = row.Value<decimal?>("discount") ?? 0m,
                OrderId = Guid.TryParse(row.Value<string?>("order_id"), out var ordId) ? ordId : null,
                PaymentMethod = row.Value<string?>("payment_method"),
                CreatedAt = row.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                ParentTransactionId = Guid.TryParse(row.Value<string?>("parent_transaction_id"), out var pTxId) ? pTxId : null,
                IsCancelled = row.Value<bool?>("is_cancelled") ?? false,
                CancelledAt = row.Value<DateTime?>("cancelled_at"),
                CancellationReason = row.Value<string?>("cancellation_reason"),
                PartyName = string.IsNullOrWhiteSpace(rawPartyName) ? null : rawPartyName,
                PartyPhone = row.Value<string?>("party_phone"),
                DriverName = row.Value<string?>("driver_name"),
                CreatedByName = row.Value<string?>("created_by_name"),
                PreOrderId = row.Value<string?>("pre_order_id"),
                SalespersonName = row.Value<string?>("created_by_name")
            };

            tx.CalculatedPaidAmount = tx.AmountPaid;
            tx.CalculatedStatus = tx.DisplayStatus;

            if (row["items"] is JArray lineArr)
            {
                foreach (var lTok in lineArr.OfType<JObject>())
                {
                    tx.Items.Add(new TransactionItem
                    {
                        Id = lTok.Value<string?>("id"),
                        TransactionId = lTok.Value<string?>("transaction_id"),
                        ProductId = lTok.Value<string?>("product_id"),
                        ProductName = lTok.Value<string?>("product_name"),
                        Quantity = lTok.Value<int?>("quantity") ?? 0,
                        ReturnedQuantity = lTok.Value<decimal?>("returned_quantity") ?? 0m,
                        UnitPrice = lTok.Value<decimal?>("unit_price") ?? 0m,
                        DiscountPercent = lTok.Value<decimal?>("discount_percent") ?? 0m,
                        TotalPrice = lTok.Value<decimal?>("total_price") ?? 0m,
                        FifoActualCogs = lTok.Value<decimal?>("fifo_actual_cogs") ?? 0m,
                        OriginalTransactionId = lTok.Value<string?>("original_transaction_id"),
                        ProductBrand = lTok.Value<string?>("product_brand"),
                        ProductReference = lTok.Value<string?>("product_reference")
                    });
                }
            }

            return tx;
        }

        public async Task<(List<TransactionWithParty> Items, int TotalCount)> GetTransactionsPaginatedAsync(int page, int pageSize, string category = null, string searchQuery = null, DateTime? startDate = null, DateTime? endDate = null, string paymentMethod = null, string source = null)
        {
            try
            {
                var queryCount = _supabase.From<TransactionWithParty>().Select("*");
                var queryData = _supabase.From<TransactionWithParty>().Select("*");
                
                if (!string.IsNullOrWhiteSpace(category))
                {
                    queryCount = queryCount.Filter("category", Operator.Equals, category);
                    queryData = queryData.Filter("category", Operator.Equals, category);
                }

                if (!string.IsNullOrWhiteSpace(searchQuery))
                {
                    queryCount = queryCount.Filter("party_name", Operator.ILike, $"%{searchQuery}%");
                    queryData = queryData.Filter("party_name", Operator.ILike, $"%{searchQuery}%");
                }

                if (startDate.HasValue)
                {
                    queryCount = queryCount.Filter("created_at", Operator.GreaterThanOrEqual, startDate.Value.ToString("o"));
                    queryData = queryData.Filter("created_at", Operator.GreaterThanOrEqual, startDate.Value.ToString("o"));
                }

                if (endDate.HasValue)
                {
                    queryCount = queryCount.Filter("created_at", Operator.LessThanOrEqual, endDate.Value.ToString("o"));
                    queryData = queryData.Filter("created_at", Operator.LessThanOrEqual, endDate.Value.ToString("o"));
                }

                if (!string.IsNullOrWhiteSpace(paymentMethod) && paymentMethod != "Tous")
                {
                    queryCount = queryCount.Filter("payment_method", Operator.Equals, paymentMethod);
                    queryData = queryData.Filter("payment_method", Operator.Equals, paymentMethod);
                }

                if (!string.IsNullOrWhiteSpace(source) && source != "Tous")
                {
                    queryCount = queryCount.Filter("source", Operator.Equals, source);
                    queryData = queryData.Filter("source", Operator.Equals, source);
                }

                int totalCount = await queryCount.Count(CountType.Exact);

                int from = (page - 1) * pageSize;
                int to = from + pageSize - 1;

                var response = await queryData
                    .Order(t => t.CreatedAt, Ordering.Descending)
                    .Range(from, to)
                    .Get();

                var transactions = response.Models;

                if (transactions.Count > 0)
                {
                    var transactionIds = transactions.Select(t => (object)t.Id.ToString()).ToList();
                    var itemsResponse = await _supabase.From<TransactionItem>().Filter("transaction_id", Operator.In, transactionIds).Get();
                    var items = itemsResponse.Models;

                    var profilesResponse = await _supabase.From<Profile>().Get();
                    var profiles = profilesResponse.Models;

                    foreach (var tx in transactions)
                    {
                        var txIdStr = tx.Id.ToString();
                        tx.Items = items.Where(i => i.TransactionId == txIdStr).ToList();
                        
                        if (tx.CreatedBy != null)
                        {
                            var profile = profiles.FirstOrDefault(p => p.Id == tx.CreatedBy.ToString());
                            if (profile != null)
                            {
                                tx.SalespersonName = profile.Name;
                            }
                        }
                    }
                }

                return (transactions, totalCount);
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching paginated transactions: {ex.Message}");
                throw;
            }
        }

        public async Task<TransactionWithParty?> GetTransactionByIdAsync(string id)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(id);
            try
            {
                var response = await _supabase.From<TransactionWithParty>().Filter("id", Operator.Equals, id).Single();
                if (response != null)
                {
                    var cat = response.Category?.Trim().ToLowerInvariant();
                    if (cat != TransactionCategory.CustomerPayment && cat != TransactionCategory.SupplierPayment)
                    {
                        var itemsResp = await _supabase.From<TransactionItem>()
                            .Filter("transaction_id", Operator.Equals, id)
                            .Get();
                        response.Items = itemsResp?.Models ?? new List<TransactionItem>();
                    }
                }
                return response;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching transaction by ID: {ex.Message}");
                return null;
            }
        }

        public async Task<(bool Success, string Message)> ExecuteRetourEnBrouillonAsync(string preOrderId, string userId, string reason)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(preOrderId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(userId);
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_pre_order_id", preOrderId },
                    { "p_user_id", userId },
                    { "p_reason", reason }
                };

                var response = await _supabase.Rpc("execute_retour_en_brouillon", parameters);
                if (!TryParseRpcSuccess(response?.Content, out var rpcErr))
                {
                    return (false, rpcErr ?? "Le serveur a refusé l'exécution du retour en brouillon.");
                }

                return (true, "Retour en brouillon exécuté avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error executing retour en brouillon: {ex.Message}");
                return (false, $"Erreur d'exécution: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> ExecuteExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null)
        {
            var res = await ExecuteExclusivePaymentDetailedAsync(transactionId, amount, paymentMethod, reason, userId, registerId);
            return (res.Success, res.Message);
        }

        public async Task<(bool Success, string Message, string? PaymentTransactionId)> ExecuteExclusivePaymentDetailedAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null)
        {
            return await ExecuteExclusivePaymentCoreAsync("execute_exclusive_payment", transactionId, amount, paymentMethod, reason, userId, registerId, "Paiement exclusif appliqué avec succès.");
        }

        public async Task<(bool Success, string Message)> ExecuteSupplierExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null)
        {
            var res = await ExecuteSupplierExclusivePaymentDetailedAsync(transactionId, amount, paymentMethod, reason, userId, registerId);
            return (res.Success, res.Message);
        }

        public async Task<(bool Success, string Message, string? PaymentTransactionId)> ExecuteSupplierExclusivePaymentDetailedAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null)
        {
            return await ExecuteExclusivePaymentCoreAsync("execute_supplier_exclusive_payment", transactionId, amount, paymentMethod, reason, userId, registerId, "Paiement exclusif fournisseur appliqué avec succès.");
        }

        private async Task<(bool Success, string Message, string? PaymentTransactionId)> ExecuteExclusivePaymentCoreAsync(
            string rpcName,
            string transactionId,
            decimal amount,
            string paymentMethod,
            string reason,
            string userId,
            Guid? registerId,
            string defaultSuccessMsg)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(transactionId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(paymentMethod);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(userId);
            try
            {
                var parameters = new Dictionary<string, object?>
                {
                    { "p_transaction_id", transactionId },
                    { "p_amount", amount },
                    { "p_payment_method", paymentMethod },
                    { "p_reason", reason },
                    { "p_user_id", userId },
                    { "p_register_id", registerId?.ToString() }
                };

                var response = await _supabase.Rpc(rpcName, parameters!);
                if (!TryParseRpcSuccess(response?.Content, out var rpcErr))
                {
                    return (false, rpcErr ?? "Le serveur a refusé le paiement exclusif.", null);
                }

                string? paymentTxId = null;
                if (!string.IsNullOrWhiteSpace(response?.Content))
                {
                    try
                    {
                        using var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                        if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object &&
                            doc.RootElement.TryGetProperty("transaction_id", out var txIdProp))
                        {
                            paymentTxId = txIdProp.GetString();
                        }
                    }
                    catch { }
                }

                return (true, defaultSuccessMsg, paymentTxId);
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error executing {rpcName}: {ex.Message}");
                return (false, $"Erreur lors du paiement: {ex.Message}", null);
            }
        }

        private static bool TryParseRpcSuccess(string? content, out string? errorMessage)
        {
            errorMessage = null;
            if (string.IsNullOrWhiteSpace(content)) return true;
            try
            {
                using var doc = System.Text.Json.JsonDocument.Parse(content);
                if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object &&
                    doc.RootElement.TryGetProperty("success", out var successProp) &&
                    successProp.ValueKind == System.Text.Json.JsonValueKind.False)
                {
                    if (doc.RootElement.TryGetProperty("message", out var msgProp))
                        errorMessage = msgProp.GetString();
                    return false;
                }
            }
            catch { }
            return true;
        }

        public async Task<(bool Success, string Message)> RegisterSupplierPaymentAsync(string supplierId, decimal amount, string paymentMethod, string notes, string userId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(supplierId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(paymentMethod);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(userId);
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_supplier_id", supplierId },
                    { "p_amount", amount },
                    { "p_method", paymentMethod },
                    { "p_notes", notes },
                    { "p_user_id", userId }
                };

                await _supabase.Rpc("register_supplier_payment", parameters);
                return (true, "Paiement enregistré avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error registering supplier payment: {ex.Message}");
                return (false, $"Erreur lors du paiement: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> RegisterCustomerPaymentAsync(string customerId, decimal amount, string paymentMethod, string notes, string userId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(customerId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(paymentMethod);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(userId);
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_customer_id", customerId },
                    { "p_amount", amount },
                    { "p_method", paymentMethod },
                    { "p_notes", notes },
                    { "p_user_id", userId }
                };

                await _supabase.Rpc("register_customer_payment", parameters);
                return (true, "Paiement enregistré avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error registering customer payment: {ex.Message}");
                return (false, $"Erreur lors du paiement: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> CancelTransactionUnifiedAsync(string transactionId, string userId, string reason, string category, string? source = null)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(transactionId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(userId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(category);
            try
            {
                var catLower = category.ToLowerInvariant();
                if (string.Equals(source, "inventory", StringComparison.OrdinalIgnoreCase) &&
                    (catLower == "income" || catLower == "expense"))
                {
                    var invParams = new Dictionary<string, object>
                    {
                        { "p_transaction_id", transactionId },
                        { "p_user_id", userId },
                        { "p_reason", reason }
                    };
                    var invResp = await _supabase.Rpc("cancel_stock_adjustment_atomic", invParams);
                    if (!TryParseRpcSuccess(invResp?.Content, out var invErr))
                    {
                        return (false, invErr ?? "Le serveur a refusé l'annulation de l'ajustement.");
                    }
                    return (true, "Ajustement de stock annulé et lots FIFO restaurés avec succès.");
                }
                if (catLower == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn ||
                    catLower == StoreFlow.Desktop.Models.TransactionCategory.PurchaseReturn)
                {
                    var returnParams = new Dictionary<string, object>
                    {
                        { "p_return_transaction_id", transactionId },
                        { "p_user_id", userId }
                    };
                    await _supabase.Rpc("cancel_return_transaction", returnParams);
                    return (true, "Avoir annulé avec succès.");
                }

                if (catLower == StoreFlow.Desktop.Models.TransactionCategory.CustomerPayment ||
                    catLower == StoreFlow.Desktop.Models.TransactionCategory.SupplierPayment)
                {
                    var paymentParams = new Dictionary<string, object>
                    {
                        { "p_transaction_id", transactionId },
                        { "p_user_id", userId },
                        { "p_reason", reason }
                    };
                    var payResp = await _supabase.Rpc("cancel_payment_by_transaction_atomic", paymentParams);
                    if (!TryParseRpcSuccess(payResp?.Content, out var payErr))
                    {
                        return (false, payErr ?? "Le serveur a refusé l'annulation du paiement.");
                    }
                    return (true, "Paiement annulé avec succès.");
                }

                var parameters = new Dictionary<string, object>
                {
                    { "p_transaction_id", transactionId },
                    { "p_user_id", userId },
                    { "p_reason", reason }
                };

                string rpcName = catLower == StoreFlow.Desktop.Models.TransactionCategory.Sale ? "cancel_sale_transaction" : "cancel_purchase_transaction";

                var response = await _supabase.Rpc(rpcName, parameters);
                if (!TryParseRpcSuccess(response?.Content, out var rpcErr))
                {
                    return (false, rpcErr ?? "Le serveur a refusé l'annulation de la facture.");
                }
                return (true, "Facture annulée avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error cancelling transaction: {ex.Message}");
                
                // Extraire le message d'erreur de Supabase si possible (RAISE EXCEPTION retourne souvent le message dans l'exception)
                string errorMsg = ex.Message;
                if (errorMsg.Contains("Impossible d'annuler"))
                {
                    // Clean up the error message from Postgrest format if needed
                    int startIndex = errorMsg.IndexOf("Impossible d'annuler");
                    if (startIndex >= 0)
                    {
                        int endIndex = errorMsg.IndexOf("\"", startIndex);
                        if (endIndex > startIndex)
                            errorMsg = errorMsg.Substring(startIndex, endIndex - startIndex);
                        else
                            errorMsg = errorMsg.Substring(startIndex);
                    }
                }
                
                return (false, $"{errorMsg}");
            }
        }

        public async Task<string?> GetPreOrderIdFromTransactionAsync(string transactionId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(transactionId);
            try
            {
                // Query the pre_orders table where converted_transaction_id equals our transactionId
                var response = await _supabase.From<PreOrder>()
                    .Select("id")
                    .Filter("converted_transaction_id", Operator.Equals, transactionId)
                    .Single();

                return response?.Id.ToString();
            }
            catch
            {
                // If Single() fails because 0 results, it will throw an exception
                return null;
            }
        }

        private string TranslateActionType(string? actionType)
        {
            if (string.IsNullOrEmpty(actionType)) return "Inconnu";
            var lower = actionType.ToLower();
            if (lower == "created") return "Création";
            if (lower == "modified") return "Modification";
            if (lower == "converted") return "Conversion en Facture";
            if (lower == "returned_to_brouillon") return "Retour en Brouillon";
            if (lower == "payment_deleted") return "Suppression de Paiement";
            if (lower == "exclusive_payment") return "Paiement Exclusif";
            return actionType;
        }

        public async Task<List<TransactionLogWithDetails>> GetTransactionLogsAsync(string preOrderId, string? transactionId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(preOrderId);
            try
            {
                var logs = new List<TransactionLog>();

                // Query by PreOrderId
                var preOrderLogsResponse = await _supabase.From<TransactionLog>()
                    .Where(x => x.PreOrderId == preOrderId)
                    .Get();
                logs.AddRange(preOrderLogsResponse.Models);

                // Query by TransactionId if provided
                if (!string.IsNullOrEmpty(transactionId))
                {
                    var txLogsResponse = await _supabase.From<TransactionLog>()
                        .Where(x => x.TransactionId == transactionId)
                        .Get();
                    
                    foreach (var txLog in txLogsResponse.Models)
                    {
                        if (!logs.Any(l => l.Id == txLog.Id))
                        {
                            logs.Add(txLog);
                        }
                    }
                }

                logs = logs.OrderByDescending(l => l.CreatedAt).ToList();
                var result = new List<TransactionLogWithDetails>();

                // Fetch User Names
                var userIds = logs.Select(l => l.UserId).Where(u => !string.IsNullOrEmpty(u)).Distinct().ToList();
                var usersDict = new Dictionary<string, string>();
                if (userIds.Any())
                {
                    // Fetch profiles
                    var profilesResponse = await _supabase.From<Profile>().Select("id, name").Get();
                    foreach (var p in profilesResponse.Models)
                    {
                        if (p.Id != null && p.Name != null)
                            usersDict[p.Id] = p.Name;
                    }
                }

                foreach (var log in logs)
                {
                    var detail = new TransactionLogWithDetails
                    {
                        Id = log.Id ?? "",
                        TransactionId = log.TransactionId,
                        PreOrderId = log.PreOrderId,
                        UserId = log.UserId,
                        ActionType = log.ActionType,
                        ActionTranslated = TranslateActionType(log.ActionType),
                        OldStatus = log.OldStatus,
                        NewStatus = log.NewStatus,
                        Reason = log.Reason,
                        Metadata = log.Metadata != null ? Newtonsoft.Json.JsonConvert.SerializeObject(log.Metadata) : null,
                        CreatedAt = log.CreatedAt,
                        LocalCreatedAt = log.LocalCreatedAt
                    };

                    if (!string.IsNullOrEmpty(log.UserId) && usersDict.TryGetValue(log.UserId, out string userName))
                    {
                        detail.UserName = userName;
                    }
                    else
                    {
                        detail.UserName = log.UserId;
                    }

                    result.Add(detail);
                }

                return result;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching transaction logs: {ex.Message}");
                return new List<TransactionLogWithDetails>();
            }
        }

        public async Task<List<(Transaction Transaction, TransactionItem Item)>> GetHistoriqueProduitParTiersAsync(string partyId, string category, string searchQuery)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(partyId);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(category);
            var result = new List<(Transaction Transaction, TransactionItem Item)>();
            try
            {
                if (string.IsNullOrWhiteSpace(partyId) || string.IsNullOrWhiteSpace(category) || string.IsNullOrWhiteSpace(searchQuery))
                    return result;

                // 1. Fetch transactions for the party
                var txResponse = await _supabase.From<Transaction>()
                    .Where(t => t.PartyId == partyId && t.Category == category)
                    .Get();

                var transactions = txResponse.Models;
                if (!transactions.Any()) return result;

                var txIds = transactions.Select(t => t.Id).ToList();
                var txDict = transactions.ToDictionary(t => t.Id!);

                // 2. Fetch transaction items that belong to these transactions
                // We batch the IN clause to avoid URL length limits and use Operator.In because LINQ Contains is not supported
                var allItems = new List<TransactionItem>();
                int batchSize = 100;
                
                for (int i = 0; i < txIds.Count; i += batchSize)
                {
                    var batchIds = txIds.Skip(i).Take(batchSize).ToList();
                    var itemsResponse = await _supabase.From<TransactionItem>()
                        .Filter("transaction_id", Postgrest.Constants.Operator.In, batchIds)
                        .Get();
                        
                    if (itemsResponse.Models != null)
                    {
                        allItems.AddRange(itemsResponse.Models);
                    }
                }

                // Filter locally by search query (handles OR logic across multiple columns easily)
                var items = allItems.Where(ti => 
                    (ti.ProductName != null && ti.ProductName.Contains(searchQuery, StringComparison.OrdinalIgnoreCase)) ||
                    (ti.ProductReference != null && ti.ProductReference.Contains(searchQuery, StringComparison.OrdinalIgnoreCase)) ||
                    (ti.ProductId != null && ti.ProductId == searchQuery)
                ).ToList();

                foreach (var item in items)
                {
                    if (txDict.TryGetValue(item.TransactionId!, out var tx))
                    {
                        result.Add((Transaction: tx, Item: item));
                    }
                }

                // 3. Sort by Date Descending (LIFO)
                return result.OrderByDescending(x => x.Transaction.CreatedAt).ToList();
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error in GetHistoriqueProduitParTiersAsync: {ex.Message}");
                return result;
            }
        }
    }
}
