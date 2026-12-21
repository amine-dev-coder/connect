using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;
using Microsoft.Extensions.Logging;

namespace StoreFlow.Desktop.Services
{
    public class CashRegisterService : ICashRegisterService
    {
        private readonly SupabaseService _supabaseService;
        private readonly ILogger<CashRegisterService> _logger;

        public CashRegisterService(SupabaseService supabaseService, ILogger<CashRegisterService> logger)
        {
            _supabaseService = supabaseService;
            _logger = logger;
        }

        private string CurrentUserId => _supabaseService.Client.Auth.CurrentUser?.Id 
                                        ?? throw new UnauthorizedAccessException("Utilisateur non authentifié.");

        public async Task<CashArchiveWorkspaceResult> GetCashArchiveWorkspaceAsync(int limit = 120)
        {
            var resp = await _supabaseService.Client.Rpc("get_cash_archive_workspace", new Dictionary<string, object?>
            {
                { "p_limit", Math.Clamp(limit, 1, 500) }
            });

            var result = new CashArchiveWorkspaceResult();
            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return result;

            var root = JObject.Parse(resp.Content);
            if (root["summary"] is JObject sumObj)
            {
                result.TotalLiquidity = sumObj.Value<decimal?>("total_liquidity") ?? 0m;
                result.AdminBalance = sumObj.Value<decimal?>("admin_balance") ?? 0m;
                result.OpenDriversBalance = sumObj.Value<decimal?>("open_drivers_balance") ?? 0m;
                result.OpenDriversCount = sumObj.Value<int?>("open_drivers_count") ?? 0;
                result.DiscrepanciesCount = sumObj.Value<int?>("discrepancies_count") ?? 0;
                result.TotalCount = sumObj.Value<int?>("total_count") ?? 0;
            }

            if (root["registers"] is JArray arr)
            {
                foreach (var obj in arr.OfType<JObject>())
                {
                    result.Registers.Add(new CashRegister
                    {
                        Id = obj.Value<string?>("id"),
                        DriverId = obj.Value<string?>("driver_id"),
                        DriverName = obj.Value<string?>("driver_name") ?? "Inconnu",
                        Date = obj.Value<DateTime?>("date") ?? DateTime.UtcNow.Date,
                        Type = obj.Value<string?>("type") ?? "driver",
                        Status = obj.Value<string?>("status") ?? "open",
                        IsClosed = obj.Value<bool?>("is_closed") ?? false,
                        OpeningBalance = obj.Value<decimal?>("opening_balance") ?? 0m,
                        CurrentBalance = obj.Value<decimal?>("current_balance") ?? 0m,
                        ActualClosingBalance = obj.Value<decimal?>("actual_closing_balance"),
                        DiscrepancyAmount = obj.Value<decimal?>("discrepancy_amount"),
                        DiscrepancyReason = obj.Value<string?>("discrepancy_reason"),
                        CreatedAt = obj.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                        ClosedAt = obj.Value<DateTime?>("closed_at"),
                        ReopenedAt = obj.Value<DateTime?>("reopened_at"),
                        ReopenedBy = obj.Value<string?>("reopened_by")
                    });
                }
            }

            return result;
        }

        public async Task<CashRegisterDetailsResult> GetCashRegisterDetailsAsync(string registerId, int txLimit = 200)
        {
            if (!Guid.TryParse(registerId, out var regGuid))
                return new CashRegisterDetailsResult();

            var resp = await _supabaseService.Client.Rpc("get_cash_register_details", new Dictionary<string, object?>
            {
                { "p_register_id", regGuid.ToString() },
                { "p_tx_limit", Math.Clamp(txLimit, 1, 500) }
            });

            var result = new CashRegisterDetailsResult();
            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return result;

            var root = JObject.Parse(resp.Content);
            if (root["transactions"] is JArray txArr)
            {
                foreach (var obj in txArr.OfType<JObject>())
                {
                    var ts = obj.Value<DateTime?>("timestamp") ?? DateTime.UtcNow;
                    result.Transactions.Add(new CashTransaction
                    {
                        Id = obj.Value<string?>("id"),
                        RegisterId = obj.Value<string?>("register_id"),
                        Title = obj.Value<string?>("title"),
                        Amount = obj.Value<decimal?>("amount") ?? 0m,
                        IsInflow = obj.Value<bool?>("is_inflow") ?? false,
                        Type = obj.Value<string?>("type"),
                        Category = obj.Value<string?>("category"),
                        ExpenseCategoryId = obj.Value<string?>("expense_category_id"),
                        TransactionId = obj.Value<string?>("transaction_id"),
                        OrderId = obj.Value<string?>("order_id"),
                        Timestamp = ts,
                        CreatedAt = ts
                    });
                }

                await PopulateTransferCounterpartiesAsync(result.Transactions);
            }

            if (root["audit_logs"] is JArray audArr)
            {
                foreach (var obj in audArr.OfType<JObject>())
                {
                    result.AuditLogs.Add(new CashRegisterAuditLog
                    {
                        Id = obj.Value<string?>("id"),
                        CashRegisterId = obj.Value<string?>("cash_register_id"),
                        ActionType = obj.Value<string?>("action_type"),
                        PerformedBy = obj.Value<string?>("performed_by"),
                        PerformedByName = obj.Value<string?>("performed_by_name") ?? "Système",
                        PerformedAt = obj.Value<DateTime?>("performed_at") ?? DateTime.UtcNow,
                        Reason = obj.Value<string?>("reason")
                    });
                }
            }

            return result;
        }

        public async Task<IEnumerable<CashRegister>> GetAllRegistersAsync()
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashRegister>()
                    .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();
                    
                var registers = response.Models;

                await ApplyOpenRegisterBalancesAsync(registers);
                await PopulateDriverNamesAsync(registers);
                return registers;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération des caisses");
                throw;
            }
        }

        private async Task ApplyOpenRegisterBalancesAsync(List<CashRegister> registers, bool forCurrentDriverOnly = false)
        {
            var openRegisters = registers.Where(r => !r.IsClosed && !string.IsNullOrWhiteSpace(r.Id)).ToList();
            if (openRegisters.Count == 0) return;

            var query = _supabaseService.Client.From<OpenRegisterBalance>().Select("register_id, expected_balance");
            if (forCurrentDriverOnly)
            {
                query = query.Filter("driver_id", Postgrest.Constants.Operator.Equals, CurrentUserId);
            }

            var openBalances = await query.Get();
            var openDict = (openBalances.Models ?? new List<OpenRegisterBalance>())
                .Where(o => !string.IsNullOrWhiteSpace(o.RegisterId))
                .ToDictionary(o => o.RegisterId!, StringComparer.OrdinalIgnoreCase);

            foreach (var reg in openRegisters)
            {
                if (reg.Id != null && openDict.TryGetValue(reg.Id, out var openBal))
                {
                    reg.CurrentBalance = Math.Round(openBal.ExpectedBalance, 2);
                }
                else if (forCurrentDriverOnly && string.Equals(reg.DriverId, CurrentUserId, StringComparison.OrdinalIgnoreCase))
                {
                    var balanceResp = await _supabaseService.Client.Rpc("get_user_cash_balance", new Dictionary<string, object> { { "arg_user_id", CurrentUserId } });
                    if (balanceResp?.Content != null &&
                        decimal.TryParse(balanceResp.Content.Trim('"'), NumberStyles.Any, CultureInfo.InvariantCulture, out var liveBal))
                    {
                        reg.CurrentBalance = Math.Round(liveBal, 2);
                    }
                }
            }
        }

        public async Task<List<ExpenseRegisterOptionDto>> GetOpenRegisterOptionsAsync()
        {
            var all = await GetAllRegistersAsync();
            var query = all
                .Where(r => !r.IsClosed && string.Equals(r.Status ?? "open", "open", StringComparison.OrdinalIgnoreCase));

            if (_supabaseService.IsDriver)
            {
                var myId = _supabaseService.Client.Auth.CurrentUser?.Id;
                query = query.Where(r =>
                    !string.IsNullOrWhiteSpace(myId) &&
                    string.Equals(r.DriverId, myId, StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase));
            }

            return query
                .OrderBy(r => string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase) ? 0 : 1)
                .ThenByDescending(r => r.Date)
                .Select(r =>
                {
                    var isAdmin = string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase);
                    var driverName = string.IsNullOrWhiteSpace(r.DriverName) ? (isAdmin ? "Administration" : "Livreur") : r.DriverName.Trim();
                    var shortLabel = isAdmin ? "Caisse Admin" : $"Caisse {driverName}";
                    return new ExpenseRegisterOptionDto
                    {
                        Id = Guid.TryParse(r.Id, out var g) ? g : null,
                        Type = r.Type ?? "driver",
                        DriverId = Guid.TryParse(r.DriverId, out var d) ? d : null,
                        DriverName = driverName,
                        Label = shortLabel,
                        ShortLabel = shortLabel,
                        CurrentBalance = Math.Round(r.CurrentBalance, 2),
                        IsClosed = r.IsClosed,
                        Date = r.Date
                    };
                })
                .Where(o => o.Id.HasValue)
                .ToList();
        }

        public async Task<CashRegister?> GetMyOpenRegisterAsync()
        {
            try
            {
                // Fetch the single shared permanent open Admin register without auto-creating it
                var response = await _supabaseService.Client
                    .From<CashRegister>()
                    .Where(x => x.Type == "admin")
                    .Where(x => x.IsClosed == false)
                    .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Ascending)
                    .Get();
                    
                var register = response.Models.FirstOrDefault();
                if (register != null)
                {
                    await PopulateDriverNamesAsync(new List<CashRegister> { register });
                    
                    var balanceResp = await _supabaseService.Client.Rpc("get_user_cash_balance", new Dictionary<string, object> { { "arg_user_id", CurrentUserId } });
                    if (balanceResp.Content != null && decimal.TryParse(balanceResp.Content.Trim('"'), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out decimal balance))
                    {
                        register.CurrentBalance = balance;
                    }
                }
                return register;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération de la caisse Admin");
                throw;
            }
        }

        public async Task<(bool Success, string Message)> InitializeAdminRegisterAsync()
        {
            try
            {
                var existing = await GetMyOpenRegisterAsync();
                if (existing != null)
                {
                    return (true, "Une caisse Admin permanente est déjà active.");
                }

                await _supabaseService.Client.Rpc("get_or_create_admin_register", new Dictionary<string, object>
                {
                    { "arg_admin_id", CurrentUserId }
                });
                return (true, "Caisse Admin permanente initialisée avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de l'initialisation de la caisse Admin");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> AdminCloseDriverRegisterAsync(string driverRegisterId, decimal actualClosingBalance, string discrepancyReason)
        {
            try
            {
                var adminRegister = await GetMyOpenRegisterAsync();
                if (adminRegister == null || string.IsNullOrEmpty(adminRegister.Id))
                    return (false, "Aucune caisse Admin ouverte trouvée. Veuillez initialiser la caisse Admin d'abord.");

                var parameters = new Dictionary<string, object>
                {
                    { "arg_source_register_id", driverRegisterId },
                    { "arg_target_register_id", adminRegister.Id },
                    { "arg_expected_balance", 0m }, // Server recomputes expected balance authoritatively
                    { "arg_actual_balance", Math.Round(actualClosingBalance, 2) },
                    { "arg_discrepancy_reason", discrepancyReason ?? string.Empty },
                    { "arg_source_title", "Remise Sortante (Clôture Exceptionnelle)" },
                    { "arg_target_title", "Remise Entrante (Clôture Exceptionnelle)" }
                };

                await _supabaseService.Client.Rpc("process_register_closure", parameters);
                return (true, "Caisse clôturée et solde transféré vers la caisse Admin.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la clôture exceptionnelle de caisse");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> ReopenDriverRegisterAsync(string driverRegisterId, string reason)
        {
            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "arg_register_id", driverRegisterId },
                    { "arg_reason", string.IsNullOrWhiteSpace(reason) ? "Réouverture par Admin" : reason }
                };

                await _supabaseService.Client.Rpc("reopen_cash_register", parameters);
                return (true, "Caisse réouverte avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la réouverture de la caisse");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<IEnumerable<CashTransaction>> GetRegisterTransactionsAsync(string registerId)
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashTransaction>()
                    .Where(x => x.RegisterId == registerId)
                    .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();

                var transactions = response.Models ?? new List<CashTransaction>();

                // Mark original entries that were reversed by a later reversal row
                var reversedIds = new HashSet<string>(
                    transactions
                        .Where(t => t.IsReversal && !string.IsNullOrEmpty(t.LinkedTransactionId))
                        .Select(t => t.LinkedTransactionId!),
                    StringComparer.OrdinalIgnoreCase);

                foreach (var tx in transactions)
                {
                    if (!string.IsNullOrEmpty(tx.Id) && reversedIds.Contains(tx.Id))
                    {
                        tx.IsReversedByLaterEntry = true;
                    }
                }

                await PopulateTransferCounterpartiesAsync(transactions);
                return transactions;
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la récupération des transactions de caisse");
                throw;
            }
        }

        public async Task<List<CashRegisterAuditLog>> GetRegisterAuditLogsAsync(string registerId)
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CashRegisterAuditLog>()
                    .Where(x => x.CashRegisterId == registerId)
                    .Order(x => x.PerformedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();

                var logs = response.Models ?? new List<CashRegisterAuditLog>();
                if (logs.Count == 0) return logs;

                var names = await FetchProfileNamesByIdsAsync(logs.Select(l => l.PerformedBy));
                foreach (var log in logs)
                {
                    if (!string.IsNullOrEmpty(log.PerformedBy) && names.TryGetValue(log.PerformedBy, out var actorName))
                    {
                        log.PerformedByName = actorName;
                    }
                }

                return logs;
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Impossible de charger le journal d'audit pour la caisse {RegisterId}", registerId);
                return new List<CashRegisterAuditLog>();
            }
        }

        private async Task PopulateTransferCounterpartiesAsync(List<CashTransaction> transactions)
        {
            var linkedIds = transactions
                .Where(t => t.IsTransfer && !string.IsNullOrEmpty(t.LinkedTransactionId))
                .Select(t => (object)t.LinkedTransactionId!)
                .Distinct()
                .ToList();

            if (linkedIds.Count == 0) return;

            try
            {
                var linkedTxResp = await _supabaseService.Client
                    .From<CashTransaction>()
                    .Select("id, register_id")
                    .Filter("id", Postgrest.Constants.Operator.In, linkedIds)
                    .Get();

                var linkedTxMap = (linkedTxResp.Models ?? new List<CashTransaction>())
                    .Where(t => !string.IsNullOrEmpty(t.Id) && !string.IsNullOrEmpty(t.RegisterId))
                    .ToDictionary(t => t.Id!, t => t.RegisterId!);

                var targetRegisterIds = linkedTxMap.Values
                    .Select(id => (object)id)
                    .Distinct()
                    .ToList();

                if (targetRegisterIds.Count == 0) return;

                var regResp = await _supabaseService.Client
                    .From<CashRegister>()
                    .Select("id, driver_id, type")
                    .Filter("id", Postgrest.Constants.Operator.In, targetRegisterIds)
                    .Get();

                var regs = (regResp.Models ?? new List<CashRegister>())
                    .Where(r => !string.IsNullOrEmpty(r.Id))
                    .ToDictionary(r => r.Id!, r => r);

                var profileNames = await FetchProfileNamesByIdsAsync(regs.Values.Select(r => r.DriverId));

                foreach (var tx in transactions)
                {
                    if (string.IsNullOrEmpty(tx.LinkedTransactionId) ||
                        !linkedTxMap.TryGetValue(tx.LinkedTransactionId, out var targetRegId) ||
                        !regs.TryGetValue(targetRegId, out var targetReg))
                    {
                        continue;
                    }

                    var ownerName = !string.IsNullOrEmpty(targetReg.DriverId) &&
                                    profileNames.TryGetValue(targetReg.DriverId, out var resolved)
                        ? resolved
                        : "Inconnu";

                    tx.CounterpartyName = targetReg.IsAdminRegister
                        ? $"Caisse Admin ({ownerName})"
                        : ownerName;
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Erreur lors de la résolution des contreparties de transfert");
            }
        }

        private async Task PopulateDriverNamesAsync(IEnumerable<CashRegister> registers)
        {
            if (registers == null || !registers.Any()) return;

            try
            {
                var names = await FetchProfileNamesByIdsAsync(registers.Select(r => r.DriverId));
                foreach (var register in registers)
                {
                    if (!string.IsNullOrEmpty(register.DriverId))
                    {
                        register.DriverName = names.TryGetValue(register.DriverId, out var name)
                            ? name
                            : "Inconnu";
                    }
                }
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors du mapping des noms de caissiers");
            }
        }

        private async Task<Dictionary<string, string>> FetchProfileNamesByIdsAsync(IEnumerable<string?> userIds)
        {
            var distinctIds = userIds
                .Where(id => !string.IsNullOrWhiteSpace(id))
                .Select(id => (object)id!)
                .Distinct()
                .ToList();

            if (distinctIds.Count == 0)
                return new Dictionary<string, string>();

            var profilesResponse = await _supabaseService.Client
                .From<Profile>()
                .Select("id, name")
                .Filter("id", Postgrest.Constants.Operator.In, distinctIds)
                .Get();

            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var p in profilesResponse.Models ?? new List<Profile>())
            {
                if (!string.IsNullOrEmpty(p.Id))
                {
                    dict[p.Id] = string.IsNullOrWhiteSpace(p.Name) ? "Inconnu" : p.Name;
                }
            }
            return dict;
        }

        public async Task<DriverWorkspaceDashboardData> GetDriverDashboardWorkspaceAsync(DateTime? asOfDate = null)
        {
            var parameters = new Dictionary<string, object?>
            {
                { "p_as_of_date", asOfDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) }
            };

            var resp = await _supabaseService.Client.Rpc("get_driver_dashboard_workspace", parameters);
            var data = new DriverWorkspaceDashboardData();
            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return data;

            var root = JObject.Parse(resp.Content);
            data.AsOfDate = root.Value<string>("as_of_date") ?? string.Empty;

            if (root["kpi_progress"] is JObject kpiObj)
            {
                var kpi = new DriverKpiProgressData
                {
                    HasAnyTarget = kpiObj.Value<bool?>("has_any_target") ?? false,
                    HasActiveMonthTarget = kpiObj.Value<bool?>("has_active_month_target") ?? false,
                    DaysInMonth = kpiObj.Value<int?>("days_in_month") ?? 30,
                    DaysElapsed = kpiObj.Value<int?>("days_elapsed") ?? 1,
                    DaysRemaining = kpiObj.Value<int?>("days_remaining") ?? 0
                };

                if (kpiObj["revenue"] is JObject rev)
                {
                    kpi.TodayRevenueActual = rev.Value<decimal?>("today_actual") ?? 0m;
                    kpi.TodayRevenueTarget = rev.Value<decimal?>("today_target") ?? 0m;
                    kpi.MonthRevenueActual = rev.Value<decimal?>("month_actual") ?? 0m;
                    kpi.MonthRevenueTarget = rev.Value<decimal?>("month_target") ?? 0m;
                }

                if (kpiObj["collections"] is JObject col)
                {
                    kpi.TodayCollectionsActual = col.Value<decimal?>("today_actual") ?? 0m;
                    kpi.TodayCollectionsTarget = col.Value<decimal?>("today_target") ?? 0m;
                    kpi.MonthCollectionsActual = col.Value<decimal?>("month_actual") ?? 0m;
                    kpi.MonthCollectionsTarget = col.Value<decimal?>("month_target") ?? 0m;
                }

                if (kpiObj["active_exception"] is JObject exObj)
                {
                    kpi.ActiveException = new DriverKpiExceptionData
                    {
                        MetricType = exObj.Value<string>("metric_type") ?? "Revenue",
                        StartDate = exObj.Value<string>("start_date") ?? string.Empty,
                        EndDate = exObj.Value<string>("end_date") ?? string.Empty,
                        TargetValue = exObj.Value<decimal?>("target_value") ?? 0m,
                        ActualValue = exObj.Value<decimal?>("actual_value") ?? 0m,
                        DurationDays = exObj.Value<int?>("duration_days") ?? 0
                    };
                }

                if (kpiObj["monthly_breakdown"] is JArray mbArr)
                {
                    foreach (var row in mbArr.OfType<JObject>())
                    {
                        kpi.MonthlyBreakdown.Add(new DriverKpiMonthBreakdown
                        {
                            MonthNum = row.Value<int?>("month_num") ?? 0,
                            RevenueActual = row.Value<decimal?>("revenue_actual") ?? 0m,
                            RevenueTarget = row.Value<decimal?>("revenue_target") ?? 0m,
                            CollectionsActual = row.Value<decimal?>("collections_actual") ?? 0m,
                            CollectionsTarget = row.Value<decimal?>("collections_target") ?? 0m
                        });
                    }
                }

                data.KpiProgress = kpi;
            }

            if (root["cash_register"] is JObject crObj)
            {
                data.CashRegister = new DriverCashRegisterSummary
                {
                    Id = crObj.Value<string>("id") ?? string.Empty,
                    OpeningBalance = crObj.Value<decimal?>("opening_balance") ?? 0m,
                    CurrentBalance = crObj.Value<decimal?>("current_balance") ?? 0m,
                    InflowsTotal = crObj.Value<decimal?>("inflows_total") ?? 0m,
                    OutflowsTotal = crObj.Value<decimal?>("outflows_total") ?? 0m,
                    Date = crObj.Value<string>("date") ?? string.Empty,
                    IsClosed = crObj.Value<bool?>("is_closed") ?? false
                };
            }

            if (root["stats"] is JObject stObj)
            {
                data.Stats = new DriverWorkspaceStats
                {
                    TodaySalesAmount = stObj.Value<decimal?>("today_sales_amount") ?? 0m,
                    TodaySalesCount = stObj.Value<int?>("today_sales_count") ?? 0,
                    TodayReturnsAmount = stObj.Value<decimal?>("today_returns_amount") ?? 0m,
                    TodayCollected = stObj.Value<decimal?>("today_collected") ?? 0m,
                    WeekSalesAmount = stObj.Value<decimal?>("week_sales_amount") ?? 0m,
                    WeekSalesCount = stObj.Value<int?>("week_sales_count") ?? 0,
                    MonthSalesAmount = stObj.Value<decimal?>("month_sales_amount") ?? 0m,
                    MonthSalesCount = stObj.Value<int?>("month_sales_count") ?? 0
                };
            }

            if (root["assigned_orders"] is JArray ordArr)
            {
                foreach (var o in ordArr.OfType<JObject>())
                {
                    data.AssignedOrders.Add(new DriverAssignedOrderItem
                    {
                        Id = o.Value<string>("id") ?? string.Empty,
                        DocRef = o.Value<string>("doc_ref") ?? string.Empty,
                        CustomerName = o.Value<string>("customer_name") ?? "Client",
                        CustomerPhone = o.Value<string>("customer_phone") ?? string.Empty,
                        CustomerAddress = o.Value<string>("customer_address") ?? string.Empty,
                        Status = o.Value<string>("status") ?? string.Empty,
                        TotalAmount = o.Value<decimal?>("total_amount") ?? 0m,
                        PaidAmount = o.Value<decimal?>("paid_amount") ?? 0m,
                        ItemsCount = o.Value<int?>("items_count") ?? 0,
                        IsAssignedToMe = o.Value<bool?>("is_assigned_to_me") ?? false,
                        CreatedAt = o.Value<DateTime?>("created_at") ?? DateTime.UtcNow
                    });
                }
            }

            if (root["today_transactions"] is JArray txArr)
            {
                foreach (var t in txArr.OfType<JObject>())
                {
                    data.TodayTransactions.Add(new DriverTodayTransactionItem
                    {
                        Id = t.Value<string>("id") ?? string.Empty,
                        Category = t.Value<string>("category") ?? string.Empty,
                        DocRef = t.Value<string>("doc_ref") ?? string.Empty,
                        PartyName = t.Value<string>("party_name") ?? "Tiers",
                        TotalAmount = t.Value<decimal?>("total_amount") ?? 0m,
                        AmountPaid = t.Value<decimal?>("amount_paid") ?? 0m,
                        RemainingAmount = t.Value<decimal?>("remaining_amount") ?? 0m,
                        PaymentMethod = t.Value<string>("payment_method"),
                        CreatedAt = t.Value<DateTime?>("created_at") ?? DateTime.UtcNow
                    });
                }
            }

            if (root["today_reminders"] is JArray remArr)
            {
                foreach (var r in remArr.OfType<JObject>())
                {
                    data.TodayReminders.Add(new DriverDueReminderItem
                    {
                        Id = r.Value<string>("id") ?? string.Empty,
                        CustomerId = r.Value<string>("customer_id") ?? string.Empty,
                        CustomerName = r.Value<string>("customer_name") ?? "Client",
                        CustomerPhone = r.Value<string>("customer_phone") ?? string.Empty,
                        CustomerDebt = r.Value<decimal?>("customer_debt") ?? 0m,
                        Amount = r.Value<decimal?>("amount") ?? 0m,
                        DueDate = r.Value<string>("due_date") ?? string.Empty,
                        Notes = r.Value<string>("notes")
                    });
                }
            }

            return data;
        }

        public async Task<List<CashRegister>> GetDriverRegistersAsync()
        {
            var response = await _supabaseService.Client
                .From<CashRegister>()
                .Where(x => x.DriverId == CurrentUserId)
                .Order(x => x.CreatedAt, Postgrest.Constants.Ordering.Descending)
                .Get();

            var registers = response.Models ?? new List<CashRegister>();
            await ApplyOpenRegisterBalancesAsync(registers, forCurrentDriverOnly: true);
            await PopulateDriverNamesAsync(registers);
            return registers;
        }

        public async Task<(bool Success, string Message)> OpenDriverRegisterAsync()
        {
            try
            {
                var existing = (await GetDriverRegistersAsync()).FirstOrDefault(r => !r.IsClosed);
                if (existing != null)
                    return (true, "Votre caisse est déjà ouverte.");

                await _supabaseService.Client.Rpc("create_cash_register", new Dictionary<string, object>
                {
                    { "arg_driver_id", CurrentUserId }
                });

                var after = (await GetDriverRegistersAsync()).FirstOrDefault(r => !r.IsClosed);
                if (after == null)
                {
                    return (false, "Votre caisse a déjà été clôturée pour aujourd'hui. Seul un administrateur peut la réouvrir.");
                }

                return (true, "Votre caisse a été ouverte avec succès.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur ouverture caisse livreur");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<List<TransferTargetRegisterOption>> GetTransferTargetRegistersAsync()
        {
            var resp = await _supabaseService.Client.Rpc("get_transfer_target_registers", null);
            var list = new List<TransferTargetRegisterOption>();
            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return list;

            var arr = JArray.Parse(resp.Content);
            var seenDrivers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var row in arr.OfType<JObject>())
            {
                var regId = row.Value<string>("register_id") ?? string.Empty;
                var driverId = row.Value<string>("driver_id") ?? string.Empty;
                if (string.IsNullOrEmpty(regId) || !seenDrivers.Add(driverId))
                    continue;

                list.Add(new TransferTargetRegisterOption
                {
                    RegisterId = regId,
                    DriverId = driverId,
                    DriverName = row.Value<string>("driver_name") ?? "Système",
                    DriverRole = row.Value<string>("driver_role") ?? "driver",
                    RegisterDate = row.Value<string>("register_date") ?? string.Empty
                });
            }

            return list
                .OrderBy(t => string.Equals(t.DriverRole, "admin", StringComparison.OrdinalIgnoreCase) ? 0 : 1)
                .ThenBy(t => t.DriverName)
                .ToList();
        }

        public async Task<(bool Success, string Message)> TransferDriverCashAsync(
            string sourceRegisterId,
            TransferTargetRegisterOption target,
            decimal amount,
            string? description = null)
        {
            try
            {
                if (amount <= 0)
                    return (false, "Le montant du transfert doit être supérieur à zéro.");

                var me = _supabaseService.GetCurrentUserDisplayName();
                var noteSuffix = string.IsNullOrWhiteSpace(description) ? string.Empty : $" — {description.Trim()}";
                var parameters = new Dictionary<string, object>
                {
                    { "arg_source_register_id", sourceRegisterId },
                    { "arg_target_register_id", target.RegisterId },
                    { "arg_amount", Math.Round(amount, 2) },
                    { "arg_source_title", $"Remise vers {target.DriverName}{noteSuffix}" },
                    { "arg_target_title", $"Remise reçue de {me}{noteSuffix}" }
                };

                await _supabaseService.Client.Rpc("process_cash_transfer", parameters);
                return (true, $"Transfert de {amount:N2} DA vers {target.DriverName} effectué.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors du transfert de caisse vendeur");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> CloseDriverRegisterAsync(
            string sourceRegisterId,
            TransferTargetRegisterOption target,
            decimal actualClosingBalance,
            string discrepancyReason)
        {
            try
            {
                var me = _supabaseService.GetCurrentUserDisplayName();
                var roundedBalance = Math.Round(actualClosingBalance, 2);

                if (_supabaseService.IsAdmin)
                {
                    var parameters = new Dictionary<string, object>
                    {
                        { "arg_source_register_id", sourceRegisterId },
                        { "arg_target_register_id", target.RegisterId },
                        { "arg_expected_balance", 0m },
                        { "arg_actual_balance", roundedBalance },
                        { "arg_discrepancy_reason", discrepancyReason ?? string.Empty },
                        { "arg_source_title", $"Clôture & Remise vers {target.DriverName}" },
                        { "arg_target_title", $"Remise clôture caisse ({me})" }
                    };

                    await _supabaseService.Client.Rpc("process_register_closure", parameters);
                    return (true, $"Caisse clôturée ({roundedBalance:N2} DA remis à {target.DriverName}).");
                }

                var strictParams = new Dictionary<string, object>
                {
                    { "arg_register_id", sourceRegisterId },
                    { "arg_counted_amount", roundedBalance }
                };

                await _supabaseService.Client.Rpc("close_driver_register_strict", strictParams);
                return (true, $"Caisse clôturée ({roundedBalance:N2} DA remis vers la Caisse Admin).");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de la clôture de caisse vendeur");
                return (false, $"Erreur : {ex.Message}");
            }
        }

        public async Task<(bool Success, string Message)> AddManualCashEntryAsync(
            string registerId,
            decimal amount,
            bool isInflow,
            string title,
            string category)
        {
            try
            {
                var cleanAmount = Math.Round(amount, 2);
                if (cleanAmount <= 0m)
                    return (false, "Le montant doit être supérieur à zéro.");

                var parameters = new Dictionary<string, object>
                {
                    { "arg_register_id", registerId },
                    { "arg_amount", cleanAmount },
                    { "arg_is_inflow", isInflow },
                    { "arg_title", string.IsNullOrWhiteSpace(title) ? "Opération manuelle de caisse" : title.Trim() },
                    { "arg_category", string.IsNullOrWhiteSpace(category) ? (isInflow ? "money income" : "expense") : category.Trim() }
                };

                await _supabaseService.Client.Rpc("add_cash_transaction", parameters);
                return (true, $"Opération {(isInflow ? "d'entrée" : "de sortie")} de {cleanAmount:N2} DA enregistrée.");
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erreur lors de l'opération manuelle de caisse");
                return (false, $"Erreur : {ex.Message}");
            }
        }
    }
}
