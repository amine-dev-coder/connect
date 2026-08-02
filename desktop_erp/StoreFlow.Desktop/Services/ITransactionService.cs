using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ITransactionService
    {
        Task<List<TransactionWithParty>> GetTransactionsAsync();
        Task<(List<TransactionWithParty> Items, int TotalCount)> GetTransactionsPaginatedAsync(int page, int pageSize, string category = null, string searchQuery = null, DateTime? startDate = null, DateTime? endDate = null, string paymentMethod = null, string source = null);
        Task<TransactionWithParty?> GetTransactionByIdAsync(string id);
        Task<(bool Success, string Message)> ExecuteRetourEnBrouillonAsync(string preOrderId, string userId, string reason);
        Task<(bool Success, string Message)> ExecuteExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId);
        Task<(bool Success, string Message)> ExecuteSupplierExclusivePaymentAsync(string transactionId, decimal amount, string paymentMethod, string reason, string userId);
        Task<(bool Success, string Message)> RegisterSupplierPaymentAsync(string supplierId, decimal amount, string paymentMethod, string notes, string userId);
        Task<(bool Success, string Message)> RegisterCustomerPaymentAsync(string customerId, decimal amount, string paymentMethod, string notes, string userId);
        Task<(bool Success, string Message)> CancelTransactionUnifiedAsync(string transactionId, string userId, string reason, string category);
        Task<string?> GetPreOrderIdFromTransactionAsync(string transactionId);
        Task<List<TransactionLogWithDetails>> GetTransactionLogsAsync(string preOrderId, string? transactionId);
        Task<List<TransactionLogWithDetails>> GetExclusivePaymentLogsAsync();
        Task<List<(Transaction Transaction, TransactionItem Item)>> GetHistoriqueProduitParTiersAsync(string partyId, string category, string searchQuery);
        Task<(SalesTotalDTO? Data, string DebugRaw)> GetTotalSalesAsync(string? startDate = null, string? endDate = null);
        Task<(PurchasesTotalDTO? Data, string DebugRaw)> GetTotalPurchasesAsync(string? startDate = null, string? endDate = null);
    }
}
