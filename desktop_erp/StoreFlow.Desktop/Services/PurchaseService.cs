using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class PurchaseService : IPurchaseService
    {
        private readonly SupabaseService _supabaseService;

        public PurchaseService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<PurchaseBootstrapResult> GetPurchaseBootstrapAsync(CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var response = await _supabaseService.Client.Rpc("get_purchase_bootstrap", new Dictionary<string, object?>());
            cancellationToken.ThrowIfCancellationRequested();

            var result = new PurchaseBootstrapResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["permissions"] is JObject permObj)
            {
                var parsedPerms = DriverPermissionService.ParseMyPermissions(permObj);
                _supabaseService.SetUserPermissions(parsedPerms.Permissions, parsedPerms.Preset);
            }

            if (root["suppliers"] is JArray supArr)
            {
                foreach (var s in supArr.OfType<JObject>())
                {
                    result.Suppliers.Add(new Profile
                    {
                        Id = s.Value<string?>("id") ?? string.Empty,
                        Name = s.Value<string?>("name"),
                        Phone = s.Value<string?>("phone"),
                        Email = s.Value<string?>("email"),
                        Address = s.Value<string?>("address"),
                        WilayaId = s.Value<int?>("wilaya_id"),
                        CommuneId = s.Value<int?>("commune_id"),
                        WilayaName = s.Value<string?>("wilaya_name") ?? string.Empty,
                        TotalDebt = s.Value<decimal?>("total_debt") ?? 0m,
                        ContactName = s.Value<string?>("contact_name"),
                        RC = s.Value<string?>("rc"),
                        NIF = s.Value<string?>("nif"),
                        Role = "supplier"
                    });
                }
            }

            if (root["products"] is JArray prodArr)
            {
                bool canViewBuying = _supabaseService.IsAdmin ||
                    _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

                foreach (var row in prodArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var pid))
                        continue;

                    decimal? buyingPrice = canViewBuying ? row.Value<decimal?>("buying_price") : null;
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
                        BuyingPrice = buyingPrice,
                        PricePerUnit = row.Value<decimal?>("price_per_unit") ?? 0m,
                        PricePerCarton = row.Value<decimal?>("price_per_carton") ?? 0m,
                        StockActuel = row.Value<int?>("stock_actuel") ?? 0,
                        StockMinimum = row.Value<int?>("stock_minimum") ?? 10,
                        IsActive = row.Value<bool?>("is_active") ?? true,
                        FifoAvgCost = canViewBuying ? (row.Value<decimal?>("fifo_avg_cost") ?? (buyingPrice ?? 0m)) : 0m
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

        public async Task<PurchaseTransactionResult> ProcessPurchaseAsync(
            Guid supplierId,
            List<PurchaseLineRequest> items,
            decimal discount,
            decimal amountPaid,
            string paymentMethod,
            string? notes,
            Guid? registerId,
            CancellationToken cancellationToken = default,
            string? clientRequestId = null)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var reqId = string.IsNullOrWhiteSpace(clientRequestId) ? Guid.NewGuid().ToString("N") : clientRequestId.Trim();

            var payloadItems = items.Select(i => new Dictionary<string, object>
            {
                { "product_id", i.ProductId },
                { "quantity", i.Quantity },
                { "unit_price", Math.Round(i.UnitPrice, 2) },
                { "discount_percent", Math.Round(Math.Clamp(i.DiscountPercent, 0m, 100m), 2) },
                { "update_selling_prices", i.UpdateSellingPrices },
                { "retail_price", Math.Round(Math.Max(0m, i.RetailPrice), 2) },
                { "wholesale_price", Math.Round(Math.Max(0m, i.WholesalePrice), 2) }
            }).ToList();

            var parameters = new Dictionary<string, object?>
            {
                { "p_supplier_id", supplierId },
                { "p_items", payloadItems },
                { "p_discount", Math.Round(Math.Max(0m, discount), 2) },
                { "p_amount_paid", Math.Round(Math.Max(0m, amountPaid), 2) },
                { "p_payment_method", string.IsNullOrWhiteSpace(paymentMethod) ? "Espèces" : paymentMethod },
                { "p_notes", string.IsNullOrWhiteSpace(notes) ? null : notes.Trim() },
                { "p_register_id", registerId },
                { "p_source", "desktop_purchase" },
                { "p_client_request_id", reqId }
            };

            var response = await _supabaseService.Client.Rpc("process_purchase_transaction", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide du serveur lors de l'enregistrement de l'achat.");

            var obj = JObject.Parse(response.Content);
            var paidTotal = obj.Value<decimal?>("amount_paid") ?? 0m;
            return new PurchaseTransactionResult
            {
                Success = obj.Value<bool?>("success") ?? false,
                IdempotentReplay = obj.Value<bool?>("idempotent_replay") ?? false,
                TransactionId = Guid.TryParse(obj.Value<string?>("transaction_id"), out var tid) ? tid : Guid.Empty,
                DocRef = obj.Value<string?>("doc_ref") ?? string.Empty,
                Subtotal = obj.Value<decimal?>("subtotal") ?? 0m,
                Discount = obj.Value<decimal?>("discount") ?? 0m,
                TotalAmount = obj.Value<decimal?>("total_amount") ?? 0m,
                AmountPaid = paidTotal,
                InvoiceAmountPaid = obj.Value<decimal?>("invoice_amount_paid") ?? paidTotal,
                ExcessFifoPaid = obj.Value<decimal?>("excess_fifo_paid") ?? 0m,
                ExcessPaymentId = Guid.TryParse(obj.Value<string?>("excess_payment_id"), out var exId) ? exId : null,
                DebtBefore = obj.Value<decimal?>("debt_before") ?? 0m,
                DebtAfter = obj.Value<decimal?>("debt_after") ?? 0m,
                ItemsCount = obj.Value<int?>("items_count") ?? items.Count
            };
        }

        public async Task<string> CreatePurchaseAsync(
            Profile supplier,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount,
            List<ProductPriceUpdate>? priceUpdates = null)
        {
            if (supplier == null || !Guid.TryParse(supplier.Id, out var sid))
                throw new ArgumentException("Fournisseur invalide.");

            var updateMap = priceUpdates?.ToDictionary(u => u.ProductId) ?? new Dictionary<Guid, ProductPriceUpdate>();

            var reqItems = new List<PurchaseLineRequest>();
            foreach (var item in items)
            {
                if (!Guid.TryParse(item.ProductId, out var pid))
                    continue;

                bool hasUpdate = updateMap.TryGetValue(pid, out var upd);
                reqItems.Add(new PurchaseLineRequest
                {
                    ProductId = pid,
                    Quantity = item.Quantity,
                    UnitPrice = item.UnitPrice,
                    DiscountPercent = item.DiscountPercent,
                    UpdateSellingPrices = hasUpdate,
                    RetailPrice = upd?.RetailPrice ?? 0m,
                    WholesalePrice = upd?.WholesalePrice ?? 0m
                });
            }

            var result = await ProcessPurchaseAsync(sid, reqItems, discount, amountPaid, paymentMethod, notes, null);
            return result.TransactionId.ToString();
        }
    }
}
