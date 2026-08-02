using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICashRegisterService
    {
        Task<IEnumerable<CashRegister>> GetAllRegistersAsync();
        Task<CashRegister?> GetMyOpenRegisterAsync();
        Task<(bool Success, string Message)> OpenRegisterAsync(decimal openingBalance);
        Task<(bool Success, string Message)> CloseRegisterAsync(string registerId, decimal actualClosingBalance, string discrepancyReason);
        Task<(bool Success, string Message)> TransferFundsAsync(string sourceRegisterId, string destinationRegisterId, decimal amount, string description);
        Task<IEnumerable<CashTransaction>> GetRegisterTransactionsAsync(string registerId);
        Task<TreasuryDashboardData> GetTreasuryDashboardAsync();
    }
}
