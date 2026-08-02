using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPaymentService
    {
        Task<List<CashTransaction>> GetPaymentsByTransactionIdAsync(string transactionId);
        Task<(bool Success, string Message)> CancelPaymentAsync(string cashTransactionId, string userId, string reason);
    }
}
