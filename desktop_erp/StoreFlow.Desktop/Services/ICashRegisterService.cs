using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public sealed class CashArchiveWorkspaceResult
    {
        public decimal TotalLiquidity { get; set; }
        public decimal AdminBalance { get; set; }
        public decimal OpenDriversBalance { get; set; }
        public int OpenDriversCount { get; set; }
        public int DiscrepanciesCount { get; set; }
        public int TotalCount { get; set; }
        public List<CashRegister> Registers { get; set; } = new();
    }

    public sealed class CashRegisterDetailsResult
    {
        public List<CashTransaction> Transactions { get; set; } = new();
        public List<CashRegisterAuditLog> AuditLogs { get; set; } = new();
    }

    public interface ICashRegisterService
    {
        Task<CashArchiveWorkspaceResult> GetCashArchiveWorkspaceAsync(int limit = 120);
        Task<CashRegisterDetailsResult> GetCashRegisterDetailsAsync(string registerId, int txLimit = 200);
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
        Task<(bool Success, string Message)> AddManualCashEntryAsync(string registerId, decimal amount, bool isInflow, string title, string category);
    }
}
