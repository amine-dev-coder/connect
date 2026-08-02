using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IExpenseService
    {
        Task<List<ExpenseCategory>> GetActiveCategoriesAsync();
        Task<List<ExpenseDetail>> GetExpensesAsync(string? categoryId = null, System.DateTime? startDate = null, System.DateTime? endDate = null);
        Task<decimal> GetTotalExpensesAsync(System.DateTime? startDate = null, System.DateTime? endDate = null);
        Task<bool> LogExpenseAsync(decimal amount, string title, string? expenseCategoryId = null, string category = "expense");
        Task DeleteExpenseAsync(string id);
    }
}
