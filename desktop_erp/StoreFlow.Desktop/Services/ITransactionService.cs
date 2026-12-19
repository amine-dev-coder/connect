using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public sealed class SalesHistorySummaryDto
    {
        public decimal ActiveSalesTotal { get; set; }
        public decimal ActiveReturnsTotal { get; set; }
        public decimal NetCa { get; set; }
        public decimal SalesCollectedTotal { get; set; }
        public decimal SalesRemainingTotal { get; set; }
        public int ActiveSalesCount { get; set; }
        public int CancelledSalesCount { get; set; }
        public decimal CancelledSalesTotal { get; set; }
        public int ReturnsCount { get; set; }
        public int PaymentsCount { get; set; }
        public decimal PaymentsTotal { get; set; }
    }

    public sealed class SalesHistoryDriverOption
    {
        public Guid? Id { get; set; }
        public string Name { get; set; } = string.Empty;
        public override string ToString() => Name;
    }

    public sealed class SalesHistoryWorkspaceResult
    {
        public SalesHistorySummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal TabTotalAmount { get; set; }
        public List<TransactionWithParty> Items { get; set; } = new();
        public List<SalesHistoryDriverOption> Drivers { get; set; } = new();
    }

    public sealed class PurchaseHistorySummaryDto
    {
        public decimal ActivePurchasesTotal { get; set; }
        public decimal ActiveReturnsTotal { get; set; }
        public decimal NetPurchases { get; set; }
        public decimal PurchasesPaidTotal { get; set; }
        public decimal PurchasesRemainingTotal { get; set; }
        public int ActivePurchasesCount { get; set; }
        public int CancelledPurchasesCount { get; set; }
        public decimal CancelledPurchasesTotal { get; set; }
        public int ReturnsCount { get; set; }
        public int PaymentsCount { get; set; }
        public decimal PaymentsTotal { get; set; }
    }

    public sealed class PurchaseHistorySupplierOption
    {
        public Guid? Id { get; set; }
        public string Name { get; set; } = string.Empty;
        public override string ToString() => Name;
    }

    public sealed class PurchaseHistoryWorkspaceResult
    {
        public PurchaseHistorySummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal TabTotalAmount { get; set; }
        public List<TransactionWithParty> Items { get; set; } = new();
        public List<PurchaseHistorySupplierOption> Suppliers { get; set; } = new();
    }

    public interface ITransactionService
    {
        Task<List<TransactionWithParty>> GetTransactionsAsync();
        Task<SalesHistoryWorkspaceResult> GetSalesHistoryWorkspaceAsync(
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
            CancellationToken cancellationToken = default);
        Task<PurchaseHistoryWorkspaceResult> GetPurchaseHistoryWorkspaceAsync(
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
            CancellationToken cancellationToken = default);
        Task<(List<TransactionWithParty> Items, int TotalCount)> GetTransactionsPaginatedAsync(int page, int pageSize, string category = null, string searchQuery = null, DateTime? startDate = null, DateTime? endDate = null, string paymentMethod = null, string source = null);
        Task<TransactionWithParty?> GetTransactionByIdAsync(string id);
        Task<(bool Success, string Message)> ExecuteRetourEnBrouillonAsync(string preOrderId, string userId, string reason);
        Task<(bool Success, string Message)> ExecuteExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null);
        Task<(bool Success, string Message, string? PaymentTransactionId)> ExecuteExclusivePaymentDetailedAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null);
        Task<(bool Success, string Message)> ExecuteSupplierExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null);
        Task<(bool Success, string Message, string? PaymentTransactionId)> ExecuteSupplierExclusivePaymentDetailedAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId, Guid? registerId = null);
        Task<(bool Success, string Message)> RegisterSupplierPaymentAsync(string supplierId, decimal amount, string paymentMethod, string notes, string userId);
        Task<(bool Success, string Message)> RegisterCustomerPaymentAsync(string customerId, decimal amount, string paymentMethod, string notes, string userId);
        Task<(bool Success, string Message)> CancelTransactionUnifiedAsync(string transactionId, string userId, string reason, string category, string? source = null);
        Task<string?> GetPreOrderIdFromTransactionAsync(string transactionId);
        Task<List<TransactionLogWithDetails>> GetTransactionLogsAsync(string preOrderId, string? transactionId);
        Task<List<(Transaction Transaction, TransactionItem Item)>> GetHistoriqueProduitParTiersAsync(string partyId, string category, string searchQuery);
        Task<(SalesTotalDTO? Data, string DebugRaw)> GetTotalSalesAsync(string? startDate = null, string? endDate = null);
        Task<(PurchasesTotalDTO? Data, string DebugRaw)> GetTotalPurchasesAsync(string? startDate = null, string? endDate = null);
    }
}
