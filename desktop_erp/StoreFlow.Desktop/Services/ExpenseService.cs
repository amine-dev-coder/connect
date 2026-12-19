using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using Postgrest;
using StoreFlow.Desktop.Models;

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
            var all = await GetAllCategoriesAsync();
            return all.Where(x => x.IsActive == true).ToList();
        }

        public async Task<List<ExpenseCategory>> GetAllCategoriesAsync()
        {
            var response = await _supabaseService.Client.From<ExpenseCategory>()
                .Order(x => x.Name, Constants.Ordering.Ascending)
                .Get();

            return response.Models
                .OrderBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase)
                .ToList();
        }

        public async Task<ExpenseCategory> CreateCategoryAsync(string name)
        {
            var clean = (name ?? string.Empty).Trim();
            if (string.IsNullOrWhiteSpace(clean))
                throw new ArgumentException("Le nom de la catégorie est requis.");

            var existing = await GetAllCategoriesAsync();
            var match = existing.FirstOrDefault(c =>
                string.Equals(c.Name?.Trim(), clean, StringComparison.OrdinalIgnoreCase));
            if (match != null)
            {
                if (match.IsActive != true)
                {
                    await UpdateCategoryAsync(Guid.Parse(match.Id!), clean, true);
                    match.IsActive = true;
                }
                return match;
            }

            var cat = new ExpenseCategory
            {
                Id = Guid.NewGuid().ToString(),
                Name = clean,
                IsActive = true,
                CreatedAt = DateTime.UtcNow
            };

            var resp = await _supabaseService.Client.From<ExpenseCategory>().Insert(cat);
            return resp.Models.FirstOrDefault() ?? cat;
        }

        public async Task UpdateCategoryAsync(Guid id, string name, bool isActive)
        {
            var clean = (name ?? string.Empty).Trim();
            if (string.IsNullOrWhiteSpace(clean))
                throw new ArgumentException("Le nom de la catégorie ne peut pas être vide.");

            var existing = await GetAllCategoriesAsync();
            var duplicate = existing.FirstOrDefault(c =>
                !string.Equals(c.Id, id.ToString(), StringComparison.OrdinalIgnoreCase) &&
                string.Equals(c.Name?.Trim(), clean, StringComparison.OrdinalIgnoreCase));
            if (duplicate != null)
                throw new InvalidOperationException($"Une catégorie nommée « {clean} » existe déjà.");

            await _supabaseService.Client.From<ExpenseCategory>()
                .Where(c => c.Id == id.ToString())
                .Set(c => c.Name!, clean)
                .Set(c => c.IsActive!, isActive)
                .Update();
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
                var sDate = DateTime.SpecifyKind(startDate.Value.Date, DateTimeKind.Local).ToUniversalTime();
                query = query.Where(x => x.Timestamp >= sDate);
            }

            if (endDate.HasValue)
            {
                var eDate = DateTime.SpecifyKind(endDate.Value.Date.AddDays(1), DateTimeKind.Local).ToUniversalTime();
                query = query.Where(x => x.Timestamp < eDate);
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
                if (startDate.HasValue)
                {
                    var sDate = DateTime.SpecifyKind(startDate.Value.Date, DateTimeKind.Local).ToUniversalTime();
                    parameters.Add("start_date", sDate.ToString("O"));
                }
                if (endDate.HasValue)
                {
                    var eDate = DateTime.SpecifyKind(endDate.Value.Date.AddDays(1).AddTicks(-1), DateTimeKind.Local).ToUniversalTime();
                    parameters.Add("end_date", eDate.ToString("O"));
                }

                var response = await _supabaseService.Client.Rpc("get_total_expenses", parameters);
                var raw = response?.Content?.Trim().Trim('"');
                if (!string.IsNullOrWhiteSpace(raw) &&
                    decimal.TryParse(raw, NumberStyles.Any, CultureInfo.InvariantCulture, out var total))
                {
                    return total;
                }
                return 0m;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error fetching total expenses: {ex.Message}");
                return 0m;
            }
        }

        public async Task<ExpensesWorkspaceResult> GetExpensesWorkspaceAsync(
            DateTime? startDate = null,
            DateTime? endDate = null,
            Guid? categoryId = null,
            Guid? registerId = null,
            string? search = null,
            bool includeReversed = false,
            int page = 1,
            int pageSize = 50,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_start_date", startDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) },
                { "p_category_id", categoryId },
                { "p_register_id", registerId },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_include_reversed", includeReversed },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 5000) }
            };

            var response = await _supabaseService.Client.Rpc("get_expenses_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new ExpensesWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["summary"] is JObject sTok)
            {
                result.Summary = new ExpenseWorkspaceSummaryDto
                {
                    TotalAmount = sTok.Value<decimal?>("total_amount") ?? 0m,
                    ExpenseCount = sTok.Value<int?>("expense_count") ?? 0,
                    AvgAmount = sTok.Value<decimal?>("avg_amount") ?? 0m,
                    ReversedCount = sTok.Value<int?>("reversed_count") ?? 0,
                    CurrentMonthTotal = sTok.Value<decimal?>("current_month_total") ?? 0m,
                    PrevMonthTotal = sTok.Value<decimal?>("prev_month_total") ?? 0m,
                    PeriodPrevTotal = sTok.Value<decimal?>("period_prev_total") ?? 0m,
                    HasCustomPrev = sTok.Value<bool?>("has_custom_prev") ?? false,
                    TopCategoryName = sTok.Value<string?>("top_category_name") ?? "Aucune",
                    TopCategoryAmount = sTok.Value<decimal?>("top_category_amount") ?? 0m,
                    TopCategorySharePct = sTok.Value<decimal?>("top_category_share_pct") ?? 0m
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;

            if (root["category_breakdown"] is JArray bdArr)
            {
                foreach (var b in bdArr.OfType<JObject>())
                {
                    result.CategoryBreakdown.Add(new ExpenseCategoryBreakdownDto
                    {
                        CategoryId = Guid.TryParse(b.Value<string?>("category_id"), out var cid) ? cid : null,
                        CategoryName = b.Value<string?>("category_name") ?? "Divers",
                        ExpenseCount = b.Value<int?>("expense_count") ?? 0,
                        TotalAmount = b.Value<decimal?>("total_amount") ?? 0m,
                        SharePct = b.Value<decimal?>("share_pct") ?? 0m
                    });
                }
            }

            if (root["items"] is JArray itemsArr)
            {
                foreach (var row in itemsArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var id))
                        continue;

                    result.Items.Add(new ExpenseWorkspaceItemDto
                    {
                        Id = id,
                        RegisterId = Guid.TryParse(row.Value<string?>("register_id"), out var rid) ? rid : Guid.Empty,
                        RegisterType = row.Value<string?>("register_type") ?? "driver",
                        RegisterClosed = row.Value<bool?>("register_closed") ?? false,
                        RegisterLabel = row.Value<string?>("register_label") ?? "Caisse",
                        TransactionId = Guid.TryParse(row.Value<string?>("transaction_id"), out var txid) ? txid : null,
                        Amount = row.Value<decimal?>("amount") ?? 0m,
                        Timestamp = row.Value<DateTime?>("timestamp") ?? DateTime.UtcNow,
                        Title = row.Value<string?>("title") ?? string.Empty,
                        ExpenseCategoryId = Guid.TryParse(row.Value<string?>("expense_category_id"), out var ecid) ? ecid : null,
                        ExpenseCategoryName = row.Value<string?>("expense_category_name") ?? "Divers",
                        DriverId = Guid.TryParse(row.Value<string?>("driver_id"), out var did) ? did : null,
                        DriverName = row.Value<string?>("driver_name") ?? "Système",
                        DriverRole = row.Value<string?>("driver_role") ?? "driver",
                        IsReversed = row.Value<bool?>("is_reversed") ?? false,
                        ReversedAt = row.Value<DateTime?>("reversed_at"),
                        ReversalTitle = row.Value<string?>("reversal_title")
                    });
                }
            }

            result.OpenRegisters = ParseRegisterOptions(root["open_registers"] as JArray);
            result.AllRegisters = ParseRegisterOptions(root["all_registers"] as JArray);

            if (root["categories"] is JArray catArr)
            {
                foreach (var c in catArr.OfType<JObject>())
                {
                    result.Categories.Add(new ExpenseCategory
                    {
                        Id = c.Value<string?>("id"),
                        Name = c.Value<string?>("name"),
                        IsActive = c.Value<bool?>("is_active") ?? true,
                        CreatedAt = c.Value<DateTime?>("created_at")
                    });
                }
            }

            return result;
        }

        private static List<ExpenseRegisterOptionDto> ParseRegisterOptions(JArray? arr)
        {
            var list = new List<ExpenseRegisterOptionDto>();
            if (arr == null) return list;

            foreach (var r in arr.OfType<JObject>())
            {
                if (!Guid.TryParse(r.Value<string?>("id"), out var id))
                    continue;

                list.Add(new ExpenseRegisterOptionDto
                {
                    Id = id,
                    Type = r.Value<string?>("type") ?? "driver",
                    DriverId = Guid.TryParse(r.Value<string?>("driver_id"), out var did) ? did : null,
                    DriverName = r.Value<string?>("driver_name") ?? string.Empty,
                    Label = r.Value<string?>("label") ?? string.Empty,
                    ShortLabel = r.Value<string?>("short_label") ?? string.Empty,
                    CurrentBalance = r.Value<decimal?>("current_balance") ?? 0m,
                    IsClosed = r.Value<bool?>("is_closed") ?? false,
                    Date = r.Value<DateTime?>("date")
                });
            }
            return list;
        }

        public async Task<bool> LogExpenseAsync(
            decimal amount,
            string title,
            string? expenseCategoryId = null,
            string category = "expense",
            Guid? registerId = null,
            DateTime? expenseTimestamp = null)
        {
            var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
            if (string.IsNullOrEmpty(userId))
                throw new Exception("Utilisateur non identifié.");

            Guid? parsedCategoryId = Guid.TryParse(expenseCategoryId, out var cid) ? cid : null;

            var parameters = new Dictionary<string, object?>
            {
                { "arg_driver_id", userId },
                { "arg_amount", Math.Round(amount, 2) },
                { "arg_title", title },
                { "arg_expense_category_id", parsedCategoryId },
                { "arg_category", category },
                { "arg_register_id", registerId },
                { "arg_timestamp", expenseTimestamp?.ToUniversalTime().ToString("O") }
            };

            var response = await _supabaseService.Client.Rpc("log_expense", parameters);
            return response != null;
        }

        public async Task UpdateExpenseAsync(
            Guid cashTxId,
            decimal amount,
            string title,
            Guid? expenseCategoryId,
            Guid? registerId,
            DateTime? expenseTimestamp)
        {
            var parameters = new Dictionary<string, object?>
            {
                { "p_cash_tx_id", cashTxId },
                { "p_amount", Math.Round(amount, 2) },
                { "p_title", title },
                { "p_expense_category_id", expenseCategoryId },
                { "p_register_id", registerId },
                { "p_timestamp", expenseTimestamp?.ToUniversalTime().ToString("O") }
            };

            await _supabaseService.Client.Rpc("update_expense_rpc", parameters);
        }

        public async Task<(bool RedirectedToAdmin, string Message)> CancelExpenseReversalAsync(
            Guid cashTxId,
            string? reason = null,
            Guid? targetRegisterId = null)
        {
            var parameters = new Dictionary<string, object?>
            {
                { "p_cash_tx_id", cashTxId },
                { "p_reason", string.IsNullOrWhiteSpace(reason) ? null : reason.Trim() },
                { "p_target_register_id", targetRegisterId }
            };

            var response = await _supabaseService.Client.Rpc("cancel_expense_reversal_rpc", parameters);
            if (response != null && !string.IsNullOrWhiteSpace(response.Content))
            {
                var obj = JObject.Parse(response.Content);
                bool redirected = obj.Value<bool?>("redirected_to_admin") ?? false;
                string msg = redirected
                    ? "Dépense contre-passée et réintégrée dans la Caisse Admin ouverte (la caisse d'origine étant clôturée)."
                    : "Dépense annulée par contre-passation comptable.";
                return (redirected, msg);
            }

            return (false, "Dépense annulée par contre-passation comptable.");
        }

        public async Task DeleteExpenseAsync(string id)
        {
            if (Guid.TryParse(id, out var cashTxId))
            {
                await CancelExpenseReversalAsync(cashTxId, "Suppression depuis l'interface Dépenses");
                return;
            }

            await _supabaseService.Client.From<CashTransaction>()
                .Where(x => x.Id == id)
                .Delete();
        }
    }
}
