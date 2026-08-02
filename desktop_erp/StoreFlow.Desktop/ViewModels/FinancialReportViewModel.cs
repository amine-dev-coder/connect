using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Services;
using System;
using System.Collections.Generic;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class FinancialReportViewModel : ObservableObject
    {
        private readonly SupabaseService _supabaseService;

        public FinancialReportViewModel(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
            
            // Default to current month
            var now = DateTime.Today;
            StartDate = new DateTime(now.Year, now.Month, 1);
            EndDate = StartDate.AddMonths(1).AddDays(-1);
        }

        [ObservableProperty]
        private DateTime _startDate;

        [ObservableProperty]
        private DateTime _endDate;

        [ObservableProperty]
        private bool _isLoading;

        // --- REVENUE ---
        [ObservableProperty] private decimal _grossSales;
        [ObservableProperty] private decimal _salesReturns;
        [ObservableProperty] private decimal _netSales;
        [ObservableProperty] private decimal _customerReturnFees;
        [ObservableProperty] private decimal _inventoryGains;
        [ObservableProperty] private decimal _registerSurpluses;
        [ObservableProperty] private decimal _otherIncome;
        [ObservableProperty] private decimal _totalRevenue;

        // --- COGS ---
        [ObservableProperty] private decimal _grossCogs;
        [ObservableProperty] private decimal _returnsCogs;
        [ObservableProperty] private decimal _netCogs;

        // --- EXPENSES ---
        [ObservableProperty] private decimal _inventoryLosses;
        [ObservableProperty] private decimal _registerShortages;
        [ObservableProperty] private decimal _supplierReturnVariances;
        [ObservableProperty] private decimal _operatingExpenses;
        [ObservableProperty] private decimal _totalExpenses;

        // --- SUMMARY ---
        [ObservableProperty] private decimal _grossProfit;
        [ObservableProperty] private decimal _netProfit;

        public async Task InitializeAsync()
        {
            await LoadReportAsync();
        }

        [RelayCommand]
        public async Task LoadReportAsync()
        {
            if (_supabaseService.Client == null) return;
            IsLoading = true;

            try
            {
                var parameters = new Dictionary<string, object>
                {
                    { "p_start_date", StartDate.ToString("yyyy-MM-dd") },
                    { "p_end_date", EndDate.ToString("yyyy-MM-dd") }
                };

                var response = await _supabaseService.Client.Rpc("get_comprehensive_financial_report", parameters);
                
                if (response.Content != null)
                {
                    var doc = JsonDocument.Parse(response.Content);
                    var root = doc.RootElement;

                    if (root.TryGetProperty("revenue", out var rev))
                    {
                        GrossSales = GetDecimal(rev, "gross_sales");
                        SalesReturns = GetDecimal(rev, "sales_returns");
                        NetSales = GetDecimal(rev, "net_sales");
                        CustomerReturnFees = GetDecimal(rev, "customer_return_fees");
                        InventoryGains = GetDecimal(rev, "inventory_gains");
                        RegisterSurpluses = GetDecimal(rev, "register_surpluses");
                        OtherIncome = GetDecimal(rev, "other_income");
                        TotalRevenue = GetDecimal(rev, "total_revenue");
                    }

                    if (root.TryGetProperty("cogs", out var cogs))
                    {
                        GrossCogs = GetDecimal(cogs, "gross_cogs");
                        ReturnsCogs = GetDecimal(cogs, "returns_cogs");
                        NetCogs = GetDecimal(cogs, "net_cogs");
                    }

                    if (root.TryGetProperty("expenses", out var exp))
                    {
                        InventoryLosses = GetDecimal(exp, "inventory_losses");
                        RegisterShortages = GetDecimal(exp, "register_shortages");
                        SupplierReturnVariances = GetDecimal(exp, "supplier_return_variances");
                        OperatingExpenses = GetDecimal(exp, "operating_expenses");
                        TotalExpenses = GetDecimal(exp, "total_expenses");
                    }

                    if (root.TryGetProperty("summary", out var sum))
                    {
                        GrossProfit = GetDecimal(sum, "gross_profit");
                        NetProfit = GetDecimal(sum, "net_profit");
                    }
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors du chargement du rapport financier: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        private decimal GetDecimal(JsonElement element, string propName)
        {
            if (element.TryGetProperty(propName, out var prop))
            {
                if (prop.ValueKind == JsonValueKind.Number && prop.TryGetDecimal(out decimal val))
                    return val;
            }
            return 0m;
        }
    }
}
