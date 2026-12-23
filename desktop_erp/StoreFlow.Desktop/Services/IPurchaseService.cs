using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPurchaseService
    {
        Task<PurchaseBootstrapResult> GetPurchaseBootstrapAsync(CancellationToken cancellationToken = default);
        Task<PurchaseBootstrapResult> GetPurchaseBootstrapAsync(DateTime? sinceUtc, CancellationToken cancellationToken = default);

        Task<PurchaseTransactionResult> ProcessPurchaseAsync(
            Guid supplierId,
            List<PurchaseLineRequest> items,
            decimal discount,
            decimal amountPaid,
            string paymentMethod,
            string? notes,
            Guid? registerId,
            CancellationToken cancellationToken = default,
            string? clientRequestId = null);

        Task<string> CreatePurchaseAsync(
            Profile supplier,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount,
            List<ProductPriceUpdate>? priceUpdates = null);
    }
}
