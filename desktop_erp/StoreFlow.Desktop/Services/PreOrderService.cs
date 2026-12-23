using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class PreOrderService : IPreOrderService
    {
        private readonly SupabaseService _supabaseService;

        public PreOrderService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<PreOrderWorkspaceResult> GetPreOrdersWorkspaceAsync(
            string type,
            string status = "Tous",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            Guid? partyId = null,
            int page = 1,
            int pageSize = 50,
            bool includeLookups = true,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_type", string.IsNullOrWhiteSpace(type) ? "devis" : type },
                { "p_status", string.IsNullOrWhiteSpace(status) ? "Tous" : status },
                { "p_start_date", startDate?.ToString("yyyy-MM-dd") },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd") },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_party_id", partyId?.ToString() },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 5000) },
                { "p_include_lookups", includeLookups }
            };

            var response = await _supabaseService.Client.Rpc("get_pre_orders_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new PreOrderWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["summary"] is JObject sumObj)
            {
                result.Summary = new PreOrderWorkspaceSummaryDto
                {
                    TotalCount = sumObj.Value<int?>("total_count") ?? 0,
                    OpenCount = sumObj.Value<int?>("open_count") ?? 0,
                    OpenAmount = sumObj.Value<decimal?>("open_amount") ?? 0m,
                    ConfirmedCount = sumObj.Value<int?>("confirmed_count") ?? 0,
                    ConfirmedAmount = sumObj.Value<decimal?>("confirmed_amount") ?? 0m,
                    ConvertedCount = sumObj.Value<int?>("converted_count") ?? 0,
                    ConvertedAmount = sumObj.Value<decimal?>("converted_amount") ?? 0m,
                    ExpiredCount = sumObj.Value<int?>("expired_count") ?? 0,
                    CancelledRefusedCount = sumObj.Value<int?>("cancelled_refused_count") ?? 0,
                    ConversionRate = sumObj.Value<decimal?>("conversion_rate") ?? 0m
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.TabTotalAmount = root.Value<decimal?>("tab_total_amount") ?? 0m;
            result.DriversCanViewAdminProformas = root.Value<bool?>("drivers_can_view_admin_proformas") ?? false;

            if (root["items"] is JArray itemsArr)
            {
                foreach (var obj in itemsArr.OfType<JObject>())
                {
                    var po = new PreOrder
                    {
                        Id = obj.Value<string?>("id"),
                        Type = obj.Value<string?>("type"),
                        PartyId = obj.Value<string?>("party_id"),
                        PartyType = obj.Value<string?>("party_type"),
                        Status = obj.Value<string?>("status"),
                        TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m,
                        Discount = obj.Value<decimal?>("discount") ?? 0m,
                        Notes = obj.Value<string?>("notes"),
                        ValidUntil = obj.Value<DateTime?>("valid_until"),
                        ConvertedTransactionId = obj.Value<string?>("converted_transaction_id"),
                        CreatedAt = obj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                        CreatedBy = obj.Value<string?>("created_by"),
                        VisibleToDrivers = obj.Value<bool?>("visible_to_drivers") ?? false,
                        PartyName = obj.Value<string?>("party_name") ?? "Inconnu",
                        PartyPhone = obj.Value<string?>("party_phone"),
                        PartyWilaya = obj.Value<string?>("party_wilaya"),
                        PartyDebt = obj.Value<decimal?>("party_debt") ?? 0m,
                        CreatedByName = obj.Value<string?>("created_by_name"),
                        CreatedByRole = obj.Value<string?>("created_by_role"),
                        CanEditPermission = obj.Value<bool?>("can_edit"),
                        CanDeletePermission = obj.Value<bool?>("can_delete"),
                        ConvertedDocRef = obj.Value<string?>("converted_doc_ref"),
                        ConvertedAmountPaid = obj.Value<decimal?>("converted_amount_paid") ?? 0m,
                        ConvertedIsCancelled = obj.Value<bool?>("converted_is_cancelled") ?? false,
                        IsExpired = obj.Value<bool?>("is_expired") ?? false,
                        ItemsCount = obj.Value<int?>("items_count") ?? 0,
                        Items = new List<PreOrderItem>()
                    };

                    if (obj["items"] is JArray lineArr)
                    {
                        foreach (var l in lineArr.OfType<JObject>())
                        {
                            po.Items.Add(new PreOrderItem
                            {
                                Id = l.Value<string?>("id"),
                                PreOrderId = l.Value<string?>("pre_order_id"),
                                ProductId = l.Value<string?>("product_id"),
                                ProductName = l.Value<string?>("product_name"),
                                ProductBrand = l.Value<string?>("product_brand"),
                                ProductReference = l.Value<string?>("product_reference"),
                                Quantity = l.Value<decimal?>("quantity") ?? 0m,
                                UnitPrice = l.Value<decimal?>("unit_price") ?? 0m,
                                DiscountPercent = l.Value<decimal?>("discount_percent") ?? 0m,
                                TotalPrice = l.Value<decimal?>("total_price") ?? 0m
                            });
                        }
                    }

                    result.Items.Add(po);
                }
            }

            if (root["parties"] is JArray partiesArr)
            {
                foreach (var c in partiesArr.OfType<JObject>())
                {
                    result.Parties.Add(new Profile
                    {
                        Id = c.Value<string?>("id") ?? string.Empty,
                        Name = c.Value<string?>("name"),
                        Phone = c.Value<string?>("phone"),
                        Email = c.Value<string?>("email"),
                        Address = c.Value<string?>("address"),
                        WilayaId = c.Value<int?>("wilaya_id"),
                        CommuneId = c.Value<int?>("commune_id"),
                        WilayaName = c.Value<string?>("wilaya_name") ?? string.Empty,
                        TotalDebt = c.Value<decimal?>("total_debt") ?? 0m,
                        ContactName = c.Value<string?>("contact_name"),
                        RC = c.Value<string?>("rc"),
                        NIF = c.Value<string?>("nif"),
                        Role = c.Value<string?>("role")
                    });
                }
            }

            if (root["products"] is JArray prodArr)
            {
                foreach (var row in prodArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var pid))
                        continue;

                    var p = new Product
                    {
                        Id = pid,
                        Name = row.Value<string?>("name") ?? string.Empty,
                        Reference = row.Value<string?>("reference"),
                        Barcode = row.Value<string?>("barcode"),
                        Brand = row.Value<string?>("brand"),
                        CategoryId = row.Value<int?>("category_id"),
                        CategoryName = row.Value<string?>("category_name") ?? "-",
                        PiecesPerCarton = row.Value<int?>("pieces_per_carton") ?? 1,
                        BuyingPrice = row.Value<decimal?>("buying_price") ?? 0m,
                        PricePerUnit = row.Value<decimal?>("price_per_unit") ?? 0m,
                        PricePerCarton = row.Value<decimal?>("price_per_carton") ?? 0m,
                        StockActuel = row.Value<int?>("stock_actuel") ?? 0,
                        StockMinimum = row.Value<int?>("stock_minimum") ?? 10,
                        IsActive = row.Value<bool?>("is_active") ?? true
                    };
                    ProductService.ApplyComputedUiFields(p);
                    result.Products.Add(p);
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

        public async Task<PreOrderSaveResult> SavePreOrderAtomicAsync(
            Guid? preOrderId,
            string type,
            Guid partyId,
            decimal discount,
            DateTime? validUntil,
            string? notes,
            List<PreOrderLineRequest> items,
            string? status = null,
            bool? visibleToDrivers = null,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var payloadItems = items.Select(i => new Dictionary<string, object>
            {
                { "product_id", i.ProductId },
                { "quantity", i.Quantity },
                { "unit_price", Math.Round(i.UnitPrice, 2) },
                { "discount_percent", Math.Round(Math.Clamp(i.DiscountPercent, 0m, 100m), 2) }
            }).ToList();

            var parameters = new Dictionary<string, object?>
            {
                { "p_pre_order_id", preOrderId },
                { "p_type", string.IsNullOrWhiteSpace(type) ? "devis" : type },
                { "p_party_id", partyId },
                { "p_discount", Math.Round(Math.Max(0m, discount), 2) },
                { "p_valid_until", validUntil?.ToString("yyyy-MM-dd") },
                { "p_notes", string.IsNullOrWhiteSpace(notes) ? null : notes.Trim() },
                { "p_items", payloadItems },
                { "p_status", string.IsNullOrWhiteSpace(status) ? null : status.Trim() },
                { "p_visible_to_drivers", visibleToDrivers }
            };

            var response = await _supabaseService.Client.Rpc("save_pre_order_atomic", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide du serveur lors de la sauvegarde du document.");

            var obj = JObject.Parse(response.Content);
            return new PreOrderSaveResult
            {
                Success = obj.Value<bool?>("success") ?? false,
                Id = Guid.TryParse(obj.Value<string?>("id"), out var docId) ? docId : Guid.Empty,
                DocRef = obj.Value<string?>("doc_ref") ?? string.Empty,
                Type = obj.Value<string?>("type") ?? type,
                Status = obj.Value<string?>("status") ?? "Brouillon",
                TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m,
                Discount = obj.Value<decimal?>("discount") ?? 0m,
                VisibleToDrivers = obj.Value<bool?>("visible_to_drivers") ?? false
            };
        }

        public async Task<bool> SetGlobalProformaDriverVisibilityAsync(bool enabled, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var parameters = new Dictionary<string, object?> { { "p_enabled", enabled } };
            var response = await _supabaseService.Client.Rpc("set_global_proforma_driver_visibility", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return enabled;

            var obj = JObject.Parse(response.Content);
            return obj.Value<bool?>("drivers_can_view_admin_proformas") ?? enabled;
        }

        public async Task<bool> SetPreOrderDriverVisibilityAsync(Guid preOrderId, bool visible, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var parameters = new Dictionary<string, object?>
            {
                { "p_pre_order_id", preOrderId },
                { "p_visible", visible }
            };
            var response = await _supabaseService.Client.Rpc("set_pre_order_driver_visibility", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return visible;

            var obj = JObject.Parse(response.Content);
            return obj.Value<bool?>("visible_to_drivers") ?? visible;
        }

        public async Task<PreOrderConvertResult> ConvertPreOrderAtomicAsync(
            Guid preOrderId,
            decimal amountPaid = 0m,
            string paymentMethod = "Espèces",
            Guid? registerId = null,
            string? notes = null,
            bool allowRefusedOrCancelled = false,
            CancellationToken cancellationToken = default,
            string? clientRequestId = null)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var reqId = string.IsNullOrWhiteSpace(clientRequestId) ? Guid.NewGuid().ToString("N") : clientRequestId.Trim();

            var parameters = new Dictionary<string, object?>
            {
                { "p_pre_order_id", preOrderId },
                { "p_amount_paid", Math.Round(Math.Max(0m, amountPaid), 2) },
                { "p_payment_method", string.IsNullOrWhiteSpace(paymentMethod) ? "Espèces" : paymentMethod },
                { "p_register_id", registerId },
                { "p_notes", string.IsNullOrWhiteSpace(notes) ? null : notes.Trim() },
                { "p_allow_refused_or_cancelled", allowRefusedOrCancelled },
                { "p_client_request_id", reqId }
            };

            var response = await RpcRetryHelper.ExecuteIdempotentRpcAsync(
                _supabaseService.Client,
                "convert_pre_order_atomic",
                parameters,
                cancellationToken);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide du serveur lors de la conversion.");

            var obj = JObject.Parse(response.Content);
            var cache = App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache;
            cache?.InvalidateParties();
            cache?.InvalidateProducts();
            var paidTotal = obj.Value<decimal?>("amount_paid") ?? 0m;
            return new PreOrderConvertResult
            {
                Success = obj.Value<bool?>("success") ?? false,
                IdempotentReplay = obj.Value<bool?>("idempotent_replay") ?? false,
                TransactionId = Guid.TryParse(obj.Value<string?>("transaction_id"), out var tid) ? tid : Guid.Empty,
                DocRef = obj.Value<string?>("doc_ref") ?? string.Empty,
                TxDocRef = obj.Value<string?>("tx_doc_ref") ?? string.Empty,
                Category = obj.Value<string?>("category") ?? string.Empty,
                TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m,
                Discount = obj.Value<decimal?>("discount") ?? 0m,
                AmountPaid = paidTotal,
                InvoiceAmountPaid = obj.Value<decimal?>("invoice_amount_paid") ?? paidTotal,
                ExcessFifoPaid = obj.Value<decimal?>("excess_fifo_paid") ?? 0m,
                ExcessPaymentId = Guid.TryParse(obj.Value<string?>("excess_payment_id"), out var exId) ? exId : null,
                DebtBefore = obj.Value<decimal?>("debt_before") ?? 0m,
                DebtAfter = obj.Value<decimal?>("debt_after") ?? 0m
            };
        }

        public async Task<List<PreOrder>> GetPreOrdersAsync(string type, string? partyId = null)
        {
            if (type is "devis" or "bon_commande")
            {
                Guid? pid = Guid.TryParse(partyId, out var parsed) ? parsed : null;
                var ws = await GetPreOrdersWorkspaceAsync(type, "Tous", null, null, null, pid, 1, 2000);
                return ws.Items;
            }

            // Avoirs / fallback batched fetch (zero N+1)
            var query = _supabaseService.Client.From<PreOrder>().Where(p => p.Type == type);
            if (!string.IsNullOrEmpty(partyId))
            {
                query = query.Where(p => p.PartyId == partyId);
            }

            var response = await query.Get();
            var preOrders = response.Models.OrderByDescending(p => p.CreatedAt).ToList();

            var partyIds = preOrders
                .Select(p => p.PartyId)
                .Where(id => !string.IsNullOrWhiteSpace(id))
                .Distinct()
                .Cast<object>()
                .ToList();

            if (partyIds.Count > 0)
            {
                var partiesResp = await _supabaseService.Client.From<Profile>()
                    .Filter("id", Postgrest.Constants.Operator.In, partyIds)
                    .Get();
                var nameMap = partiesResp.Models
                    .Where(p => !string.IsNullOrEmpty(p.Id))
                    .ToDictionary(p => p.Id!, p => p.Name ?? "Inconnu");

                foreach (var po in preOrders)
                {
                    if (!string.IsNullOrEmpty(po.PartyId) && nameMap.TryGetValue(po.PartyId, out var name))
                        po.PartyName = name;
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
            if (preOrder.Type is "devis" or "bon_commande" && Guid.TryParse(preOrder.PartyId, out var partyGuid))
            {
                var reqItems = items
                    .Where(i => Guid.TryParse(i.ProductId, out _))
                    .Select(i => new PreOrderLineRequest
                    {
                        ProductId = Guid.Parse(i.ProductId!),
                        Quantity = Math.Max(1, (int)Math.Round(i.Quantity)),
                        UnitPrice = i.UnitPrice,
                        DiscountPercent = i.DiscountPercent
                    }).ToList();

                var saved = await SavePreOrderAtomicAsync(
                    null,
                    preOrder.Type!,
                    partyGuid,
                    preOrder.Discount,
                    preOrder.ValidUntil,
                    preOrder.Notes,
                    reqItems,
                    preOrder.Status);

                preOrder.Id = saved.Id.ToString();
                preOrder.TotalAmount = saved.TotalAmount;
                preOrder.Discount = saved.Discount;
                preOrder.Status = saved.Status;
                return preOrder;
            }

            // Avoirs keep their existing path
            var preOrderResponse = await _supabaseService.Client.From<PreOrder>().Insert(preOrder);
            var insertedPreOrder = preOrderResponse.Models.FirstOrDefault()
                ?? throw new Exception("Erreur lors de la création du document.");

            foreach (var item in items)
                item.PreOrderId = insertedPreOrder.Id;

            if (items.Any())
                await _supabaseService.Client.From<PreOrderItem>().Insert(items);

            return insertedPreOrder;
        }

        public async Task UpdatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> newItems)
        {
            if (preOrder.Type is "devis" or "bon_commande"
                && Guid.TryParse(preOrder.Id, out var docGuid)
                && Guid.TryParse(preOrder.PartyId, out var partyGuid))
            {
                var reqItems = newItems
                    .Where(i => Guid.TryParse(i.ProductId, out _))
                    .Select(i => new PreOrderLineRequest
                    {
                        ProductId = Guid.Parse(i.ProductId!),
                        Quantity = Math.Max(1, (int)Math.Round(i.Quantity)),
                        UnitPrice = i.UnitPrice,
                        DiscountPercent = i.DiscountPercent
                    }).ToList();

                await SavePreOrderAtomicAsync(
                    docGuid,
                    preOrder.Type!,
                    partyGuid,
                    preOrder.Discount,
                    preOrder.ValidUntil,
                    preOrder.Notes,
                    reqItems,
                    preOrder.Status);
                return;
            }

            await _supabaseService.Client.From<PreOrder>().Update(preOrder);
            await _supabaseService.Client.From<PreOrderItem>().Where(i => i.PreOrderId == preOrder.Id).Delete();
            foreach (var item in newItems)
            {
                item.Id = null;
                item.PreOrderId = preOrder.Id;
            }
            if (newItems.Any())
                await _supabaseService.Client.From<PreOrderItem>().Insert(newItems);
        }

        public async Task UpdatePreOrderStatusAsync(string preOrderId, string newStatus)
        {
            if (Guid.TryParse(preOrderId, out var docGuid))
            {
                var preOrder = await GetPreOrderByIdAsync(preOrderId);
                if (preOrder != null && preOrder.Type is "devis" or "bon_commande")
                {
                    await _supabaseService.Client.Rpc("update_pre_order_status_atomic", new Dictionary<string, object?>
                    {
                        { "p_pre_order_id", docGuid },
                        { "p_new_status", newStatus }
                    });
                    return;
                }
            }

            var response = await _supabaseService.Client.From<PreOrder>()
                .Where(p => p.Id == preOrderId)
                .Get();

            var fallback = response.Models.FirstOrDefault();
            if (fallback != null)
            {
                if (string.Equals(fallback.Status, "Converti", StringComparison.OrdinalIgnoreCase))
                    throw new Exception("Un document déjà converti ne peut pas changer de statut directement.");

                fallback.Status = newStatus;
                await _supabaseService.Client.From<PreOrder>().Update(fallback);
            }
        }

        public async Task DeletePreOrderAsync(string preOrderId)
        {
            if (!Guid.TryParse(preOrderId, out var docGuid))
                throw new ArgumentException("Identifiant de document invalide.", nameof(preOrderId));

            await _supabaseService.Client.Rpc("delete_pre_order_atomic", new Dictionary<string, object>
            {
                { "p_pre_order_id", docGuid.ToString() }
            });
        }

        public async Task<(bool Success, string Message, string? TransactionId)> ConvertToTransactionAsync(string preOrderId, string currentUserId)
        {
            if (!Guid.TryParse(preOrderId, out var docGuid))
                return (false, "Identifiant de document invalide.", null);

            try
            {
                var res = await ConvertPreOrderAtomicAsync(docGuid, 0m, "Non spécifié", null, null, allowRefusedOrCancelled: false);
                return (true, $"Conversion réussie ({res.TxDocRef}).", res.TransactionId.ToString());
            }
            catch (Exception ex)
            {
                return (false, ex.Message, null);
            }
        }

        public async Task<AvoirWorkspaceResult> GetAvoirsWorkspaceAsync(
            string type,
            string status = "Tous",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            Guid? partyId = null,
            int page = 1,
            int pageSize = 50,
            bool includeLookups = true,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_type", string.Equals(type, "avoir_fournisseur", StringComparison.OrdinalIgnoreCase) ? "avoir_fournisseur" : "avoir_client" },
                { "p_status", string.IsNullOrWhiteSpace(status) ? "Tous" : status },
                { "p_start_date", startDate?.ToString("yyyy-MM-dd") },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd") },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_party_id", partyId?.ToString() },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 5000) },
                { "p_include_lookups", includeLookups }
            };

            var response = await _supabaseService.Client.Rpc("get_avoirs_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new AvoirWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["summary"] is JObject sumObj)
            {
                result.Summary = new AvoirWorkspaceSummaryDto
                {
                    TotalCount = sumObj.Value<int?>("total_count") ?? 0,
                    DraftCount = sumObj.Value<int?>("draft_count") ?? 0,
                    DraftAmount = sumObj.Value<decimal?>("draft_amount") ?? 0m,
                    ValidatedCount = sumObj.Value<int?>("validated_count") ?? 0,
                    ValidatedAmount = sumObj.Value<decimal?>("validated_amount") ?? 0m,
                    DebtSettledAmount = sumObj.Value<decimal?>("debt_settled_amount") ?? 0m,
                    CashSettledAmount = sumObj.Value<decimal?>("cash_settled_amount") ?? 0m,
                    CancelledCount = sumObj.Value<int?>("cancelled_count") ?? 0
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.TabTotalAmount = root.Value<decimal?>("tab_total_amount") ?? 0m;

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

            var registerLabelMap = result.OpenRegisters
                .Where(r => r.Id.HasValue)
                .ToDictionary(r => r.Id!.Value.ToString(), r => r.ShortLabel, StringComparer.OrdinalIgnoreCase);

            if (root["items"] is JArray itemsArr)
            {
                foreach (var obj in itemsArr.OfType<JObject>())
                {
                    var regId = obj.Value<string?>("cash_register_id");
                    var po = new PreOrder
                    {
                        Id = obj.Value<string?>("id"),
                        Type = obj.Value<string?>("type"),
                        PartyId = obj.Value<string?>("party_id"),
                        PartyType = obj.Value<string?>("party_type"),
                        Status = obj.Value<string?>("status"),
                        TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m,
                        Discount = obj.Value<decimal?>("discount") ?? 0m,
                        Notes = obj.Value<string?>("notes"),
                        ConvertedTransactionId = obj.Value<string?>("converted_transaction_id"),
                        CreatedAt = obj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                        CreatedBy = obj.Value<string?>("created_by"),
                        SettlementMode = obj.Value<string?>("settlement_mode") ?? "debt",
                        CashRegisterId = regId,
                        RegisterLabel = !string.IsNullOrWhiteSpace(regId) && registerLabelMap.TryGetValue(regId, out var lbl) ? lbl : null,
                        DocRef = obj.Value<string?>("doc_ref"),
                        PartyName = obj.Value<string?>("party_name") ?? "Inconnu",
                        PartyPhone = obj.Value<string?>("party_phone"),
                        PartyWilaya = obj.Value<string?>("party_wilaya"),
                        PartyDebt = obj.Value<decimal?>("party_debt") ?? 0m,
                        CreatedByName = obj.Value<string?>("created_by_name"),
                        CanEditPermission = obj.Value<bool?>("can_edit"),
                        CanDeletePermission = obj.Value<bool?>("can_delete"),
                        OriginDocRef = obj.Value<string?>("origin_doc_ref"),
                        ConvertedDocRef = obj.Value<string?>("converted_doc_ref"),
                        ItemsCount = obj.Value<int?>("items_count") ?? 0,
                        Items = new List<PreOrderItem>()
                    };

                    if (obj["items"] is JArray lineArr)
                    {
                        foreach (var l in lineArr.OfType<JObject>())
                        {
                            po.Items.Add(new PreOrderItem
                            {
                                Id = l.Value<string?>("id"),
                                PreOrderId = l.Value<string?>("pre_order_id"),
                                ProductId = l.Value<string?>("product_id"),
                                ProductName = l.Value<string?>("product_name"),
                                ProductBrand = l.Value<string?>("product_brand"),
                                ProductReference = l.Value<string?>("product_reference"),
                                Quantity = l.Value<decimal?>("quantity") ?? 0m,
                                UnitPrice = l.Value<decimal?>("unit_price") ?? 0m,
                                DiscountPercent = l.Value<decimal?>("discount_percent") ?? 0m,
                                TotalPrice = l.Value<decimal?>("total_price") ?? 0m,
                                OriginalTransactionId = l.Value<string?>("original_transaction_id"),
                                OriginalTransactionItemId = l.Value<string?>("original_transaction_item_id"),
                                OriginalTransactionNumber = l.Value<string?>("original_transaction_number"),
                                OriginalTransactionDate = l.Value<DateTime?>("original_transaction_date")
                            });
                        }
                    }

                    result.Items.Add(po);
                }
            }

            if (root["parties"] is JArray partiesArr)
            {
                foreach (var c in partiesArr.OfType<JObject>())
                {
                    result.Parties.Add(new Profile
                    {
                        Id = c.Value<string?>("id") ?? string.Empty,
                        Name = c.Value<string?>("name"),
                        Phone = c.Value<string?>("phone"),
                        Email = c.Value<string?>("email"),
                        Address = c.Value<string?>("address"),
                        WilayaId = c.Value<int?>("wilaya_id"),
                        WilayaName = c.Value<string?>("wilaya_name") ?? string.Empty,
                        TotalDebt = c.Value<decimal?>("total_debt") ?? 0m,
                        Role = c.Value<string?>("role")
                    });
                }
            }

            return result;
        }

        public async Task<PartyReturnableHistoryResult> GetPartyReturnableHistoryAsync(
            Guid partyId,
            string category,
            string? search = null,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_party_id", partyId.ToString() },
                { "p_category", string.Equals(category, "purchase", StringComparison.OrdinalIgnoreCase) ? "purchase" : "sale" },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() }
            };

            var response = await _supabaseService.Client.Rpc("get_party_returnable_history", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new PartyReturnableHistoryResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);
            if (root["invoices"] is JArray invArr)
            {
                foreach (var invObj in invArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(invObj.Value<string?>("id"), out var invId))
                        continue;

                    var inv = new ReturnableInvoiceDto
                    {
                        Id = invId,
                        DocRef = invObj.Value<string?>("doc_ref") ?? string.Empty,
                        CreatedAt = invObj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                        TotalAmount = invObj.Value<decimal?>("total_amount") ?? 0m,
                        Discount = invObj.Value<decimal?>("discount") ?? 0m,
                        AmountPaid = invObj.Value<decimal?>("amount_paid") ?? 0m,
                        RemainingBalance = invObj.Value<decimal?>("remaining_balance") ?? 0m
                    };

                    if (invObj["items"] is JArray itArr)
                    {
                        foreach (var itObj in itArr.OfType<JObject>())
                        {
                            if (!Guid.TryParse(itObj.Value<string?>("id"), out var itemId) ||
                                !Guid.TryParse(itObj.Value<string?>("product_id"), out var prodId))
                                continue;

                            inv.Items.Add(new ReturnableItemDto
                            {
                                Id = itemId,
                                TransactionId = invId,
                                DocRef = itObj.Value<string?>("doc_ref") ?? inv.DocRef,
                                TransactionDate = itObj.Value<DateTime?>("transaction_date") ?? inv.CreatedAt,
                                ProductId = prodId,
                                ProductName = itObj.Value<string?>("product_name") ?? "Produit",
                                ProductBrand = itObj.Value<string?>("product_brand") ?? string.Empty,
                                ProductReference = itObj.Value<string?>("product_reference") ?? string.Empty,
                                Quantity = itObj.Value<int?>("quantity") ?? 0,
                                ReturnedQuantity = itObj.Value<int?>("returned_quantity") ?? 0,
                                AvailableQty = itObj.Value<int?>("available_qty") ?? 0,
                                GrossUnitPrice = itObj.Value<decimal?>("gross_unit_price") ?? 0m,
                                DiscountPercent = itObj.Value<decimal?>("discount_percent") ?? 0m,
                                NetUnitPrice = itObj.Value<decimal?>("net_unit_price") ?? 0m
                            });
                        }
                    }

                    result.Invoices.Add(inv);
                }
            }

            return result;
        }

        public async Task<AvoirSaveResult> SaveAvoirDraftAtomicAsync(
            Guid? avoirId,
            string type,
            Guid partyId,
            Guid? parentTxId,
            string settlementMode,
            Guid? cashRegisterId,
            string? notes,
            DateTime? avoirDate,
            List<AvoirDraftLineRequest> items,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var payloadItems = items.Select(i => new
            {
                product_id = i.ProductId,
                quantity = i.Quantity,
                unit_price = Math.Round(i.UnitPrice, 2),
                discount_percent = Math.Round(i.DiscountPercent, 2),
                original_transaction_id = i.OriginalTransactionId?.ToString(),
                original_transaction_item_id = i.OriginalTransactionItemId?.ToString(),
                original_transaction_number = i.OriginalTransactionNumber,
                original_transaction_date = i.OriginalTransactionDate?.ToString("o")
            }).ToList();

            var parameters = new Dictionary<string, object?>
            {
                { "p_avoir_id", avoirId?.ToString() },
                { "p_type", string.Equals(type, "avoir_fournisseur", StringComparison.OrdinalIgnoreCase) ? "avoir_fournisseur" : "avoir_client" },
                { "p_party_id", partyId.ToString() },
                { "p_parent_tx_id", parentTxId?.ToString() },
                { "p_settlement_mode", string.Equals(settlementMode, "cash", StringComparison.OrdinalIgnoreCase) ? "cash" : "debt" },
                { "p_cash_register_id", cashRegisterId?.ToString() },
                { "p_notes", string.IsNullOrWhiteSpace(notes) ? null : notes.Trim() },
                { "p_avoir_date", avoirDate?.ToString("yyyy-MM-dd") },
                { "p_items", payloadItems }
            };

            var response = await _supabaseService.Client.Rpc("save_avoir_draft_atomic", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide lors de l'enregistrement du brouillon d'avoir.");

            var obj = JObject.Parse(response.Content);
            return new AvoirSaveResult
            {
                Success = obj.Value<bool?>("success") ?? true,
                Id = Guid.Parse(obj.Value<string?>("id") ?? throw new Exception("ID manquant dans la réponse RPC.")),
                DocRef = obj.Value<string?>("doc_ref") ?? string.Empty,
                Status = obj.Value<string?>("status") ?? "Brouillon",
                TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m
            };
        }

        public async Task<(bool Success, string Message, string? TransactionId)> ConvertAvoirToTransactionAsync(
            string preOrderId,
            string currentUserId,
            string? activeRegisterId,
            bool applyToDebt,
            string? notes = null,
            string? clientRequestId = null)
        {
            try
            {
                var preOrder = await _supabaseService.Client.From<PreOrder>().Where(p => p.Id == preOrderId).Single();
                if (preOrder == null) return (false, "Avoir introuvable.", null);

                var items = await GetPreOrderItemsAsync(preOrderId);
                if (items == null || items.Count == 0) return (false, "Aucun article dans l'avoir.", null);

                if (string.IsNullOrEmpty(preOrder.ConvertedTransactionId) &&
                    items.All(i => string.IsNullOrEmpty(i.OriginalTransactionId) && string.IsNullOrEmpty(i.OriginalTransactionItemId)))
                {
                    return (false, "La facture d'origine n'est pas spécifiée et les articles n'ont pas d'origine.", null);
                }

                var category = preOrder.Type == "avoir_client" ? "sale_return" : "purchase_return";
                var rpcItems = new List<object>();

                foreach (var item in items)
                {
                    string? resolvedOrigItemId = item.OriginalTransactionItemId;
                    string? targetTxId = !string.IsNullOrEmpty(item.OriginalTransactionId)
                        ? item.OriginalTransactionId
                        : preOrder.ConvertedTransactionId;

                    if (string.IsNullOrWhiteSpace(resolvedOrigItemId) && !string.IsNullOrWhiteSpace(targetTxId))
                    {
                        var parentItemResponse = await _supabaseService.Client.From<TransactionItem>()
                            .Select(TransactionItem.SafeSelectColumns)
                            .Where(ti => ti.TransactionId == targetTxId && ti.ProductId == item.ProductId)
                            .Get();

                        var parentItem = parentItemResponse.Models.FirstOrDefault();
                        resolvedOrigItemId = parentItem?.Id;
                    }

                    if (string.IsNullOrWhiteSpace(resolvedOrigItemId))
                        return (false, $"Ligne d'origine introuvable pour « {item.ProductName ?? "Article"} ».", null);

                    rpcItems.Add(new
                    {
                        id = resolvedOrigItemId,
                        return_qty = item.Quantity,
                        unit_price = item.UnitPrice,
                        product_name = item.ProductName,
                        product_brand = item.ProductBrand,
                        product_reference = item.ProductReference,
                        original_tx_id = targetTxId
                    });
                }

                var reqId = string.IsNullOrWhiteSpace(clientRequestId) ? Guid.NewGuid().ToString("N") : clientRequestId.Trim();
                Guid.TryParse(preOrderId, out var poGuid);
                var rpcParams = new Dictionary<string, object?>
                {
                    { "p_parent_transaction_id", preOrder.ConvertedTransactionId },
                    { "p_category", category },
                    { "p_party_id", preOrder.PartyId ?? "" },
                    { "p_party_type", preOrder.PartyType ?? "" },
                    { "p_driver_id", string.IsNullOrWhiteSpace(currentUserId) ? null : currentUserId },
                    { "p_register_id", applyToDebt ? null : (string.IsNullOrWhiteSpace(activeRegisterId) ? null : activeRegisterId) },
                    { "p_items", rpcItems },
                    { "p_apply_to_debt", applyToDebt },
                    { "p_pre_order_id", poGuid != Guid.Empty ? poGuid.ToString() : null },
                    { "p_notes", string.IsNullOrWhiteSpace(notes) ? preOrder.Notes : notes.Trim() },
                    { "p_client_request_id", reqId }
                };

                var response = await _supabaseService.Client.Rpc("process_return_transaction", rpcParams!);
                var newTransactionIdStr = response?.Content?.Trim('"');

                if (string.IsNullOrEmpty(newTransactionIdStr))
                    return (false, "Erreur lors du traitement de l'avoir par la base de données.", null);

                var cache = App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache;
                cache?.InvalidateParties();
                cache?.InvalidateProducts();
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

                var rpcParams = new Dictionary<string, object?>
                {
                    { "p_return_transaction_id", preOrder.ConvertedTransactionId },
                    { "p_user_id", string.IsNullOrWhiteSpace(currentUserId) ? null : currentUserId }
                };

                await _supabaseService.Client.Rpc("cancel_return_transaction", rpcParams!);

                var cache = App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache;
                cache?.InvalidateParties();
                cache?.InvalidateProducts();
                return (true, "Avoir annulé avec succès.");
            }
            catch (Exception ex)
            {
                return (false, $"Erreur lors de l'annulation: {ex.Message}");
            }
        }

        public async Task<PreOrder?> GetPreOrderByIdAsync(string preOrderId)
        {
            if (string.IsNullOrWhiteSpace(preOrderId)) return null;
            try
            {
                var preOrder = await _supabaseService.Client.From<PreOrder>()
                    .Filter("id", Postgrest.Constants.Operator.Equals, preOrderId)
                    .Single();
                if (preOrder != null && !string.IsNullOrEmpty(preOrder.PartyId))
                {
                    var party = await _supabaseService.Client.From<Profile>()
                        .Filter("id", Postgrest.Constants.Operator.Equals, preOrder.PartyId)
                        .Single();
                    if (party != null)
                    {
                        preOrder.PartyName = party.Name;
                        preOrder.PartyPhone = party.Phone;
                        preOrder.PartyDebt = party.TotalDebt ?? 0m;
                    }
                }
                return preOrder;
            }
            catch
            {
                return null;
            }
        }
    }
}
