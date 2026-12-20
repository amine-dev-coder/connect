using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IDebtService
    {
        Task<DebtWorkspaceResult> GetDebtsWorkspaceAsync(
            string partyType,
            string filterMode = "debtors",
            string? search = null,
            string sortBy = "debt_desc",
            int minAgeDays = 0,
            int page = 1,
            int pageSize = 50,
            CancellationToken cancellationToken = default);

        Task<decimal> GetTotalCustomerDebtsAsync();
        Task<decimal> GetTotalSupplierDebtsAsync();

        Task<(bool Success, string Message)> ProcessPaymentAllocationAsync(
            string partyId,
            string partyType,
            decimal amount,
            string paymentMethod,
            string notes,
            string driverId,
            Guid? registerId = null,
            string? clientRequestId = null,
            decimal discount = 0m);

        Task<DebtPaymentAllocationResult> ProcessPaymentAllocationDetailedAsync(
            string partyId,
            string partyType,
            decimal amount,
            string paymentMethod,
            string notes,
            string driverId,
            Guid? registerId = null,
            string? clientRequestId = null,
            decimal discount = 0m);
    }
}
