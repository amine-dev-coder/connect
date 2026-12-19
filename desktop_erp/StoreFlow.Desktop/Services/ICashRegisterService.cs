using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICashRegisterService
    {
        Task<IEnumerable<CashRegister>> GetAllRegistersAsync();
        Task<List<ExpenseRegisterOptionDto>> GetOpenRegisterOptionsAsync();
        Task<CashRegister?> GetMyOpenRegisterAsync();
        Task<(bool Success, string Message)> InitializeAdminRegisterAsync();
        Task<(bool Success, string Message)> AdminCloseDriverRegisterAsync(string driverRegisterId, decimal actualClosingBalance, string discrepancyReason);
        Task<(bool Success, string Message)> ReopenDriverRegisterAsync(string driverRegisterId, string reason);
        Task<IEnumerable<CashTransaction>> GetRegisterTransactionsAsync(string registerId);
        Task<List<CashRegisterAuditLog>> GetRegisterAuditLogsAsync(string registerId);

        // Driver-scoped operations
        Task<DriverWorkspaceDashboardData> GetDriverDashboardWorkspaceAsync(DateTime? asOfDate = null);
        Task<List<CashRegister>> GetDriverRegistersAsync();
        Task<(bool Success, string Message)> OpenDriverRegisterAsync();
        Task<List<TransferTargetRegisterOption>> GetTransferTargetRegistersAsync();
        Task<(bool Success, string Message)> TransferDriverCashAsync(string sourceRegisterId, TransferTargetRegisterOption target, decimal amount, string? description = null);
        Task<(bool Success, string Message)> CloseDriverRegisterAsync(string sourceRegisterId, TransferTargetRegisterOption target, decimal actualClosingBalance, string discrepancyReason);
    }
}
