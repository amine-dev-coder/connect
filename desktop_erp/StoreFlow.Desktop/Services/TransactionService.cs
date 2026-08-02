using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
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
                    return (System.Text.Json.JsonSerializer.Deserialize<SalesTotalDTO>(response.Content), response.Content);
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
                    System.Console.WriteLine($"RPC Response Content Purchases: {response.Content}");
                    System.IO.File.WriteAllText("D:\\dev1\\my app TEST\\desktop_erp\\StoreFlow.Desktop\\purchases_response.txt", response.Content);
                    return (System.Text.Json.JsonSerializer.Deserialize<PurchasesTotalDTO>(response.Content), response.Content);
                }
                System.IO.File.WriteAllText("D:\\dev1\\my app TEST\\desktop_erp\\StoreFlow.Desktop\\purchases_response.txt", "Response or Content is null");
                return (null, "Response or Content is null");
            }
            catch (Exception ex)
            {
                System.Console.WriteLine($"Error getting total purchases: {ex.Message}");
                System.IO.File.WriteAllText("D:\\dev1\\my app TEST\\desktop_erp\\StoreFlow.Desktop\\purchases_error.txt", ex.ToString());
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

                // 2. Fetch Items if needed (though the view provides gross_line_total)
                // Assuming we still want items to be populated:
                var transactionIds = transactions.Select(t => (object)t.Id.ToString()).ToList();
                var itemsTask = _supabase.From<TransactionItem>().Filter("transaction_id", Operator.In, transactionIds).Get();
                
                await Task.WhenAll(itemsTask);
                
                var items = itemsTask.Result.Models;

                // 3. Link items in memory and map SalespersonName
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

                return transactions;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching transactions: {ex.Message}");
                throw;
            }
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
            try
            {
                var response = await _supabase.From<TransactionWithParty>().Filter("id", Operator.Equals, id).Single();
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
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_pre_order_id", preOrderId },
                    { "p_user_id", userId },
                    { "p_reason", reason }
                };

                var response = await _supabase.Rpc("execute_retour_en_brouillon", parameters);
                
                return (true, "Retour en brouillon exécuté avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error executing retour en brouillon: {ex.Message}");
                return (false, $"Erreur d'exécution: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> ExecuteExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_transaction_id", transactionId },
                    { "p_amount", amount },
                    { "p_payment_method", paymentMethod },
                    { "p_reason", reason },
                    { "p_user_id", userId }
                };

                var response = await _supabase.Rpc("execute_exclusive_payment", parameters);
                return (true, "Paiement exclusif appliqué avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error executing exclusive payment: {ex.Message}");
                return (false, $"Erreur lors du paiement: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> ExecuteSupplierExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_transaction_id", transactionId },
                    { "p_amount", amount },
                    { "p_payment_method", paymentMethod },
                    { "p_reason", reason },
                    { "p_user_id", userId }
                };

                var response = await _supabase.Rpc("execute_supplier_exclusive_payment", parameters);
                return (true, "Paiement exclusif fournisseur appliqué avec succès.");
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error executing supplier exclusive payment: {ex.Message}");
                return (false, $"Erreur lors du paiement: {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> RegisterSupplierPaymentAsync(string supplierId, decimal amount, string paymentMethod, string notes, string userId)
        {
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

        public async Task<(bool Success, string Message)> CancelTransactionUnifiedAsync(string transactionId, string userId, string reason, string category)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_transaction_id", transactionId },
                    { "p_user_id", userId },
                    { "p_reason", reason }
                };

                string rpcName = category.ToLower() == "sale" ? "cancel_sale_transaction" : "cancel_purchase_transaction";

                var response = await _supabase.Rpc(rpcName, parameters);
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
                        Metadata = log.Metadata,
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

        public async Task<List<TransactionLogWithDetails>> GetExclusivePaymentLogsAsync()
        {
            try
            {
                var response = await _supabase.From<TransactionLog>()
                    .Where(x => x.ActionType == "EXCLUSIVE_PAYMENT")
                    .Get();

                var logs = response.Models.OrderByDescending(l => l.CreatedAt).ToList();
                var result = new List<TransactionLogWithDetails>();

                // Fetch Users
                var profilesResponse = await _supabase.From<Profile>().Select("id, name").Get();
                var usersDict = profilesResponse.Models.Where(p => p.Id != null).ToDictionary(p => p.Id!, p => p.Name ?? "Inconnu");

                // Fetch Transactions to get Client Name
                var txIds = logs.Select(l => l.TransactionId).Where(t => !string.IsNullOrEmpty(t)).Distinct().ToList();
                var txDict = new Dictionary<string, TransactionWithParty>();
                
                if (txIds.Any())
                {
                    // We batch the IN clause to avoid URL length limits and use Operator.In because LINQ Contains is not supported
                    int batchSize = 100;
                    for (int i = 0; i < txIds.Count; i += batchSize)
                    {
                        var batchIds = txIds.Skip(i).Take(batchSize).ToList();
                        var txResponse = await _supabase.From<TransactionWithParty>()
                            .Filter("id", Postgrest.Constants.Operator.In, batchIds)
                            .Get();
                            
                        if (txResponse.Models != null)
                        {
                            foreach (var tx in txResponse.Models)
                            {
                                if (tx.Id != Guid.Empty)
                                {
                                    txDict[tx.Id.ToString()] = tx;
                                }
                            }
                        }
                    }
                }

                foreach (var log in logs)
                {
                    var detail = new TransactionLogWithDetails
                    {
                        Id = log.Id ?? "",
                        TransactionId = log.TransactionId,
                        UserId = log.UserId,
                        ActionType = log.ActionType,
                        ActionTranslated = TranslateActionType(log.ActionType),
                        Reason = log.Reason,
                        CreatedAt = log.CreatedAt,
                        LocalCreatedAt = log.LocalCreatedAt
                    };

                    if (!string.IsNullOrEmpty(log.UserId) && usersDict.TryGetValue(log.UserId, out string userName))
                        detail.UserName = userName;
                    else
                        detail.UserName = log.UserId;

                    if (!string.IsNullOrEmpty(log.TransactionId) && txDict.TryGetValue(log.TransactionId, out var tx))
                    {
                        detail.InvoiceNumber = tx.Id.ToString().Substring(0, 8); // Shortened for display
                        detail.ClientName = tx.PartyName ?? "Inconnu";
                    }

                    // Parse Metadata
                    if (!string.IsNullOrEmpty(log.Metadata))
                    {
                        try
                        {
                            var jObj = Newtonsoft.Json.Linq.JObject.Parse(log.Metadata);
                            if (jObj["amount_paid"] != null)
                            {
                                detail.Amount = (decimal?)jObj["amount_paid"];
                            }
                            if (jObj["payment_method"] != null)
                            {
                                detail.PaymentMethod = (string?)jObj["payment_method"];
                            }
                        }
                        catch { /* Ignore parse errors */ }
                    }

                    result.Add(detail);
                }

                return result;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching PE logs: {ex.Message}");
                return new List<TransactionLogWithDetails>();
            }
        }

        public async Task<List<(Transaction Transaction, TransactionItem Item)>> GetHistoriqueProduitParTiersAsync(string partyId, string category, string searchQuery)
        {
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
