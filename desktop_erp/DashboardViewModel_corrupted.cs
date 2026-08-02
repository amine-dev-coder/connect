using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Services;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System;
using LiveCharts;
using LiveCharts.Wpf;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DashboardViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;
        private readonly IInventoryService _inventoryService;
        private readonly IDebtService _debtService;
        private readonly IExpenseService _expenseService;
        private readonly SupabaseService _supabaseService;

        public DashboardViewModel(
            ITransactionService transactionService,
            IInventoryService inventoryService,
            IDebtService debtService,
            IExpenseService expenseService,
            SupabaseService supabaseService)
        {
            _transactionService = transactionService;
            _inventoryService = inventoryService;
            _debtService = debtService;
            _expenseService = expenseService;
            _supabaseService = supabaseService;
            
            AnalyticsSeries = new SeriesCollection();
            DonutSeries = new SeriesCollection();
            AnalyticsLabels = new string[0];
            YFormatter = value => 
            {
                if (value >= 1000000) return (value / 1000000D).ToString("0.##") + "M DA";
                if (value >= 1000) return (value / 1000D).ToString("0.##") + "K DA";
                return value.ToString("N0") + " DA";
            };
            DonutFormatter = point => point.Participation >= 0.05 ? $"{point.Y:N0} DA" : "";
            AvailableGroupByOptions = new ObservableCollection<string> { "Marque", "Produit", "Client" };
            SelectedGroupBy = "Marque";
            _ = LoadFiltersAsync();
            LoadDashboardDataAsync();
        }

        [ObservableProperty]
        private string _welcomeMessage = "Bienvenue dans StoreFlow ERP";

        [ObservableProperty]
        private bool _isLoading = true;

        [ObservableProperty]
        private decimal _customerDebts;

        [ObservableProperty]
        private decimal _supplierDebts;

        [ObservableProperty]
        private decimal _brut;

        [ObservableProperty]
        private decimal _remises;

        [ObservableProperty]
        private decimal _retours;

        [ObservableProperty]
        private decimal _net;

        [ObservableProperty]
        private int _nbFactures;

        [ObservableProperty]
        private decimal _achatsBrut;

        [ObservableProperty]
        private decimal _achatsRemises;

        [ObservableProperty]
        private decimal _achatsRetours;

        [ObservableProperty]
        private decimal _achatsNet;

        [ObservableProperty]
        private int _achatsNbFactures;

        [ObservableProperty]
        private decimal _valeurDuStock;

        [ObservableProperty]
        private decimal _totalExpenses;

        [ObservableProperty]
        private decimal _totalLiquidity;

        [ObservableProperty]
        private decimal _netProfit;
[ObservableProperty]
        private string _selectedTimeRange = "Ce Mois"; // Default

        [ObservableProperty]
        private bool _isCustomDateRangeVisible;

        private DateTime? _customStartDate;
        public DateTime? CustomStartDate
        {
            get => _customStartDate;
            set 
            { 
                if (SetProperty(ref _customStartDate, value) && IsCustomDateRangeVisible)
                {
                    _ = LoadDashboardDataAsync();
                }
            }
        }

        private DateTime? _customEndDate;
        public DateTime? CustomEndDate
        {
            get => _customEndDate;
            set 
            { 
                if (SetProperty(ref _customEndDate, value) && IsCustomDateRangeVisible)
                {
                    _ = LoadDashboardDataAsync();
                }
            }
        }


        // --- BI Analytics Properties ---
        [ObservableProperty]
        private SeriesCollection _analyticsSeries;

        [ObservableProperty]
        private SeriesCollection _donutSeries;

        [ObservableProperty]
        private SeriesCollection _bestDaysSeries;

        [ObservableProperty]
        private SeriesCollection _topProductsSeries;

        [ObservableProperty]
        private SeriesCollection _topClientsSeries;

        [ObservableProperty]
        private string[] _analyticsLabels;

        [ObservableProperty]
        private string[] _bestDaysLabels;

        [ObservableProperty]
        private string[] _topProductsLabels;

        [ObservableProperty]
        private string[] _topClientsLabels;

        [ObservableProperty]
        private Func<double, string> _yFormatter;

        [ObservableProperty]
        private Func<ChartPoint, string> _donutFormatter;


        [ObservableProperty]
        private ObservableCollection<string> _availableGroupByOptions = new();

        private string _selectedGroupBy;
        public string SelectedGroupBy
        {
            get => _selectedGroupBy;
            set { if (SetProperty(ref _selectedGroupBy, value)) { _ = UpdateBiAnalyticsAsync(); } }
        }

        [ObservableProperty]
        private ObservableCollection<string> _availableBestDaysGroupings = new() { "Par jour de la semaine", "Par date" };

        private string _selectedBestDaysGrouping = "Par jour de la semaine";
        public string SelectedBestDaysGrouping
        {
            get => _selectedBestDaysGrouping;
            set { if (SetProperty(ref _selectedBestDaysGrouping, value)) { UpdateBestDaysChart(); } }
        }

using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Services;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System;
using LiveCharts;
using LiveCharts.Wpf;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DashboardViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;
        private readonly IInventoryService _inventoryService;
        private readonly IDebtService _debtService;
        private readonly IExpenseService _expenseService;
        private readonly SupabaseService _supabaseService;

        public DashboardViewModel(
            ITransactionService transactionService,
            IInventoryService inventoryService,
            IDebtService debtService,
            IExpenseService expenseService,
            SupabaseService supabaseService)
        {
            _transactionService = transactionService;
            _inventoryService = inventoryService;
            _debtService = debtService;
            _expenseService = expenseService;
            _supabaseService = supabaseService;
            
            AnalyticsSeries = new SeriesCollection();
            DonutSeries = new SeriesCollection();
            AnalyticsLabels = new string[0];
            YFormatter = value => 
            {
                if (value >= 1000000) return (value / 1000000D).ToString("0.##") + "M DA";
                if (value >= 1000) return (value / 1000D).ToString("0.##") + "K DA";
                return value.ToString("N0") + " DA";
            };
            DonutFormatter = point => point.Participation >= 0.05 ? $"{point.Y:N0} DA" : "";
            AvailableGroupByOptions = new ObservableCollection<string> { "Marque", "Produit", "Client" };
            SelectedGroupBy = "Marque";
            _ = LoadFiltersAsync();
            LoadDashboardDataAsync();
        }

        [ObservableProperty]
        private string _welcomeMessage = "Bienvenue dans StoreFlow ERP";

        [ObservableProperty]
        private bool _isLoading = true;

        [ObservableProperty]
        private decimal _customerDebts;

        [ObservableProperty]
        private decimal _supplierDebts;

        [ObservableProperty]
        private decimal _brut;

        [ObservableProperty]
        private decimal _remises;

        [ObservableProperty]
        private decimal _retours;

        [ObservableProperty]
        private decimal _net;

        [ObservableProperty]
        private int _nbFactures;

        [ObservableProperty]
        private decimal _achatsBrut;

        [ObservableProperty]
        private decimal _achatsRemises;

        [ObservableProperty]
        private decimal _achatsRetours;

        [ObservableProperty]
        private decimal _achatsNet;

        [ObservableProperty]
        private int _achatsNbFactures;

        [ObservableProperty]
        private decimal _valeurDuStock;

        [ObservableProperty]
        private decimal _totalExpenses;

        [ObservableProperty]
        private decimal _totalLiquidity;

        [ObservableProperty]
        private decimal _netProfit;
[ObservableProperty]
        private string _selectedTimeRange = "Ce Mois"; // Default

        [ObservableProperty]
        private bool _isCustomDateRangeVisible;

        private DateTime? _customStartDate;
        public DateTime? CustomStartDate
        {
            get => _customStartDate;
            set 
            { 
                if (SetProperty(ref _customStartDate, value) && IsCustomDateRangeVisible)
                {
                    _ = LoadDashboardDataAsync();
                }
            }
        }

        private DateTime? _customEndDate;
        public DateTime? CustomEndDate
        {
            get => _customEndDate;
            set 
            { 
                if (SetProperty(ref _customEndDate, value) && IsCustomDateRangeVisible)
                {
                    _ = LoadDashboardDataAsync();
                }
            }
        }


        // --- BI Analytics Properties ---
        [ObservableProperty]
        private SeriesCollection _analyticsSeries;

        [ObservableProperty]
        private SeriesCollection _donutSeries;

        [ObservableProperty]
        private SeriesCollection _bestDaysSeries;

        [ObservableProperty]
        private SeriesCollection _topProductsSeries;

        [ObservableProperty]
        private SeriesCollection _topClientsSeries;

        [ObservableProperty]
        private string[] _analyticsLabels;

        [ObservableProperty]
        private string[] _bestDaysLabels;

        [ObservableProperty]
        private string[] _topProductsLabels;

        [ObservableProperty]
        private string[] _topClientsLabels;

        [ObservableProperty]
        private Func<double, string> _yFormatter;

        [ObservableProperty]
        private Func<ChartPoint, string> _donutFormatter;


        [ObservableProperty]
        private ObservableCollection<string> _availableGroupByOptions = new();

        private string _selectedGroupBy;
        public string SelectedGroupBy
        {
            get => _selectedGroupBy;
            set { if (SetProperty(ref _selectedGroupBy, value)) { _ = UpdateBiAnalyticsAsync(); } }
        }

        [ObservableProperty]
        private ObservableCollection<string> _availableBestDaysGroupings = new() { "Par jour de la semaine", "Par date" };

        private string _selectedBestDaysGrouping = "Par jour de la semaine";
        public string SelectedBestDaysGrouping
        {
            get => _selectedBestDaysGrouping;
            set { if (SetProperty(ref _selectedBestDaysGrouping, value)) { UpdateBestDaysChart(); } }
        }

        private string _bestDaysByWeekdayJson;
        private string _bestDaysByDateJson;

        [ObservableProperty]
        private ObservableCollection<string> _availableCategories = new();

[RelayCommand]
        private void NavigateToFinancialReport()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVM)
            {
                mainVM.NavigateToFinancialReportCommand.Execute(null);
            }
        }

        [RelayCommand]
        public async Task SelectTimeRange(string range)
        {
            SelectedTimeRange = range;
            IsCustomDateRangeVisible = range == "Pأ©riode Personnalisأ©e";
            
            if (IsCustomDateRangeVisible)
            {
                if (CustomStartDate == null || CustomEndDate == null)
                {
                    // This will trigger LoadDashboardDataAsync due to the setter
                    CustomEndDate = DateTime.Today;
                    CustomStartDate = DateTime.Today.AddDays(-30);
                }
                else 
                {
                    await LoadDashboardDataAsync();
                }
            }
            else
            {
                await LoadDashboardDataAsync();
            }
        }

        private (string StartDate, string EndDate, string Interval) GetCurrentDateRange()
        {
            string startDate = null;
            string endDate = null;
            string interval = "day";
            var now = DateTime.Today;

            if (SelectedTimeRange == "Aujourd'hui")
            {
                startDate = now.ToString("yyyy-MM-dd");
                endDate = now.ToString("yyyy-MM-dd");
                interval = "hour";
            }
            else if (SelectedTimeRange == "Cette Semaine")
            {
                int diff = (7 + (now.DayOfWeek - DayOfWeek.Monday)) % 7;
                startDate = now.AddDays(-1 * diff).ToString("yyyy-MM-dd");
                endDate = now.AddDays(7 - diff).ToString("yyyy-MM-dd");
                interval = "day";
            }
            else if (SelectedTimeRange == "Ce Mois")
            {
                startDate = new DateTime(now.Year, now.Month, 1).ToString("yyyy-MM-dd");
                endDate = new DateTime(now.Year, now.Month, 1).AddMonths(1).AddDays(-1).ToString("yyyy-MM-dd");
                interval = "day";
            }
            else if (SelectedTimeRange == "Annط£آ©e")
            {
                startDate = new DateTime(now.Year, 1, 1).ToString("yyyy-MM-dd");
                endDate = new DateTime(now.Year, 12, 31).ToString("yyyy-MM-dd");
                interval = "month";
            }
            else if (SelectedTimeRange == "Pط£آ©riode Personnalisط£آ©e")
            {
                if (CustomStartDate.HasValue && CustomEndDate.HasValue)
                {
                    startDate = CustomStartDate.Value.ToString("yyyy-MM-dd");
                    endDate = CustomEndDate.Value.ToString("yyyy-MM-dd");
                    var span = CustomEndDate.Value - CustomStartDate.Value;
                    if (span.TotalDays <= 2) interval = "hour";
                    else if (span.TotalDays <= 60) interval = "day";
                    else interval = "month";
                }
            }
            else
            {
                startDate = now.AddDays(-13).ToString("yyyy-MM-dd");
                endDate = now.ToString("yyyy-MM-dd");
                interval = "day";
            }
            
            return (startDate, endDate, interval);
        }

        [RelayCommand]
        public async Task LoadDashboardDataAsync()
        {
            IsLoading = true;
            try
            {
                var dateRange = GetCurrentDateRange();
                string startDate = dateRange.StartDate;
                string endDate = dateRange.EndDate;

                var salesTask = _transactionService.GetTotalSalesAsync(startDate, endDate);
                var purchasesTask = _transactionService.GetTotalPurchasesAsync(startDate, endDate);
                var stockTask = _inventoryService.GetCurrentInventoryValueAsync();
                var customerDebtsTask = _debtService.GetTotalCustomerDebtsAsync();
                var supplierDebtsTask = _debtService.GetTotalSupplierDebtsAsync();
                var expensesTask = _expenseService.GetTotalExpensesAsync();
                
                var chartTask = UpdateBiAnalyticsAsync();
                
                await Task.WhenAll(salesTask, purchasesTask, stockTask, customerDebtsTask, supplierDebtsTask, expensesTask, chartTask);

                var (salesResult, rawJson) = salesTask.Result;
                if (salesResult != null)
                {
                    Brut = salesResult.Brut;
                    Remises = salesResult.Remises;
                    Retours = salesResult.Retours;
                    Net = salesResult.Net;
                    NbFactures = salesResult.NbFactures;
                }
                else
                {
                    Brut = 0; Remises = 0; Retours = 0; Net = 0; NbFactures = 0;
                }

                var (purchasesResult, purchasesRawJson) = purchasesTask.Result;
                if (purchasesResult != null)
                {
                    AchatsBrut = purchasesResult.Brut;
                    AchatsRemises = purchasesResult.Remises;
                    AchatsRetours = purchasesResult.Retours;
                    AchatsNet = purchasesResult.Net;
                    AchatsNbFactures = purchasesResult.NbFactures;
                }
                else
                {
                    AchatsBrut = 0; AchatsRemises = 0; AchatsRetours = 0; AchatsNet = 0; AchatsNbFactures = 0;
                }

                ValeurDuStock = stockTask.Result;
                CustomerDebts = customerDebtsTask.Result;
                SupplierDebts = supplierDebtsTask.Result;
                TotalExpenses = expensesTask.Result;

                var liquidityResp = await _supabaseService.Client.Rpc("get_total_liquidity", null);
                if (liquidityResp.Content != null && decimal.TryParse(liquidityResp.Content.Trim('"'), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out decimal liquidity))
                {
                    TotalLiquidity = liquidity;
                }

                // Fetch Net Profit for selected time range
                var fromDate = startDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1).ToString("yyyy-MM-dd");
                var toDate = endDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1).AddMonths(1).AddDays(-1).ToString("yyyy-MM-dd");
                var parameters = new Dictionary<string, object>
                {
                    { "p_start_date", fromDate },
                    { "p_end_date", toDate }
                };
                
                var profitResp = await _supabaseService.Client.Rpc("get_comprehensive_financial_report", parameters);
                if (profitResp.Content != null)
                {
                    var doc = System.Text.Json.JsonDocument.Parse(profitResp.Content);
                    if (doc.RootElement.TryGetProperty("summary", out var summaryElement) &&
                        summaryElement.TryGetProperty("net_profit", out var netProfitProp) &&
                        netProfitProp.TryGetDecimal(out decimal profitVal))
                    {
                        NetProfit = profitVal;
                    }
                }
            }
            finally
            {
                IsLoading = false;
            }
        }

        private async Task LoadFiltersAsync()
        {
            try
            {
                var customersResp = await _supabaseService.Client.From<StoreFlow.Desktop.Models.Profile>().Filter("role", Postgrest.Constants.Operator.Equals, "customer").Get();
                var productsResp = await _supabaseService.Client.From<StoreFlow.Desktop.Models.Product>().Get();
                var categoriesResp = await _supabaseService.Client.From<StoreFlow.Desktop.Models.Category>().Get();

                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    var allCategories = categoriesResp.Models;
                    var customers = customersResp.Models.ToList();
                    customers.Insert(0, new StoreFlow.Desktop.Models.Profile { Id = null, Name = "Tous les Clients" });
                    AvailableCustomers = new ObservableCollection<StoreFlow.Desktop.Models.Profile>(customers);
                    SelectedCustomer = AvailableCustomers.First();

                    _allProducts = productsResp.Models.ToList();
                    
                    foreach(var p in _allProducts)
                    {
                        if(p.CategoryId.HasValue)
                        {
                            p.CategoryName = allCategories.FirstOrDefault(c => c.Id == p.CategoryId.Value)?.Name ?? p.CategoryId.ToString();
                        }
                    }

                    _allProducts.Insert(0, new StoreFlow.Desktop.Models.Product { Id = Guid.Empty, Name = "Tous les Produits", Brand = "Toutes les Marques" });
                    AvailableProducts = new ObservableCollection<StoreFlow.Desktop.Models.Product>(_allProducts);
                    SelectedProduct = _allProducts.First();

                    var brands = _allProducts.Where(p => !string.IsNullOrEmpty(p.Brand) && p.Brand != "Toutes les Marques").Select(p => p.Brand).Distinct().OrderBy(b => b).ToList();
                    brands.Insert(0, "Toutes les Marques");
                    AvailableBrands = new ObservableCollection<string>(brands);
                    SelectedBrand = brands.First();

                    var categories = _allProducts.Where(p => !string.IsNullOrEmpty(p.CategoryName) && p.CategoryName != "Toutes les Catégories").Select(p => p.CategoryName).Distinct().OrderBy(c => c).ToList();
                    categories.Insert(0, "Toutes les Catégories");
                    AvailableCategories = new ObservableCollection<string>(categories);
                    SelectedCategory = categories.First();
                });
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Error loading filters: {ex.Message}");
            }
        }

        private (SeriesCollection series, string[] labels) BuildLineSeries(System.Text.Json.JsonElement lineChart, string interval, DateTime sDate, DateTime eDate, string valueProp1, string valueProp2, string seriesTitle1, string seriesTitle2, string color1, string color2)
        {
            var values1 = new ChartValues<decimal>();
            var values2 = new ChartValues<decimal>();
            var labelsList = new List<string>();

            var dataMap = new Dictionary<string, (decimal v1, decimal v2)>();
            if (lineChart.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                foreach (var element in lineChart.EnumerateArray())
                {
                    var dateStr = element.GetProperty("date").GetString();
                    
                    decimal v1 = 0m;
                    if (element.TryGetProperty(valueProp1, out var prop1))
                    {
                        v1 = prop1.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop1.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop1.GetDecimal();
                    }

                    decimal v2 = 0m;
                    if (!string.IsNullOrEmpty(valueProp2) && element.TryGetProperty(valueProp2, out var prop2))
                    {
                        v2 = prop2.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop2.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop2.GetDecimal();
                    }

                    if (DateTime.TryParse(dateStr, out DateTime dt))
                    {
                        string key = "";
                        if (interval == "hour") key = dt.ToString("yyyy-MM-dd HH:00");
                        else if (interval == "month") key = dt.ToString("yyyy-MM");
                        else key = dt.ToString("yyyy-MM-dd");
                        dataMap[key] = (v1, v2);
                    }
                }
            }

            if (interval == "hour")
            {
                for (DateTime d = sDate; d <= eDate.AddDays(1).AddTicks(-1); d = d.AddHours(1))
                {
                    string key = d.ToString("yyyy-MM-dd HH:00");
                    labelsList.Add(d.ToString("HH:mm"));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                }
            }
            else if (interval == "month")
            {
                DateTime current = new DateTime(sDate.Year, sDate.Month, 1);
                DateTime endM = new DateTime(eDate.Year, eDate.Month, 1);
                while (current <= endM)
                {
                    string key = current.ToString("yyyy-MM");
                    labelsList.Add(current.ToString("MMM yyyy", new System.Globalization.CultureInfo("fr-FR")));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                    current = current.AddMonths(1);
                }
            }
            else // day
            {
                for (DateTime d = sDate; d <= eDate; d = d.AddDays(1))
                {
                    string key = d.ToString("yyyy-MM-dd");
                    labelsList.Add(d.ToString("dd MMM", new System.Globalization.CultureInfo("fr-FR")));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                }
            }

            var seriesCollection = new SeriesCollection();
            
            var col1 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color1);
            var brush1 = new System.Windows.Media.LinearGradientBrush { StartPoint = new System.Windows.Point(0,0), EndPoint = new System.Windows.Point(0,1) };
            brush1.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(102, col1.R, col1.G, col1.B), 0));
            brush1.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(0, col1.R, col1.G, col1.B), 1));
            seriesCollection.Add(new LineSeries
            {
                Title = seriesTitle1,
                Values = values1,
                PointGeometrySize = 6,
                LineSmoothness = 0.75,
                StrokeThickness = 3,
                Stroke = new System.Windows.Media.SolidColorBrush(col1),
                Fill = brush1
            });

            if (!string.IsNullOrEmpty(valueProp2))
            {
                var col2 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color2);
                var brush2 = new System.Windows.Media.LinearGradientBrush { StartPoint = new System.Windows.Point(0,0), EndPoint = new System.Windows.Point(0,1) };
                brush2.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(102, col2.R, col2.G, col2.B), 0));
                brush2.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(0, col2.R, col2.G, col2.B), 1));
                seriesCollection.Add(new LineSeries
                {
                    Title = seriesTitle2,
                    Values = values2,
                    PointGeometrySize = 6,
                    LineSmoothness = 0.75,
                    StrokeThickness = 3,
                    Stroke = new System.Windows.Media.SolidColorBrush(col2),
                    Fill = brush2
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
                foreach (var element in donutChart.EnumerateArray())
                {
                    if (element.TryGetProperty(valueProp, out var prop))
                    {
                        total += prop.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop.GetDecimal();
                    }
                }
                
                string[] palette = { "#4F46E5", "#10B981", "#06B6D4", "#F59E0B" };
                int colorIndex = 0;

                foreach (var element in donutChart.EnumerateArray())
                {
                    var label = element.GetProperty("label").GetString();
                    decimal val = 0m;
                    if (element.TryGetProperty(valueProp, out var prop))
                    {
                        val = prop.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop.GetDecimal();
                    }
                    if (val > 0)
                    {
                        var colorStr = palette[colorIndex % palette.Length];
                        var col = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(colorStr);
                        seriesCollection.Add(new PieSeries
                        {
                            Title = label,
                            Values = new ChartValues<decimal> { val },
                            DataLabels = total > 0 && (val / total) >= 0.05m,
                            Fill = new System.Windows.Media.SolidColorBrush(col)
                        });
                        colorIndex++;
                    }
                }
            }
            return seriesCollection;
        }

        private async Task UpdateBiAnalyticsAsync()
        {
            try
            {
                var dateRange = GetCurrentDateRange();
                string startDate = dateRange.StartDate;
                string endDate = dateRange.EndDate;
                string interval = dateRange.Interval;

                var parameters = new Dictionary<string, object>
                {
                    { "p_start_date", startDate },
                    { "p_end_date", endDate },
                    { "p_interval", interval }
                };

                if (SelectedCustomer != null && !string.IsNullOrEmpty(SelectedCustomer.Id) && SelectedCustomer.Id != Guid.Empty.ToString())
                {
                    parameters.Add("p_target_client_id", SelectedCustomer.Id);
                }
                if (SelectedProduct != null && SelectedProduct.Id != Guid.Empty)
                {
                    parameters.Add("p_target_product_id", SelectedProduct.Id);
                }
                if (!string.IsNullOrEmpty(SelectedBrand) && SelectedBrand != "Toutes les Marques" && SelectedBrand != "Toutes Les Marques")
                {
                    parameters.Add("p_target_brand", SelectedBrand);
                }

                if (!string.IsNullOrEmpty(SelectedGroupBy))
                {
                    parameters.Add("p_donut_grouping", SelectedGroupBy);
                }

                var response = await _supabaseService.Client.Rpc("get_dashboard_analytics", parameters);
                if (response.Content != null)
                {
                    var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                    var root = doc.RootElement;

                    DateTime sDate = DateTime.Parse(startDate);
                    DateTime eDate = DateTime.Parse(endDate);

                    var res = BuildLineSeries(root.GetProperty("line_chart"), interval, sDate, eDate, "revenue", "profit", "Sales Revenue", "FIFO Net Profit", "#4F46E5", "#10B981");

                    _bestDaysByWeekdayJson = root.GetProperty("best_days_by_weekday").GetRawText();
                    _bestDaysByDateJson = root.GetProperty("best_days_by_date").GetRawText();
                    
                                        var topProducts = BuildTopProductsSeries(root.GetProperty("top_products"), 10);
                    
                    var topClients = BuildTopClientsSeries(root.GetProperty("top_clients"));

                    System.Windows.Application.Current.Dispatcher.Invoke(() =>
                    {
                        AnalyticsSeries = res.series;
                        AnalyticsLabels = res.labels;
                        DonutSeries = BuildDonutSeries(root.GetProperty("donut_chart"), "revenue");
                        TopProductsSeries = topProducts.series;
                        TopProductsLabels = topProducts.labels;
                        TopClientsSeries = topClients.series;
                        TopClientsLabels = topClients.labels;
                        UpdateBestDaysChart();
                    });
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"BI Analytics error: {ex.Message}");
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    AnalyticsSeries = new SeriesCollection();
                    AnalyticsLabels = new string[0];
                    DonutSeries = new SeriesCollection();
                    BestDaysSeries = new SeriesCollection();
                    BestDaysLabels = new string[0];
                    TopProductsSeries = new SeriesCollection();
                    TopProductsLabels = new string[0];
                    TopClientsSeries = new SeriesCollection();
                    TopClientsLabels = new string[0];
                });
            }
        }

                private (SeriesCollection series, string[] labels) BuildTopClientsSeries(System.Text.Json.JsonElement topClientsNode)
        {
            var seriesCollection = new SeriesCollection();
            var labelsList = new List<string>();
            var revenueValues = new ChartValues<decimal>();

            if (topClientsNode.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                var elements = topClientsNode.EnumerateArray().ToList();
                elements.Reverse(); // For horizontal charts to have #1 at the top

                foreach (var element in elements)
                {
                    labelsList.Add(element.GetProperty("label").GetString());
                    
                    decimal rev = element.GetProperty("revenue").ValueKind == System.Text.Json.JsonValueKind.String 
                        ? (decimal.TryParse(element.GetProperty("revenue").GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                        : element.GetProperty("revenue").GetDecimal();
                    revenueValues.Add(rev);
                }
            }

            seriesCollection.Add(new RowSeries
            {
                Title = "Chiffre d'Affaires",
                Values = revenueValues,
                Fill = (System.Windows.Media.Brush)new System.Windows.Media.BrushConverter().ConvertFromString("#06B6D4"), // Sky Blue
                MaxRowHeigth = 30,
                RowPadding = 2,
                DataLabels = true,
                LabelPoint = point => "${point.X:N0} DA"
            });

            return (seriesCollection, labelsList.ToArray());
        }

        private (SeriesCollection series, string[] labels) BuildTopProductsSeries(System.Text.Json.JsonElement topProductsNode, int? limit = null)
        {
            var seriesCollection = new SeriesCollection();
            var labelsList = new List<string>();
            var revenueValues = new ChartValues<decimal>();
            var profitValues = new ChartValues<decimal>();

            if (topProductsNode.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                var elements = topProductsNode.EnumerateArray().ToList();
                
                if (!string.IsNullOrEmpty(SelectedCategory) && SelectedCategory != "Toutes les Catégories" && _allProducts != null)
                {
                    elements = elements.Where(e => 
                    {
                        var label = e.GetProperty("label").GetString();
                        var prod = _allProducts.FirstOrDefault(p => p.Name == label || p.Name == label?.Trim());
                        return prod != null && prod.CategoryName == SelectedCategory;
                    }).ToList();
                }

                if (limit.HasValue)
                {
                    elements = elements.Take(limit.Value).ToList();
                }

                elements.Reverse(); // For horizontal charts to have #1 at the top

                foreach (var element in elements)
                {
                    labelsList.Add(element.GetProperty("label").GetString());
                    
                    decimal rev = element.GetProperty("revenue").ValueKind == System.Text.Json.JsonValueKind.String 
                        ? (decimal.TryParse(element.GetProperty("revenue").GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                        : element.GetProperty("revenue").GetDecimal();
                    revenueValues.Add(rev);

                    decimal prof = element.GetProperty("profit").ValueKind == System.Text.Json.JsonValueKind.String 
                        ? (decimal.TryParse(element.GetProperty("profit").GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var p) ? p : 0m) 
                        : element.GetProperty("profit").GetDecimal();
                    profitValues.Add(prof);
                }
            }

            seriesCollection.Add(new RowSeries
            {
                Title = "Chiffre d'Affaires",
                Values = revenueValues,
                Fill = (System.Windows.Media.Brush)new System.Windows.Media.BrushConverter().ConvertFromString("#4F46E5"),
                MaxRowHeigth = 25,
                DataLabels = true,
                LabelPoint = point => "${point.X:N0} DA"
            });

            seriesCollection.Add(new RowSeries
            {
                Title = "Marge Brute",
                Values = profitValues,
                Fill = (System.Windows.Media.Brush)new System.Windows.Media.BrushConverter().ConvertFromString("#10B981"),
                MaxRowHeigth = 25,
                DataLabels = true,
                LabelPoint = point => "${point.X:N0} DA"
            });

            return (seriesCollection, labelsList.ToArray());
        }

        private void UpdateBestDaysChart()
        {
            try
            {
                string jsonToParse = SelectedBestDaysGrouping == "Par date" ? _bestDaysByDateJson : _bestDaysByWeekdayJson;
                if (string.IsNullOrEmpty(jsonToParse)) return;

                using var doc = System.Text.Json.JsonDocument.Parse(jsonToParse);
                var root = doc.RootElement;

                var seriesCollection = new SeriesCollection();
                var labelsList = new List<string>();
                var valuesList = new ChartValues<decimal>();

                if (root.ValueKind == System.Text.Json.JsonValueKind.Array)
                {
                    foreach (var element in root.EnumerateArray())
                    {
                        labelsList.Add(element.GetProperty("label").GetString());
                        decimal val = element.GetProperty("revenue").ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(element.GetProperty("revenue").GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : element.GetProperty("revenue").GetDecimal();
                        valuesList.Add(val);
                    }
                }

                seriesCollection.Add(new ColumnSeries
                {
                    Title = "Revenue",
                    Values = valuesList,
                    Fill = (System.Windows.Media.Brush)new System.Windows.Media.BrushConverter().ConvertFromString("#F59E0B"),
                    MaxColumnWidth = 45,
                    ColumnPadding = 2
                });

                BestDaysSeries = seriesCollection;
                BestDaysLabels = labelsList.ToArray();
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine("UpdateBestDaysChart error: {ex.Message}");
                BestDaysSeries = new SeriesCollection();
                BestDaysLabels = new string[0];
            }
        }
    }
}
