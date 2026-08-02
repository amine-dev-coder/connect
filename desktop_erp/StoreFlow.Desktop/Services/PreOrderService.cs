using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class PreOrderService : IPreOrderService
    {
        private readonly SupabaseService _supabaseService;

        public PreOrderService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<List<PreOrder>> GetPreOrdersAsync(string type, string? partyId = null)
        {
            var query = _supabaseService.Client.From<PreOrder>()
                .Where(p => p.Type == type);
                
            if (!string.IsNullOrEmpty(partyId))
            {
                query = query.Where(p => p.PartyId == partyId);
            }

            var response = await query.Get();
            var preOrders = response.Models.OrderByDescending(p => p.CreatedAt).ToList();

            // Fetch party info manually if view is not used
            foreach (var preOrder in preOrders)
            {
                var partyResponse = await _supabaseService.Client.From<Profile>()
                    .Where(p => p.Id == preOrder.PartyId)
                    .Get();
                var party = partyResponse.Models.FirstOrDefault();
                if (party != null)
                {
                    preOrder.PartyName = party.Name;
                }
            }

            return preOrders;
        }

        public async Task<List<PreOrderItem>> GetPreOrderItemsAsync(string preOrderId)
        {
            var response = await _supabaseService.Client.From<PreOrderItem>()
                .Where(i => i.PreOrderId == preOrderId)
                .Get();
            return response.Models.ToList();
        }

        public async Task<PreOrder> CreatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> items)
        {
            // 1. Insert PreOrder
            var preOrderResponse = await _supabaseService.Client.From<PreOrder>().Insert(preOrder);
            var insertedPreOrder = preOrderResponse.Models.FirstOrDefault();
            
            if (insertedPreOrder == null)
                throw new Exception("Erreur lors de la création du devis/bon de commande.");

            // 2. Insert Items
            foreach (var item in items)
            {
                item.PreOrderId = insertedPreOrder.Id;
            }
            await _supabaseService.Client.From<PreOrderItem>().Insert(items);

            return insertedPreOrder;
        }

        public async Task UpdatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> newItems)
        {
            // 1. Update PreOrder
            await _supabaseService.Client.From<PreOrder>().Update(preOrder);

            // 2. Delete existing items
            await _supabaseService.Client.From<PreOrderItem>()
                .Where(i => i.PreOrderId == preOrder.Id)
                .Delete();

            // 3. Insert new items
            foreach (var item in newItems)
            {
                item.Id = null; // Ensure new ID is generated
                item.PreOrderId = preOrder.Id;
            }
            if (newItems.Any())
            {
                await _supabaseService.Client.From<PreOrderItem>().Insert(newItems);
            }
        }

        public async Task UpdatePreOrderStatusAsync(string preOrderId, string newStatus)
        {
            var response = await _supabaseService.Client.From<PreOrder>()
                .Where(p => p.Id == preOrderId)
                .Get();
            
            var preOrder = response.Models.FirstOrDefault();
            if (preOrder != null)
            {
                preOrder.Status = newStatus;
                await _supabaseService.Client.From<PreOrder>().Update(preOrder);
            }
        }

        public async Task DeletePreOrderAsync(string preOrderId)
        {
            await _supabaseService.Client.From<PreOrder>()
                .Where(p => p.Id == preOrderId)
                .Delete();
        }

        public async Task<(bool Success, string Message, string? TransactionId)> ConvertToTransactionAsync(string preOrderId, string currentUserId)
        {
            // 1. Fetch pre-order and items
            var preOrderResponse = await _supabaseService.Client.From<PreOrder>()
                .Where(p => p.Id == preOrderId)
                .Get();
            var preOrder = preOrderResponse.Models.FirstOrDefault();

            if (preOrder == null)
                return (false, "Document introuvable.", null);
                
            if (preOrder.Status == "Converti")
                return (false, "Ce document a déjà été converti.", null);

            var itemsResponse = await _supabaseService.Client.From<PreOrderItem>()
                .Where(i => i.PreOrderId == preOrderId)
                .Get();
            var items = itemsResponse.Models;

            // 2. Create Transaction
            string category = preOrder.Type == "devis" ? "sale" : "purchase";
            
            // Get current debt
            var profileResponse = await _supabaseService.Client.From<Profile>()
                .Where(p => p.Id == preOrder.PartyId)
                .Get();
            var profile = profileResponse.Models.FirstOrDefault();
            decimal currentDebt = profile?.TotalDebt ?? 0;
            
            // Note: The backend trigger trg_transactions_debt_update will handle actual debt increase
            var transaction = new Transaction
            {
                Id = Guid.NewGuid().ToString(),
                Category = category,
                PartyId = preOrder.PartyId,
                PartyType = preOrder.PartyType,
                TotalAmount = preOrder.TotalAmount,
                AmountPaid = 0, // Converted orders usually start unpaid
                DebtBefore = currentDebt,
                DebtAfter = currentDebt + preOrder.TotalAmount,
                CreatedBy = currentUserId,
                CreatedAt = DateTime.UtcNow,
                Notes = $"Converti depuis {preOrder.Type?.ToUpper() ?? "PRE-ORDER"} (ID: {preOrder.Id})\n" + preOrder.Notes,
                PaymentMethod = "Non spécifié"
            };

            var txResponse = await _supabaseService.Client.From<Transaction>().Insert(transaction);
            var insertedTx = txResponse.Models.FirstOrDefault();

            if (insertedTx == null)
                return (false, "Erreur lors de la création de la transaction.", null);

            // 3. Create Transaction Items
            var txItems = items.Select(i => new TransactionItem
            {
                TransactionId = insertedTx.Id,
                ProductId = i.ProductId,
                ProductName = i.ProductName,
                ProductBrand = i.ProductBrand,
                ProductReference = i.ProductReference,
                Quantity = (int)i.Quantity,
                UnitPrice = i.UnitPrice,
                DiscountPercent = i.DiscountPercent,
                TotalPrice = i.TotalPrice
            }).ToList();

            await _supabaseService.Client.From<TransactionItem>().Insert(txItems);

            // 4. Update PreOrder status and link
            preOrder.Status = "Converti";
            preOrder.ConvertedTransactionId = insertedTx.Id;
            await _supabaseService.Client.From<PreOrder>().Update(preOrder);

            return (true, "Conversion réussie.", insertedTx.Id);
        }

        public async Task<(bool Success, string Message, string? TransactionId)> ConvertAvoirToTransactionAsync(string preOrderId, string currentUserId, string? activeRegisterId, bool applyToDebt)
        {
            try
            {
                var preOrder = await _supabaseService.Client.From<PreOrder>().Where(p => p.Id == preOrderId).Single();
                if (preOrder == null) return (false, "Avoir introuvable.", null);

                var items = await GetPreOrderItemsAsync(preOrderId);
                if (items == null || items.Count == 0) return (false, "Aucun article dans l'avoir.", null);

                // For consolidated returns, ConvertedTransactionId can be null, but items must have OriginalTransactionId.
                if (string.IsNullOrEmpty(preOrder.ConvertedTransactionId) && items.All(i => string.IsNullOrEmpty(i.OriginalTransactionId))) 
                    return (false, "La facture d'origine n'est pas spécifiée et les articles n'ont pas d'origine.", null);

                var category = preOrder.Type == "avoir_client" ? "sale_return" : "purchase_return";

                var rpcItems = new System.Collections.Generic.List<object>();

                foreach (var item in items)
                {
                    string? targetTxId = !string.IsNullOrEmpty(item.OriginalTransactionId) 
                                         ? item.OriginalTransactionId 
                                         : preOrder.ConvertedTransactionId;

                    if (string.IsNullOrEmpty(targetTxId)) continue;

                    var parentItemResponse = await _supabaseService.Client.From<TransactionItem>()
                        .Where(ti => ti.TransactionId == targetTxId && ti.ProductId == item.ProductId)
                        .Get();
                        
                    var parentItem = parentItemResponse.Models.FirstOrDefault();
                    if (parentItem == null) continue;

                    rpcItems.Add(new
                    {
                        id = parentItem.Id,
                        return_qty = item.Quantity,
                        unit_price = item.UnitPrice,
                        product_name = item.ProductName,
                        product_brand = item.ProductBrand,
                        product_reference = item.ProductReference,
                        original_tx_id = targetTxId
                    });
                }

                var rpcParams = new Dictionary<string, object>
                {
                    { "p_parent_transaction_id", preOrder.ConvertedTransactionId },
                    { "p_category", category },
                    { "p_party_id", preOrder.PartyId ?? "" },
                    { "p_party_type", preOrder.PartyType ?? "" },
                    { "p_driver_id", currentUserId },
                    { "p_register_id", activeRegisterId ?? (object)null },
                    { "p_items", rpcItems },
                    { "p_apply_to_debt", applyToDebt }
                };

                var response = await _supabaseService.Client.Rpc("process_return_transaction", rpcParams);
                var newTransactionIdStr = response?.Content?.Trim('"');

                if (string.IsNullOrEmpty(newTransactionIdStr))
                {
                    return (false, "Erreur lors du traitement de l'avoir par la base de données.", null);
                }

                // Update status
                preOrder.Status = "Validé";
                preOrder.ConvertedTransactionId = newTransactionIdStr;
                await _supabaseService.Client.From<PreOrder>().Update(preOrder);

                return (true, "Avoir validé avec succès.", newTransactionIdStr);
            }
            catch (Exception ex)
            {
                return (false, $"Erreur lors de la validation: {ex.Message}", null);
            }
        }

        public async Task<(bool Success, string Message)> CancelValidatedAvoirAsync(string preOrderId, string currentUserId)
        {
            try
            {
                var preOrder = await _supabaseService.Client.From<PreOrder>().Where(p => p.Id == preOrderId).Single();
                if (preOrder == null) return (false, "Avoir introuvable.");

                if (preOrder.Status != "Validé") return (false, "L'avoir n'est pas dans un état valide pour l'annulation.");
                if (string.IsNullOrEmpty(preOrder.ConvertedTransactionId)) return (false, "ID de transaction introuvable.");

                var rpcParams = new Dictionary<string, object>
                {
                    { "p_return_transaction_id", preOrder.ConvertedTransactionId },
                    { "p_user_id", currentUserId }
                };

                await _supabaseService.Client.Rpc("cancel_return_transaction", rpcParams);

                preOrder.Status = "Annulé";
                await _supabaseService.Client.From<PreOrder>().Update(preOrder);

                return (true, "Avoir annulé avec succès.");
            }
            catch (Exception ex)
            {
                return (false, $"Erreur lors de l'annulation: {ex.Message}");
            }
        }
    }
}
