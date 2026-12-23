using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class SalesService : ISalesService
    {
        private readonly SupabaseService _supabaseService;

        public SalesService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public Task<PosBootstrapResult> GetPosBootstrapAsync(CancellationToken cancellationToken = default)
            => GetPosBootstrapAsync(null, cancellationToken);

        public async Task<PosBootstrapResult> GetPosBootstrapAsync(DateTime? sinceUtc, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>();
            if (sinceUtc.HasValue)
            {
                parameters["p_since"] = sinceUtc.Value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);
            }

            var response = await _supabaseService.Client.Rpc("get_pos_bootstrap", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new PosBootstrapResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);
            result.Unchanged = root.Value<bool?>("unchanged") ?? false;
            result.IsDelta = root.Value<bool?>("delta") ?? false;
            result.FullProducts = root.Value<bool?>("full_products") ?? !result.IsDelta;
            result.RegistersChanged = root.Value<bool?>("regs_changed") ?? !result.Unchanged;
            result.ServerTimestampUtc = BootstrapResponseParser.ParseUtcTimestamp(root["server_ts"]) ?? DateTime.UtcNow;

            if (result.Unchanged)
                return result;

            if (root["permissions"] is JObject permObj)
            {
                var parsedPerms = DriverPermissionService.ParseMyPermissions(permObj);
                _supabaseService.SetUserPermissions(parsedPerms.Permissions, parsedPerms.Preset);
            }

            bool canViewBuying = _supabaseService.IsAdmin ||
                _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

            result.Customers = BootstrapResponseParser.ParseParties(root["customers"] as JArray, "customer");
            result.Products = BootstrapResponseParser.ParseProducts(root["products"] as JArray, canViewBuying);
            if (result.RegistersChanged)
            {
                result.OpenRegisters = BootstrapResponseParser.ParseRegisters(root["open_registers"] as JArray);
            }

            return result;
        }

        public async Task<PosSaleResult> ProcessSaleAsync(
            Guid customerId,
            List<PosSaleLineRequest> items,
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
                { "discount_percent", Math.Round(Math.Clamp(i.DiscountPercent, 0m, 100m), 2) }
            }).ToList();

            var parameters = new Dictionary<string, object?>
            {
                { "p_customer_id", customerId },
                { "p_items", payloadItems },
                { "p_discount", Math.Round(Math.Max(0m, discount), 2) },
                { "p_amount_paid", Math.Round(Math.Max(0m, amountPaid), 2) },
                { "p_payment_method", string.IsNullOrWhiteSpace(paymentMethod) ? "Espèces" : paymentMethod },
                { "p_notes", string.IsNullOrWhiteSpace(notes) ? null : notes.Trim() },
                { "p_register_id", registerId },
                { "p_source", "desktop_sale" },
                { "p_client_request_id", reqId }
            };

            var response = await RpcRetryHelper.ExecuteIdempotentRpcAsync(
                _supabaseService.Client,
                "process_sale_transaction",
                parameters,
                cancellationToken);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new Exception("Réponse vide du serveur lors de l'enregistrement de la vente.");

            var obj = JObject.Parse(response.Content);
            var paidTotal = obj.Value<decimal?>("amount_paid") ?? 0m;
            return new PosSaleResult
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
                TotalFifoCogs = obj.Value<decimal?>("total_fifo_cogs") ?? 0m,
                EstimatedMargin = obj.Value<decimal?>("estimated_margin") ?? 0m
            };
        }

        public async Task<string> CreateSaleAsync(
            Profile customer,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount)
        {
            if (customer == null || !Guid.TryParse(customer.Id, out var cid))
                throw new ArgumentException("Client invalide.");

            var reqItems = items
                .Where(i => Guid.TryParse(i.ProductId, out _))
                .Select(i => new PosSaleLineRequest
                {
                    ProductId = Guid.Parse(i.ProductId!),
                    Quantity = i.Quantity,
                    UnitPrice = i.UnitPrice,
                    DiscountPercent = i.DiscountPercent
                })
                .ToList();

            var res = await ProcessSaleAsync(cid, reqItems, discount, amountPaid, paymentMethod, notes, null);
            return res.TransactionId.ToString();
        }
    }
}
