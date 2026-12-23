using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ISalesService
    {
        Task<PosBootstrapResult> GetPosBootstrapAsync(CancellationToken cancellationToken = default);
        Task<PosBootstrapResult> GetPosBootstrapAsync(DateTime? sinceUtc, CancellationToken cancellationToken = default);

        Task<PosSaleResult> ProcessSaleAsync(
            Guid customerId,
            List<PosSaleLineRequest> items,
            decimal discount,
            decimal amountPaid,
            string paymentMethod,
            string? notes,
            Guid? registerId,
            CancellationToken cancellationToken = default,
            string? clientRequestId = null);

        Task<string> CreateSaleAsync(
            Profile customer,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount);
    }
}
