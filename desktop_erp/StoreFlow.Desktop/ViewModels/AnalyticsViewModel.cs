using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using LiveCharts;
using LiveCharts.Wpf;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class AnalyticsViewModel : ObservableObject
    {
        private readonly SupabaseService _supabaseService;
        private readonly IExpenseService _expenseService;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _activeTab = "Sales"; 

        [ObservableProperty]
        private string _activeSubTab = "CustomerDebts";

        // Global Filters
        [ObservableProperty]
        private DateTime _startDate = DateTime.Now.AddDays(-30);
        [ObservableProperty]
        private DateTime _endDate = DateTime.Now;
        [ObservableProperty]
        private string _selectedInterval = "day";

        public ObservableCollection<string> AvailableIntervals { get; } = new() { "day", "week", "month", "year" };

        // TAB 1: Sales
        [ObservableProperty] private SeriesCollection _salesLineSeries = new();
        [ObservableProperty] private string[] _salesLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _salesDonutSeries = new();
        private bool _salesLoaded;

        // TAB 2: Purchases
        [ObservableProperty] private SeriesCollection _purchasesLineSeries = new();
        [ObservableProperty] private string[] _purchasesLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _purchasesDonutSuppliers = new();
        private bool _purchasesLoaded;

        // TAB 2b: Expenses
        [ObservableProperty] private SeriesCollection _expensesLineSeries = new();
        [ObservableProperty] private string[] _expensesLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _expensesDonutSeries = new();
        [ObservableProperty] private ObservableCollection<ExpenseDetail> _topExpenses = new();
        private bool _expensesLoaded;

        // TAB 3: Stock
        [ObservableProperty] private SeriesCollection _stockLineSeries = new();
        [ObservableProperty] private string[] _stockLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _stockDonutSeries = new();
        private bool _stockLoaded;

        // TAB 4: Liquidity
        [ObservableProperty] private SeriesCollection _liquidityLineSeries = new();
        [ObservableProperty] private string[] _liquidityLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _liquidityDonutSeries = new();
        private bool _liquidityLoaded;

        // TAB 5: Debts (Customer)
        [ObservableProperty] private SeriesCollection _customerDebtsLineSeries = new();
        [ObservableProperty] private string[] _customerDebtsLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _customerDebtsDonutSeries = new();
        
        // TAB 5: Debts (Supplier)
        [ObservableProperty] private SeriesCollection _supplierDebtsLineSeries = new();
        [ObservableProperty] private string[] _supplierDebtsLabels = Array.Empty<string>();
        [ObservableProperty] private SeriesCollection _supplierDebtsDonutSeries = new();
        private bool _debtsLoaded;

        public Func<double, string> YFormatter { get; }
        public Func<ChartPoint, string> DonutFormatter { get; }

        public AnalyticsViewModel(SupabaseService supabaseService, IExpenseService expenseService)
        {
            _supabaseService = supabaseService;
            _expenseService = expenseService;
            YFormatter = value => value.ToString("N0") + " DA";
            DonutFormatter = point => point.Participation >= 0.05 ? $"{point.Y:N0} DA" : "";

            _ = LoadActiveTabAsync();
        }

        partial void OnActiveTabChanged(string value) => _ = LoadActiveTabAsync();
        partial void OnStartDateChanged(DateTime value) => InvalidateAllCachesAndReload();
        partial void OnEndDateChanged(DateTime value) => InvalidateAllCachesAndReload();
        partial void OnSelectedIntervalChanged(string value) => InvalidateAllCachesAndReload();

        private void InvalidateAllCachesAndReload()
        {
            _salesLoaded = false;
            _purchasesLoaded = false;
            _expensesLoaded = false;
            _stockLoaded = false;
            _liquidityLoaded = false;
            _debtsLoaded = false;
            _ = LoadActiveTabAsync();
        }

        [RelayCommand]
        private void SelectTab(string tab)
        {
            ActiveTab = tab;
        }

        [RelayCommand]
        private void SelectSubTab(string subTab)
        {
            ActiveSubTab = subTab;
        }

        private async Task LoadActiveTabAsync()
        {
            if (IsLoading) return;
            IsLoading = true;

            try
            {
                switch (ActiveTab)
                {
                    case "Sales":
                        if (!_salesLoaded) await LoadSalesAsync();
                        break;
                    case "Purchases":
                        if (!_purchasesLoaded) await LoadPurchasesAsync();
                        break;
                    case "Expenses":
                        if (!_expensesLoaded) await LoadExpensesAsync();
                        break;
                    case "Stock":
                        if (!_stockLoaded) await LoadStockAsync();
                        break;
                    case "Liquidity":
                        if (!_liquidityLoaded) await LoadLiquidityAsync();
                        break;
                    case "Debts":
                        if (!_debtsLoaded) await LoadDebtsAsync();
                        break;
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error loading {ActiveTab}: {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        private Dictionary<string, object> GetBaseParams()
        {
            return new Dictionary<string, object>
            {
                { "p_start_date", StartDate.ToString("yyyy-MM-dd") },
                { "p_end_date", EndDate.ToString("yyyy-MM-dd") },
                { "p_interval", SelectedInterval }
            };
        }

        private async Task LoadSalesAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_analytics_sales", GetBaseParams());
            if (response.Content != null)
            {
                var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                
                var (series, labels) = BuildLineSeries(root.GetProperty("line_chart"), SelectedInterval, StartDate, EndDate, "revenue", "profit", "Revenus", "Bénéfice Net", "#8B5CF6", "#10B981");
                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    SalesLineSeries = series;
                    SalesLabels = labels;
                    SalesDonutSeries = BuildDonutSeries(root.GetProperty("donut_chart"), "revenue");
                    _salesLoaded = true;
                });
            }
        }

        private async Task LoadPurchasesAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_analytics_purchases", GetBaseParams());
            if (response.Content != null)
            {
                var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                
                var (series, labels) = BuildLineSeries(root.GetProperty("line_chart"), SelectedInterval, StartDate, EndDate, "purchase_cost", null, "Achats", null, "#3B82F6", null);
                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    PurchasesLineSeries = series;
                    PurchasesLabels = labels;
                    PurchasesDonutSuppliers = BuildDonutSeries(root.GetProperty("donut_suppliers"), "cost");
                    _purchasesLoaded = true;
                });
            }
        }

        private async Task LoadExpensesAsync()
        {
            try
            {
                var rawExpenses = await _expenseService.GetExpensesAsync(null, StartDate, EndDate);

                // Group by interval for the line chart
                var labelsList = new List<string>();
                var expensesValues = new ChartValues<decimal>();
                DateTime currentDate = StartDate.Date;
                DateTime endDateDate = EndDate.Date;

                while (currentDate <= endDateDate)
                {
                    decimal dayTotal = 0;
                    DateTime nextDate = currentDate;

                    if (SelectedInterval == "day")
                    {
                        dayTotal = rawExpenses.Where(e => e.Timestamp.Date == currentDate).Sum(e => e.Amount);
                        labelsList.Add(currentDate.ToString("dd MMM"));
                        nextDate = currentDate.AddDays(1);
                    }
                    else if (SelectedInterval == "week")
                    {
                        var weekEnd = currentDate.AddDays(7);
                        if (weekEnd > endDateDate) weekEnd = endDateDate.AddDays(1);
                        dayTotal = rawExpenses.Where(e => e.Timestamp.Date >= currentDate && e.Timestamp.Date < weekEnd).Sum(e => e.Amount);
                        labelsList.Add($"{currentDate:dd MMM} - {weekEnd.AddDays(-1):dd MMM}");
                        nextDate = weekEnd;
                    }
                    else if (SelectedInterval == "month")
                    {
                        dayTotal = rawExpenses.Where(e => e.Timestamp.Year == currentDate.Year && e.Timestamp.Month == currentDate.Month).Sum(e => e.Amount);
                        labelsList.Add(currentDate.ToString("MMM yyyy"));
                        nextDate = currentDate.AddMonths(1);
                        nextDate = new DateTime(nextDate.Year, nextDate.Month, 1);
                    }
                    else if (SelectedInterval == "year")
                    {
                        dayTotal = rawExpenses.Where(e => e.Timestamp.Year == currentDate.Year).Sum(e => e.Amount);
                        labelsList.Add(currentDate.ToString("yyyy"));
                        nextDate = currentDate.AddYears(1);
                        nextDate = new DateTime(nextDate.Year, 1, 1);
                    }

                    expensesValues.Add(dayTotal);
                    currentDate = nextDate;
                }

                var lineSeries = new SeriesCollection
                {
                    new LineSeries
                    {
                        Title = "Dépenses",
                        Values = expensesValues,
                        Stroke = new System.Windows.Media.SolidColorBrush((System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString("#EF4444")),
                        Fill = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(50, 239, 68, 68)),
                        PointGeometrySize = 10,
                        LineSmoothness = 0.5
                    }
                };

                // Group by category for Donut chart
                var categoryGroups = rawExpenses
                    .Where(e => e.Amount > 0)
                    .GroupBy(e => string.IsNullOrEmpty(e.ExpenseCategoryName) ? "Divers" : e.ExpenseCategoryName)
                    .Select(g => new { Category = g.Key, Total = g.Sum(e => e.Amount) })
                    .OrderByDescending(x => x.Total)
                    .Take(10)
                    .ToList();

                var donutSeries = new SeriesCollection();
                foreach (var cat in categoryGroups)
                {
                    donutSeries.Add(new PieSeries
                    {
                        Title = cat.Category,
                        Values = new ChartValues<decimal> { cat.Total },
                        DataLabels = true,
                        LabelPoint = DonutFormatter
                    });
                }

                var topExpenseItems = new ObservableCollection<ExpenseDetail>(
                    rawExpenses.OrderByDescending(e => e.Amount).Take(15)
                );

                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    ExpensesLineSeries = lineSeries;
                    ExpensesLabels = labelsList.ToArray();
                    ExpensesDonutSeries = donutSeries;
                    TopExpenses = topExpenseItems;
                    _expensesLoaded = true;
                });
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error in LoadExpensesAsync: {ex.Message}");
            }
        }

        private async Task LoadStockAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_analytics_inventory", GetBaseParams());
            if (response.Content != null)
            {
                var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                
                var (series, labels) = BuildLineSeries(root.GetProperty("line_chart"), SelectedInterval, StartDate, EndDate, "stock_value", null, "Valeur du Stock", null, "#F59E0B", null);
                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    StockLineSeries = series;
                    StockLabels = labels;
                    StockDonutSeries = BuildDonutSeries(root.GetProperty("donut_chart"), "stock_value");
                    _stockLoaded = true;
                });
            }
        }

        private async Task LoadLiquidityAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_analytics_liquidity", GetBaseParams());
            if (response.Content != null)
            {
                var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                
                var (series, labels) = BuildLineSeries(root.GetProperty("line_chart"), SelectedInterval, StartDate, EndDate, "balance", null, "Liquidité Totale", null, "#10B981", null);
                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    LiquidityLineSeries = series;
                    LiquidityLabels = labels;
                    LiquidityDonutSeries = BuildDonutSeries(root.GetProperty("donut_chart"), "balance");
                    _liquidityLoaded = true;
                });
            }
        }

        private async Task LoadDebtsAsync()
        {
            var response = await _supabaseService.Client.Rpc("get_analytics_debts", GetBaseParams());
            if (response.Content != null)
            {
                var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                var root = doc.RootElement;
                
                var (cSeries, cLabels) = BuildLineSeries(root.GetProperty("customer_line_chart"), SelectedInterval, StartDate, EndDate, "debt_value", null, "Créances Clients", null, "#3B82F6", null);
                var (sSeries, sLabels) = BuildLineSeries(root.GetProperty("supplier_line_chart"), SelectedInterval, StartDate, EndDate, "debt_value", null, "Dettes Fournisseurs", null, "#EF4444", null);

                System.Windows.Application.Current.Dispatcher.Invoke(() => {
                    CustomerDebtsLineSeries = cSeries;
                    CustomerDebtsLabels = cLabels;
                    CustomerDebtsDonutSeries = BuildDonutSeries(root.GetProperty("customer_donut_chart"), "debt_value");

                    SupplierDebtsLineSeries = sSeries;
                    SupplierDebtsLabels = sLabels;
                    SupplierDebtsDonutSeries = BuildDonutSeries(root.GetProperty("supplier_donut_chart"), "debt_value");
                    _debtsLoaded = true;
                });
            }
        }

        private (SeriesCollection series, string[] labels) BuildLineSeries(System.Text.Json.JsonElement lineChart, string interval, DateTime sDate, DateTime eDate, string valueProp1, string valueProp2, string seriesTitle1, string seriesTitle2, string color1, string color2)
        {
            var values1 = new ChartValues<decimal>();
            var values2 = new ChartValues<decimal>();
            var labelsList = new List<string>();

            if (lineChart.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                var elements = lineChart.EnumerateArray().ToList();
                DateTime currentDate = sDate.Date;
                DateTime endDateDate = eDate.Date;

                int elIndex = 0;
                while (currentDate <= endDateDate)
                {
                    decimal val1 = 0;
                    decimal val2 = 0;

                    if (elIndex < elements.Count)
                    {
                        var el = elements[elIndex];
                        if (el.TryGetProperty("date", out var dateProp) && DateTime.TryParse(dateProp.GetString(), out var elDate))
                        {
                            if (elDate.Date <= currentDate)
                            {
                                if (el.TryGetProperty(valueProp1, out var p1) && p1.ValueKind == System.Text.Json.JsonValueKind.Number)
                                    val1 = p1.GetDecimal();
                                
                                if (!string.IsNullOrEmpty(valueProp2) && el.TryGetProperty(valueProp2, out var p2) && p2.ValueKind == System.Text.Json.JsonValueKind.Number)
                                    val2 = p2.GetDecimal();
                                
                                elIndex++;
                            }
                        }
                    }

                    string label = interval switch
                    {
                        "year" => currentDate.ToString("yyyy"),
                        "month" => currentDate.ToString("MMM yy"),
                        "week" => currentDate.ToString("dd MMM"),
                        _ => currentDate.ToString("dd/MM")
                    };

                    labelsList.Add(label);
                    values1.Add(val1);
                    if (!string.IsNullOrEmpty(valueProp2)) values2.Add(val2);

                    currentDate = interval switch
                    {
                        "year" => currentDate.AddYears(1),
                        "month" => currentDate.AddMonths(1),
                        "week" => currentDate.AddDays(7),
                        _ => currentDate.AddDays(1)
                    };
                }
            }

            var seriesCollection = new SeriesCollection();
            
            var col1 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color1);
            seriesCollection.Add(new LineSeries
            {
                Title = seriesTitle1,
                Values = values1,
                Stroke = new System.Windows.Media.SolidColorBrush(col1),
                Fill = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(50, col1.R, col1.G, col1.B)),
                PointGeometrySize = 8
            });

            if (!string.IsNullOrEmpty(valueProp2))
            {
                var col2 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color2);
                seriesCollection.Add(new LineSeries
                {
                    Title = seriesTitle2,
                    Values = values2,
                    Stroke = new System.Windows.Media.SolidColorBrush(col2),
                    Fill = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(50, col2.R, col2.G, col2.B)),
                    PointGeometrySize = 8
                });
            }

            return (seriesCollection, labelsList.ToArray());
        }

        private SeriesCollection BuildDonutSeries(System.Text.Json.JsonElement donutChart, string valueProp)
        {
            var seriesCollection = new SeriesCollection();
            if (donutChart.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                decimal total = 0m;
                var items = donutChart.EnumerateArray().ToList();
                foreach (var el in items)
                {
                    if (el.TryGetProperty(valueProp, out var revProp) && revProp.ValueKind == System.Text.Json.JsonValueKind.Number)
                    {
                        total += revProp.GetDecimal();
                    }
                }

                foreach (var el in items)
                {
                    if (el.TryGetProperty("label", out var labelProp) && el.TryGetProperty(valueProp, out var revProp))
                    {
                        string label = labelProp.GetString() ?? "Inconnu";
                        decimal val = revProp.ValueKind == System.Text.Json.JsonValueKind.Number ? revProp.GetDecimal() : 0;
                        
                        if (val > 0)
                        {
                            seriesCollection.Add(new PieSeries
                            {
                                Title = label,
                                Values = new ChartValues<decimal> { val },
                                DataLabels = true,
                                LabelPoint = DonutFormatter
                            });
                        }
                    }
                }
            }
            return seriesCollection;
        }
    }
}
