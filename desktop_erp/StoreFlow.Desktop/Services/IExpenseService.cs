using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IExpenseService
    {
        Task<List<ExpenseCategory>> GetActiveCategoriesAsync();
        Task<List<ExpenseCategory>> GetAllCategoriesAsync();
        Task<ExpenseCategory> CreateCategoryAsync(string name);
        Task UpdateCategoryAsync(Guid id, string name, bool isActive);

        Task<List<ExpenseDetail>> GetExpensesAsync(string? categoryId = null, DateTime? startDate = null, DateTime? endDate = null);
        Task<decimal> GetTotalExpensesAsync(DateTime? startDate = null, DateTime? endDate = null);

        Task<ExpensesWorkspaceResult> GetExpensesWorkspaceAsync(
            DateTime? startDate = null,
            DateTime? endDate = null,
            Guid? categoryId = null,
            Guid? registerId = null,
            string? search = null,
            bool includeReversed = false,
            int page = 1,
            int pageSize = 50,
            CancellationToken cancellationToken = default);

        Task<bool> LogExpenseAsync(
            decimal amount,
            string title,
            string? expenseCategoryId = null,
            string category = "expense",
            Guid? registerId = null,
            DateTime? expenseTimestamp = null);

        Task UpdateExpenseAsync(
            Guid cashTxId,
            decimal amount,
            string title,
            Guid? expenseCategoryId,
            Guid? registerId,
            DateTime? expenseTimestamp);

        Task<(bool RedirectedToAdmin, string Message)> CancelExpenseReversalAsync(
            Guid cashTxId,
            string? reason = null,
            Guid? targetRegisterId = null);

        Task DeleteExpenseAsync(string id);
    }
}
