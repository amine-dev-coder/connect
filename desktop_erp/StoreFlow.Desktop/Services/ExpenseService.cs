using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Postgrest;
using System.Text.Json;

namespace StoreFlow.Desktop.Services
{
    public class ExpenseService : IExpenseService
    {
        private readonly SupabaseService _supabaseService;

        public ExpenseService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<List<ExpenseCategory>> GetActiveCategoriesAsync()
        {
            var response = await _supabaseService.Client.From<ExpenseCategory>()
                .Order(x => x.Name, Constants.Ordering.Ascending)
                .Get();
            
            var list = response.Models.Where(x => x.IsActive == true).ToList();
            
            if (list.Count == 0)
            {
                var defaultCats = new List<ExpenseCategory>
                {
                    new ExpenseCategory { Name = "Loyer", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Électricité", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Internet/Téléphone", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Eau", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Fournitures de bureau", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Salaires", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Carburant/Transport", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Maintenance & Réparations", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Marketing & Publicité", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Assurances", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Taxes et impôts", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Nettoyage et entretien", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Frais bancaires", IsActive = true, CreatedAt = DateTime.UtcNow },
                    new ExpenseCategory { Name = "Autres dépenses", IsActive = true, CreatedAt = DateTime.UtcNow }
                };
                
                try
                {
                    await _supabaseService.Client.From<ExpenseCategory>().Insert(defaultCats);
                    response = await _supabaseService.Client.From<ExpenseCategory>().Order(x => x.Name, Constants.Ordering.Ascending).Get();
                    list = response.Models.Where(x => x.IsActive == true).ToList();
                }
                catch
                {
                    // If insert fails due to RLS, just return the in-memory list so the UI still works
                    list = defaultCats;
                }
            }
            
            return list;
        }

        public async Task<List<ExpenseDetail>> GetExpensesAsync(string? categoryId = null, DateTime? startDate = null, DateTime? endDate = null)
        {
            var query = _supabaseService.Client.From<ExpenseDetail>().Select("*");

            if (!string.IsNullOrEmpty(categoryId))
            {
                query = query.Where(x => x.ExpenseCategoryId == categoryId);
            }

            if (startDate.HasValue)
            {
                var sDate = startDate.Value.ToUniversalTime();
                query = query.Where(x => x.Timestamp >= sDate);
            }

            if (endDate.HasValue)
            {
                var eDate = endDate.Value.ToUniversalTime();
                query = query.Where(x => x.Timestamp <= eDate);
            }

            var response = await query
                .Order(x => x.Timestamp, Constants.Ordering.Descending)
                .Get();
                
            return response.Models;
        }

        public async Task<decimal> GetTotalExpensesAsync(DateTime? startDate = null, DateTime? endDate = null)
        {
            try
            {
                var parameters = new Dictionary<string, object>();
                if (startDate.HasValue) parameters.Add("start_date", startDate.Value.ToUniversalTime().ToString("O"));
                if (endDate.HasValue) parameters.Add("end_date", endDate.Value.ToUniversalTime().ToString("O"));

                var response = await _supabaseService.Client.Rpc("get_total_expenses", parameters);
                if (response != null && decimal.TryParse(response.Content, out var total))
                {
                    return total;
                }
                return 0;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error fetching total expenses: {ex.Message}");
                return 0;
            }
        }

        public async Task<bool> LogExpenseAsync(decimal amount, string title, string? expenseCategoryId = null, string category = "expense")
        {
            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId))
                {
                    throw new Exception("Utilisateur non identifié.");
                }

                var parameters = new Dictionary<string, object>
                {
                    { "arg_driver_id", userId },
                    { "arg_amount", amount },
                    { "arg_title", title },
                    { "arg_expense_category_id", expenseCategoryId ?? (object)null! },
                    { "arg_category", category }
                };

                var response = await _supabaseService.Client.Rpc("log_expense", parameters);
                return response != null;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error logging expense: {ex.Message}");
                throw;
            }
        }

        public async Task DeleteExpenseAsync(string id)
        {
            await _supabaseService.Client.From<CashTransaction>()
                .Where(x => x.Id == id)
                .Delete();
        }
    }
}
