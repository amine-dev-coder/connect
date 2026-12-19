using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using LiveChartsCore;
using LiveChartsCore.Measure;
using LiveChartsCore.SkiaSharpView;
using LiveChartsCore.SkiaSharpView.Painting;
using SkiaSharp;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public class DonutLegendItem
    {
        public string Label { get; set; } = string.Empty;
        public string ColorHex { get; set; } = "#3B82F6";
        public string FormattedRevenue { get; set; } = "0 DA";
        public string PercentageText { get; set; } = "0%";
    }

    public partial class DashboardViewModel : ObservableObject
    {
        private static readonly CultureInfo FrCulture = CultureInfo.GetCultureInfo("fr-FR");

        private static readonly string[] PaletteHex =
        {
            "#4F46E5", "#10B981", "#F59E0B", "#EF4444", "#06B6D4", "#8B5CF6", "#EC4899", "#64748B"
        };

        private readonly IAnalyticsService _analyticsService;
        private readonly IKpiTargetService _kpiTargetService;
        private readonly ILocationService _locationService;
        private readonly SupabaseService _supabaseService;

        private CancellationTokenSource? _loadCts;
        private int _loadSequence;
        private bool _isInitialized;
        private bool _isFiltersLoaded;

        public DashboardViewModel(
            IAnalyticsService analyticsService,
            IKpiTargetService kpiTargetService,
            ILocationService locationService,
            SupabaseService supabaseService)
        {
            _analyticsService = analyticsService;
            _kpiTargetService = kpiTargetService;
            _locationService = locationService;
            _supabaseService = supabaseService;

            var today = DateTime.Today;
            _startDate = new DateTime(today.Year, today.Month, 1);
            _endDate = today;
        }

        // ==================== LIFECYCLE & STATE ====================

        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _hasErrorMessage;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _lastUpdatedText = string.Empty;

        public bool HasLastUpdated => !string.IsNullOrEmpty(LastUpdatedText);
        partial void OnLastUpdatedTextChanged(string value) => OnPropertyChanged(nameof(HasLastUpdated));

        [ObservableProperty] private DateTime? _startDate;
        [ObservableProperty] private DateTime? _endDate;
        [ObservableProperty] private string _selectedInterval = "day";
        [ObservableProperty] private string _selectedPreset = "ThisMonth";

        public bool IsPresetToday => SelectedPreset == "Today";
        public bool IsPreset7Days => SelectedPreset == "7Days";
        public bool IsPresetThisMonth => SelectedPreset == "ThisMonth";
        public bool IsPresetLastMonth => SelectedPreset == "LastMonth";

        partial void OnSelectedPresetChanged(string value)
        {
            OnPropertyChanged(nameof(IsPresetToday));
            OnPropertyChanged(nameof(IsPreset7Days));
            OnPropertyChanged(nameof(IsPresetThisMonth));
            OnPropertyChanged(nameof(IsPresetLastMonth));
        }

        public bool IsIntervalDay => SelectedInterval == "day";
        public bool IsIntervalWeek => SelectedInterval == "week";
        public bool IsIntervalMonth => SelectedInterval == "month";
        public bool IsIntervalYear => SelectedInterval == "year";

        partial void OnSelectedIntervalChanged(string value)
        {
            OnPropertyChanged(nameof(IsIntervalDay));
            OnPropertyChanged(nameof(IsIntervalWeek));
            OnPropertyChanged(nameof(IsIntervalMonth));
            OnPropertyChanged(nameof(IsIntervalYear));
        }

        // ==================== OPERATIONAL ACTION CENTER ALERTS ====================

        [ObservableProperty] private int _openDriverRegistersCount;
        [ObservableProperty] private int _dueRemindersCount;
        [ObservableProperty] private int _lowStockProductsCount;
        [ObservableProperty] private int _outOfStockProductsCount;
        [ObservableProperty] private int _deficitProductsCount;
        [ObservableProperty] private int _deficitUncostedCount;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool HasOpenDriverRegisters => OpenDriverRegistersCount > 0;
        public bool HasDueReminders => DueRemindersCount > 0;
        public bool HasLowStockProducts => LowStockProductsCount > 0;
        public bool HasDeficitProducts => IsAdmin && DeficitProductsCount > 0;
        public bool HasAnyAlerts => HasOpenDriverRegisters || HasDueReminders || HasLowStockProducts || HasDeficitProducts;
        public bool AllClearAlerts => !HasAnyAlerts && !IsLoading && !HasErrorMessage;

        public string OpenDriverRegistersLabel => OpenDriverRegistersCount == 1
            ? "1 caisse livreur ouverte"
            : $"{OpenDriverRegistersCount} caisses livreurs ouvertes";

        public string DueRemindersLabel => DueRemindersCount == 1
            ? "1 relance due aujourd'hui"
            : $"{DueRemindersCount} relances dues aujourd'hui";

        public string LowStockProductsLabel => OutOfStockProductsCount > 0
            ? $"{LowStockProductsCount} stocks bas ({OutOfStockProductsCount} ruptures)"
            : $"{LowStockProductsCount} produits en stock critique";

        public string DeficitProductsLabel => DeficitUncostedCount > 0
            ? $"{DeficitProductsCount} déficit(s) FIFO ({DeficitUncostedCount} sans coût)"
            : $"{DeficitProductsCount} déficit(s) FIFO (< 0)";

        partial void OnOpenDriverRegistersCountChanged(int value) => NotifyAlertProperties();
        partial void OnDueRemindersCountChanged(int value) => NotifyAlertProperties();
        partial void OnLowStockProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnOutOfStockProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnDeficitProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnDeficitUncostedCountChanged(int value) => NotifyAlertProperties();
        partial void OnIsLoadingChanged(bool value) => OnPropertyChanged(nameof(AllClearAlerts));
        partial void OnHasErrorMessageChanged(bool value) => OnPropertyChanged(nameof(AllClearAlerts));

        private void NotifyAlertProperties()
        {
            OnPropertyChanged(nameof(HasOpenDriverRegisters));
            OnPropertyChanged(nameof(HasDueReminders));
            OnPropertyChanged(nameof(HasLowStockProducts));
            OnPropertyChanged(nameof(HasDeficitProducts));
            OnPropertyChanged(nameof(HasAnyAlerts));
            OnPropertyChanged(nameof(AllClearAlerts));
            OnPropertyChanged(nameof(OpenDriverRegistersLabel));
            OnPropertyChanged(nameof(DueRemindersLabel));
            OnPropertyChanged(nameof(LowStockProductsLabel));
            OnPropertyChanged(nameof(DeficitProductsLabel));
        }

        // ==================== KPI CARDS (8 EXECUTIVE METRICS) ====================

        // Card 1: Revenue
        [ObservableProperty] private decimal _revenue;
        [ObservableProperty] private int _salesInvoiceCount;
        [ObservableProperty] private decimal _salesRemises;
        [ObservableProperty] private decimal _salesRetours;
        [ObservableProperty] private decimal _salesEncaisse;
        [ObservableProperty] private decimal _salesCredit;
        [ObservableProperty] private string _salesSubtitle = "Aucune vente sur la période";
        [ObservableProperty] private string _revenueDeltaText = string.Empty;
        [ObservableProperty] private string _revenueDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasRevenueDelta;
        [ObservableProperty] private bool _hasRevenueTarget;
        [ObservableProperty] private string _revenueTargetRatio = string.Empty;
        [ObservableProperty] private string _revenueTargetTooltip = string.Empty;
        [ObservableProperty] private double _revenueTargetProgress;

        // Card 2: Net Profit & Gross FIFO Margin
        [ObservableProperty] private decimal _netProfit;
        [ObservableProperty] private decimal _grossMargin;
        [ObservableProperty] private decimal _grossMarginPercent;
        [ObservableProperty] private string _profitSubtitle = "Marge Brute FIFO : 0,00 DA (0%)";
        [ObservableProperty] private string _profitDeltaText = string.Empty;
        [ObservableProperty] private string _profitDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasProfitDelta;
        [ObservableProperty] private bool _hasNetProfitTarget;
        [ObservableProperty] private string _netProfitTargetRatio = string.Empty;
        [ObservableProperty] private string _netProfitTargetTooltip = string.Empty;
        [ObservableProperty] private double _netProfitTargetProgress;

        // Card 3: Purchases
        [ObservableProperty] private decimal _purchases;
        [ObservableProperty] private int _purchasesInvoiceCount;
        [ObservableProperty] private decimal _purchasesRemises;
        [ObservableProperty] private decimal _purchasesRetours;
        [ObservableProperty] private string _purchasesSubtitle = "Aucun achat sur la période";
        [ObservableProperty] private string _purchasesDeltaText = string.Empty;
        [ObservableProperty] private string _purchasesDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasPurchasesDelta;

        // Card 4: Expenses
        [ObservableProperty] private decimal _expenses;
        [ObservableProperty] private string _expensesSubtitle = "Frais & décaissements de la période";
        [ObservableProperty] private string _expensesDeltaText = string.Empty;
        [ObservableProperty] private string _expensesDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasExpensesDelta;

        // Cards 5-8: Live Snapshots
        [ObservableProperty] private decimal _stockValue;
        [ObservableProperty] private decimal _customerDebts;
        [ObservableProperty] private decimal _supplierDebts;
        [ObservableProperty] private decimal _liquidity;

        public string FormattedRevenue => FormatCurrency(Revenue);
        public string FormattedNetProfit => FormatCurrency(NetProfit);
        public string FormattedPurchases => FormatCurrency(Purchases);
        public string FormattedExpenses => FormatCurrency(Expenses);
        public string FormattedStockValue => FormatCurrency(StockValue);
        public string FormattedCustomerDebts => FormatCurrency(CustomerDebts);
        public string FormattedSupplierDebts => FormatCurrency(SupplierDebts);
        public string FormattedLiquidity => FormatCurrency(Liquidity);

        partial void OnRevenueChanged(decimal value) => OnPropertyChanged(nameof(FormattedRevenue));
        partial void OnNetProfitChanged(decimal value) => OnPropertyChanged(nameof(FormattedNetProfit));
        partial void OnPurchasesChanged(decimal value) => OnPropertyChanged(nameof(FormattedPurchases));
        partial void OnExpensesChanged(decimal value) => OnPropertyChanged(nameof(FormattedExpenses));
        partial void OnStockValueChanged(decimal value) => OnPropertyChanged(nameof(FormattedStockValue));
        partial void OnCustomerDebtsChanged(decimal value) => OnPropertyChanged(nameof(FormattedCustomerDebts));
        partial void OnSupplierDebtsChanged(decimal value) => OnPropertyChanged(nameof(FormattedSupplierDebts));
        partial void OnLiquidityChanged(decimal value) => OnPropertyChanged(nameof(FormattedLiquidity));

        // ==================== FILTER STATE ====================

        [ObservableProperty] private ObservableCollection<SelectableItem<Wilaya>> _availableWilayas = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<Commune>> _availableCommunes = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<string>> _availableCategories = new();

        [ObservableProperty] private string _selectedDonutGrouping = "Marque";
        [ObservableProperty] private string _selectedBestDaysMode = "Par Jour";

        public bool IsDonutByBrand => SelectedDonutGrouping == "Marque";
        public bool IsDonutByCategory => SelectedDonutGrouping == "Catégorie";
        public bool IsBestDaysByWeekday => SelectedBestDaysMode == "Par Jour";
        public bool IsBestDaysByDate => SelectedBestDaysMode == "Meilleures Dates";

        partial void OnSelectedDonutGroupingChanged(string value)
        {
            OnPropertyChanged(nameof(IsDonutByBrand));
            OnPropertyChanged(nameof(IsDonutByCategory));
        }

        partial void OnSelectedBestDaysModeChanged(string value)
        {
            OnPropertyChanged(nameof(IsBestDaysByWeekday));
            OnPropertyChanged(nameof(IsBestDaysByDate));
        }

        // ==================== CHARTS & EMPTY STATES ====================

        [ObservableProperty] private ISeries[] _analyticsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ISeries[] _donutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<DonutLegendItem> _donutLegendItems = new();
        [ObservableProperty] private ISeries[] _topClientsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ISeries[] _topProductsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ISeries[] _bestDaysSeries = Array.Empty<ISeries>();

        [ObservableProperty] private bool _hasLineChartData;
        [ObservableProperty] private bool _hasDonutData;
        [ObservableProperty] private bool _hasTopClientsData;
        [ObservableProperty] private bool _hasTopProductsData;
        [ObservableProperty] private bool _hasBestDaysData;

        public bool ShowLineChartEmpty => !HasLineChartData && !IsLoading;
        public bool ShowDonutEmpty => !HasDonutData && !IsLoading;
        public bool ShowTopClientsEmpty => !HasTopClientsData && !IsLoading;
        public bool ShowTopProductsEmpty => !HasTopProductsData && !IsLoading;
        public bool ShowBestDaysEmpty => !HasBestDaysData && !IsLoading;

        partial void OnHasLineChartDataChanged(bool value) => OnPropertyChanged(nameof(ShowLineChartEmpty));
        partial void OnHasDonutDataChanged(bool value) => OnPropertyChanged(nameof(ShowDonutEmpty));
        partial void OnHasTopClientsDataChanged(bool value) => OnPropertyChanged(nameof(ShowTopClientsEmpty));
        partial void OnHasTopProductsDataChanged(bool value) => OnPropertyChanged(nameof(ShowTopProductsEmpty));
        partial void OnHasBestDaysDataChanged(bool value) => OnPropertyChanged(nameof(ShowBestDaysEmpty));

        [ObservableProperty]
        private Axis[] _analyticsXAxes = new Axis[]
        {
            new Axis { Labels = Array.Empty<string>(), TextSize = 11, MinStep = 1 }
        };

        [ObservableProperty]
        private Axis[] _bestDaysXAxes = new Axis[]
        {
            new Axis { Labels = Array.Empty<string>(), TextSize = 11, MinStep = 1 }
        };

        [ObservableProperty]
        private Axis[] _topClientsYAxes = new Axis[]
        {
            new Axis { Labels = Array.Empty<string>(), TextSize = 11, IsInverted = true, MinStep = 1, MinLimit = -0.5, MaxLimit = 4.5 }
        };

        [ObservableProperty]
        private Axis[] _topProductsYAxes = new Axis[]
        {
            new Axis { Labels = Array.Empty<string>(), TextSize = 11, IsInverted = true, MinStep = 1, MinLimit = -0.5, MaxLimit = 4.5 }
        };

        [ObservableProperty]
        private Axis[] _commonYAxes = new Axis[]
        {
            new Axis { TextSize = 11, Labeler = value => $"{value.ToString("N0", FrCulture)} DA" }
        };

        private List<(string Label, decimal Revenue, int SalesCount)> _cachedBestDaysWeekday = new();
        private List<(string Label, decimal Revenue, int SalesCount)> _cachedBestDaysDate = new();

        // ==================== PUBLIC COORDINATION METHODS ====================

        public (string StartDate, string EndDate, string Interval) GetCurrentDateRange()
        {
            var s = StartDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1);
            var e = EndDate ?? DateTime.Today;
            return (s.ToString("yyyy-MM-dd"), e.ToString("yyyy-MM-dd"), SelectedInterval);
        }

        public async Task EnsureInitializedAsync()
        {
            if (_isInitialized) return;
            _isInitialized = true;
            await InitializeAsync();
        }

        public void ResetState()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = null;
            Interlocked.Increment(ref _loadSequence);

            _isInitialized = false;
            _isFiltersLoaded = false;
            HasErrorMessage = false;
            ErrorMessage = string.Empty;
            LastUpdatedText = string.Empty;

            var today = DateTime.Today;
            StartDate = new DateTime(today.Year, today.Month, 1);
            EndDate = today;
            SelectedPreset = "ThisMonth";
            SelectedInterval = "day";
            SelectedDonutGrouping = "Marque";
            SelectedBestDaysMode = "Par Jour";

            Revenue = 0; SalesInvoiceCount = 0; SalesRemises = 0; SalesRetours = 0;
            SalesEncaisse = 0; SalesCredit = 0; SalesSubtitle = string.Empty;
            HasRevenueDelta = false; RevenueDeltaText = string.Empty;
            HasRevenueTarget = false; RevenueTargetRatio = string.Empty; RevenueTargetProgress = 0;

            NetProfit = 0; GrossMargin = 0; GrossMarginPercent = 0;
            ProfitSubtitle = "Marge Brute FIFO : 0,00 DA (0%)";
            HasProfitDelta = false; ProfitDeltaText = string.Empty;
            HasNetProfitTarget = false; NetProfitTargetRatio = string.Empty; NetProfitTargetProgress = 0; NetProfitTargetTooltip = string.Empty;

            Purchases = 0; PurchasesInvoiceCount = 0; PurchasesRemises = 0; PurchasesRetours = 0;
            PurchasesSubtitle = string.Empty;
            HasPurchasesDelta = false; PurchasesDeltaText = string.Empty;

            Expenses = 0; HasExpensesDelta = false; ExpensesDeltaText = string.Empty;
            StockValue = 0; CustomerDebts = 0; SupplierDebts = 0; Liquidity = 0;

            OpenDriverRegistersCount = 0; DueRemindersCount = 0;
            LowStockProductsCount = 0; OutOfStockProductsCount = 0;
            DeficitProductsCount = 0; DeficitUncostedCount = 0;

            AvailableWilayas.Clear();
            AvailableCommunes.Clear();
            AvailableCategories.Clear();
            DonutLegendItems.Clear();

            AnalyticsSeries = Array.Empty<ISeries>();
            DonutSeries = Array.Empty<ISeries>();
            TopClientsSeries = Array.Empty<ISeries>();
            TopProductsSeries = Array.Empty<ISeries>();
            BestDaysSeries = Array.Empty<ISeries>();
            _cachedBestDaysWeekday.Clear();
            _cachedBestDaysDate.Clear();

            HasLineChartData = false;
            HasDonutData = false;
            HasTopClientsData = false;
            HasTopProductsData = false;
            HasBestDaysData = false;
        }

        private async Task InitializeAsync()
        {
            await Task.WhenAll(LoadFiltersAsync(), LoadDashboardDataAsync());
        }

        private async Task LoadFiltersAsync()
        {
            if (_isFiltersLoaded) return;

            try
            {
                await _locationService.InitializeCacheAsync();
                var wilayasTask = _locationService.GetWilayasAsync();
                var categoriesTask = _supabaseService.GetCategoriesAsync();

                await Task.WhenAll(wilayasTask, categoriesTask);

                var wilayas = await wilayasTask;
                var categories = await categoriesTask;

                var allCommunes = new List<Commune>();
                foreach (var w in wilayas)
                {
                    var wCommunes = await _locationService.GetCommunesAsync(w.WilayaId);
                    allCommunes.AddRange(wCommunes);
                }

                AvailableWilayas = new ObservableCollection<SelectableItem<Wilaya>>(
                    wilayas.OrderBy(w => w.WilayaId)
                           .Select(w => new SelectableItem<Wilaya>(w, $"{w.WilayaId:00} - {w.WilayaNameLatin}")));

                AvailableCommunes = new ObservableCollection<SelectableItem<Commune>>(
                    allCommunes.OrderBy(c => c.CommuneNameLatin)
                               .Select(c => new SelectableItem<Commune>(c, c.CommuneNameLatin ?? string.Empty)));

                AvailableCategories = new ObservableCollection<SelectableItem<string>>(
                    categories.Where(c => !string.IsNullOrWhiteSpace(c.Name))
                              .Select(c => c.Name)
                              .Distinct(StringComparer.OrdinalIgnoreCase)
                              .OrderBy(n => n)
                              .Select(n => new SelectableItem<string>(n, n)));

                _isFiltersLoaded = true;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Dashboard LoadFiltersAsync error: {ex.Message}");
            }
        }

        // ==================== COMMANDS ====================

        [RelayCommand]
        private async Task LoadDashboardDataAsync()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;
            var seq = Interlocked.Increment(ref _loadSequence);

            IsLoading = true;
            HasErrorMessage = false;
            ErrorMessage = string.Empty;
            NotifyEmptyChartBindings();

            try
            {
                var start = StartDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1);
                var end = EndDate ?? DateTime.Today;
                if (end < start)
                {
                    (start, end) = (end, start);
                    StartDate = start;
                    EndDate = end;
                }

                var startStr = start.ToString("yyyy-MM-dd");
                var endStr = end.ToString("yyyy-MM-dd");

                var masterTask = _analyticsService.GetDashboardMasterKpiAsync(new Dictionary<string, object>
                {
                    { "p_start_date", startStr },
                    { "p_end_date", endStr }
                });

                var targetTask = _kpiTargetService.GetProratedTargetAsync("Revenue", start, end);
                var profitTargetTask = _kpiTargetService.GetProratedTargetAsync("NetProfit", start, end);
                var analyticsTask = FetchAnalyticsAsync(startStr, endStr);

                await Task.WhenAll(masterTask, targetTask, profitTargetTask, analyticsTask);

                if (ct.IsCancellationRequested || seq != _loadSequence) return;

                var masterResponse = await masterTask;
                if (string.IsNullOrWhiteSpace(masterResponse?.Content))
                {
                    throw new InvalidOperationException("Réponse vide du serveur pour get_dashboard_master_kpi.");
                }

                ApplyMasterKpiJson(masterResponse.Content, await targetTask, await profitTargetTask);

                var analyticsJson = await analyticsTask;
                if (!string.IsNullOrWhiteSpace(analyticsJson))
                {
                    ApplyAnalyticsJson(analyticsJson);
                }

                LastUpdatedText = $"Màj à {DateTime.Now:HH:mm}";
            }
            catch (OperationCanceledException)
            {
                // Superseded by a newer refresh request.
            }
            catch (Exception ex)
            {
                if (seq == _loadSequence)
                {
                    HasErrorMessage = true;
                    ErrorMessage = $"Erreur de chargement du tableau de bord : {ex.Message}";
                }
            }
            finally
            {
                if (seq == _loadSequence)
                {
                    IsLoading = false;
                    NotifyEmptyChartBindings();
                }
            }
        }

        [RelayCommand]
        private async Task SelectPresetRangeAsync(string preset)
        {
            var today = DateTime.Today;
            switch (preset)
            {
                case "Today":
                    StartDate = today;
                    EndDate = today;
                    SelectedInterval = "day";
                    break;
                case "7Days":
                    StartDate = today.AddDays(-6);
                    EndDate = today;
                    SelectedInterval = "day";
                    break;
                case "ThisMonth":
                    StartDate = new DateTime(today.Year, today.Month, 1);
                    EndDate = today;
                    SelectedInterval = "day";
                    break;
                case "LastMonth":
                    var prev = today.AddMonths(-1);
                    StartDate = new DateTime(prev.Year, prev.Month, 1);
                    EndDate = new DateTime(prev.Year, prev.Month, DateTime.DaysInMonth(prev.Year, prev.Month));
                    SelectedInterval = "day";
                    break;
            }

            SelectedPreset = preset;
            await LoadDashboardDataAsync();
        }

        [RelayCommand]
        private async Task ChangeIntervalAsync(string interval)
        {
            if (string.IsNullOrWhiteSpace(interval) || SelectedInterval == interval) return;
            SelectedInterval = interval;
            await ReloadAnalyticsOnlyAsync();
        }

        [RelayCommand]
        private async Task ChangeDonutGroupingAsync(string grouping)
        {
            if (string.IsNullOrWhiteSpace(grouping) || SelectedDonutGrouping == grouping) return;
            SelectedDonutGrouping = grouping;
            await ReloadAnalyticsOnlyAsync();
        }

        [RelayCommand]
        private void ChangeBestDaysMode(string mode)
        {
            if (string.IsNullOrWhiteSpace(mode) || SelectedBestDaysMode == mode) return;
            SelectedBestDaysMode = mode;
            RenderBestDaysChart();
        }

        [RelayCommand]
        private async Task ApplyFiltersAsync()
        {
            await ReloadAnalyticsOnlyAsync();
        }

        // ==================== NAVIGATION COMMANDS ====================

        [RelayCommand]
        private void NavigateToFinancialReport(string? targetTab)
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToFinancialReportCommand.Execute(targetTab);
            }
        }

        [RelayCommand]
        private void NavigateToOpenRegisters()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToCashRegistersCommand.Execute(null);
            }
        }

        [RelayCommand]
        private void NavigateToReminders()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToCollectionRemindersCommand.Execute(null);
            }
        }

        [RelayCommand]
        private void NavigateToLowStock()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToProductsCommand.Execute(null);
            }
        }

        [RelayCommand]
        private void OpenDeficitProducts()
        {
            if (!IsAdmin) return;
            var win = new StoreFlow.Desktop.Views.DeficitProductsWindow(_analyticsService);
            if (System.Windows.Application.Current?.MainWindow != null && System.Windows.Application.Current.MainWindow.IsVisible)
            {
                win.Owner = System.Windows.Application.Current.MainWindow;
            }
            win.ShowDialog();
        }

        // ==================== ANALYTICS & JSON PARSING ====================

        private async Task ReloadAnalyticsOnlyAsync()
        {
            var seq = Interlocked.Increment(ref _loadSequence);
            try
            {
                var (startStr, endStr, _) = GetCurrentDateRange();
                var json = await FetchAnalyticsAsync(startStr, endStr);
                if (seq == _loadSequence && !string.IsNullOrWhiteSpace(json))
                {
                    ApplyAnalyticsJson(json);
                }
            }
            catch (Exception ex)
            {
                if (seq == _loadSequence)
                {
                    HasErrorMessage = true;
                    ErrorMessage = $"Erreur lors de la mise à jour des graphiques : {ex.Message}";
                }
            }
        }

        private async Task<string?> FetchAnalyticsAsync(string startStr, string endStr)
        {
            var selectedWilayaIds = AvailableWilayas.Where(w => w.IsSelected).Select(w => w.Item.WilayaId).ToArray();
            var selectedCommuneIds = AvailableCommunes.Where(c => c.IsSelected).Select(c => c.Item.CommuneId).ToArray();
            var selectedCategories = AvailableCategories.Where(c => c.IsSelected).Select(c => c.Item).ToArray();

            // Treating "all selected" the same as "none selected" avoids excluding records with NULL wilaya/commune/category.
            bool filterWilayas = selectedWilayaIds.Length > 0 && selectedWilayaIds.Length < AvailableWilayas.Count;
            bool filterCommunes = selectedCommuneIds.Length > 0 && selectedCommuneIds.Length < AvailableCommunes.Count;
            bool filterCategories = selectedCategories.Length > 0 && selectedCategories.Length < AvailableCategories.Count;

            var parameters = new Dictionary<string, object>
            {
                { "p_start_date", startStr },
                { "p_end_date", endStr },
                { "p_interval", SelectedInterval },
                { "p_donut_grouping", SelectedDonutGrouping }
            };

            if (filterWilayas) parameters["p_target_wilayas"] = selectedWilayaIds;
            if (filterCommunes) parameters["p_target_communes"] = selectedCommuneIds;
            if (filterCategories) parameters["p_target_categories"] = selectedCategories;

            var response = await _analyticsService.GetDashboardAnalyticsAsync(parameters);
            return response?.Content;
        }

        private void ApplyMasterKpiJson(string json, decimal? proratedRevenueTarget, decimal? proratedProfitTarget)
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            // Sales
            var sales = root.TryGetProperty("sales", out var sEl) ? sEl : default;
            Revenue = ReadDecimal(sales, "net");
            SalesInvoiceCount = ReadInt(sales, "nb_factures");
            SalesRemises = ReadDecimal(sales, "remises");
            SalesRetours = ReadDecimal(sales, "retours");
            SalesEncaisse = ReadDecimal(sales, "encaisse");
            SalesCredit = ReadDecimal(sales, "credit");
            GrossMargin = ReadDecimal(sales, "marge_brute");
            GrossMarginPercent = Revenue > 0 ? Math.Round((GrossMargin / Revenue) * 100m, 1) : 0m;

            SalesSubtitle = $"{SalesInvoiceCount} facture{(SalesInvoiceCount > 1 ? "s" : "")} • Remises : {FormatCompactCurrency(SalesRemises)} • Retours : {FormatCompactCurrency(SalesRetours)}";

            (HasRevenueTarget, RevenueTargetRatio, RevenueTargetProgress, RevenueTargetTooltip) =
                ComputeTargetBadge(Revenue, proratedRevenueTarget);

            // Net Profit
            NetProfit = ReadDecimal(root, "net_profit");
            ProfitSubtitle = $"Marge Brute FIFO : {FormatCompactCurrency(GrossMargin)} ({GrossMarginPercent.ToString("0.#", FrCulture)}%)";

            (HasNetProfitTarget, NetProfitTargetRatio, NetProfitTargetProgress, NetProfitTargetTooltip) =
                ComputeTargetBadge(NetProfit, proratedProfitTarget);

            // Purchases
            var purch = root.TryGetProperty("purchases", out var pEl) ? pEl : default;
            Purchases = ReadDecimal(purch, "net");
            PurchasesInvoiceCount = ReadInt(purch, "nb_factures");
            PurchasesRemises = ReadDecimal(purch, "remises");
            PurchasesRetours = ReadDecimal(purch, "retours");
            PurchasesSubtitle = $"{PurchasesInvoiceCount} bon{(PurchasesInvoiceCount > 1 ? "s" : "")} • Remises : {FormatCompactCurrency(PurchasesRemises)} • Retours : {FormatCompactCurrency(PurchasesRetours)}";

            // Expenses & Live Snapshots
            Expenses = ReadDecimal(root, "expenses");
            StockValue = ReadDecimal(root, "stock_value");
            CustomerDebts = ReadDecimal(root, "customer_debts");
            SupplierDebts = ReadDecimal(root, "supplier_debts");
            Liquidity = ReadDecimal(root, "liquidity");

            // Previous Period (N vs N-1)
            var prev = root.TryGetProperty("previous_period", out var prevEl) ? prevEl : default;
            var prevRev = ReadDecimal(prev, "revenue");
            var prevProfit = ReadDecimal(prev, "net_profit");
            var prevPurch = ReadDecimal(prev, "purchases");
            var prevExp = ReadDecimal(prev, "expenses");

            (HasRevenueDelta, RevenueDeltaText, RevenueDeltaColor) = ComputeDelta(Revenue, prevRev, higherIsBetter: true);
            (HasProfitDelta, ProfitDeltaText, ProfitDeltaColor) = ComputeDelta(NetProfit, prevProfit, higherIsBetter: true);
            (HasPurchasesDelta, PurchasesDeltaText, PurchasesDeltaColor) = ComputeDelta(Purchases, prevPurch, higherIsBetter: true, neutralPositive: true);
            (HasExpensesDelta, ExpensesDeltaText, ExpensesDeltaColor) = ComputeDelta(Expenses, prevExp, higherIsBetter: false);

            // Operational Alerts
            var alerts = root.TryGetProperty("alerts", out var aEl) ? aEl : default;
            OpenDriverRegistersCount = ReadInt(alerts, "open_driver_registers");
            DueRemindersCount = ReadInt(alerts, "due_collection_reminders");
            LowStockProductsCount = ReadInt(alerts, "low_stock_products");
            OutOfStockProductsCount = ReadInt(alerts, "out_of_stock_products");
            DeficitProductsCount = ReadInt(alerts, "deficit_products_count");
            DeficitUncostedCount = ReadInt(alerts, "deficit_uncosted_count");
        }

        private void ApplyAnalyticsJson(string json)
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            BuildLineChart(root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default);
            BuildDonutChart(root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default);
            BuildTopClientsChart(root.TryGetProperty("top_clients", out var clientsEl) ? clientsEl : default);
            BuildTopProductsChart(root.TryGetProperty("top_products", out var prodEl) ? prodEl : default);

            _cachedBestDaysWeekday = ParseBestDaysList(root.TryGetProperty("best_days_by_weekday", out var wdEl) ? wdEl : default);
            _cachedBestDaysDate = ParseBestDaysList(root.TryGetProperty("best_days_by_date", out var dtEl) ? dtEl : default);
            RenderBestDaysChart();
        }

        private void BuildLineChart(JsonElement el)
        {
            if (el.ValueKind != JsonValueKind.Array || el.GetArrayLength() == 0)
            {
                AnalyticsSeries = Array.Empty<ISeries>();
                AnalyticsXAxes = new[] { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
                HasLineChartData = false;
                return;
            }

            var labels = new List<string>();
            var revVals = new List<decimal>();
            var profitVals = new List<decimal>();
            var expVals = new List<decimal>();

            foreach (var item in el.EnumerateArray())
            {
                var dateStr = ReadString(item, "date");
                labels.Add(FormatAxisDateLabel(dateStr, SelectedInterval));
                revVals.Add(ReadDecimal(item, "revenue"));
                profitVals.Add(ReadDecimal(item, "profit"));
                expVals.Add(ReadDecimal(item, "expenses"));
            }

            var cRev = SKColor.Parse("#3B82F6");
            var cProfit = SKColor.Parse("#10B981");
            var cExp = SKColor.Parse("#EF4444");

            AnalyticsSeries = new ISeries[]
            {
                new LineSeries<decimal>
                {
                    Name = "Chiffre d'Affaires",
                    Values = revVals,
                    Stroke = new SolidColorPaint(cRev, 2.5f),
                    Fill = new SolidColorPaint(cRev.WithAlpha(35)),
                    GeometrySize = revVals.Count <= 35 ? 6 : 0,
                    GeometryStroke = new SolidColorPaint(cRev, 2)
                },
                new LineSeries<decimal>
                {
                    Name = "Marge Brute",
                    Values = profitVals,
                    Stroke = new SolidColorPaint(cProfit, 2.5f),
                    Fill = new SolidColorPaint(cProfit.WithAlpha(30)),
                    GeometrySize = profitVals.Count <= 35 ? 6 : 0,
                    GeometryStroke = new SolidColorPaint(cProfit, 2)
                },
                new LineSeries<decimal>
                {
                    Name = "Dépenses",
                    Values = expVals,
                    Stroke = new SolidColorPaint(cExp, 2.0f),
                    Fill = null,
                    GeometrySize = expVals.Count <= 35 ? 5 : 0,
                    GeometryStroke = new SolidColorPaint(cExp, 2)
                }
            };

            AnalyticsXAxes = new[]
            {
                new Axis
                {
                    Labels = labels,
                    TextSize = 11,
                    MinStep = 1,
                    LabelsRotation = labels.Count > 12 ? -30 : 0
                }
            };

            HasLineChartData = true;
        }

        private void BuildDonutChart(JsonElement el)
        {
            var items = new List<(string Label, decimal Revenue)>();
            if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in el.EnumerateArray())
                {
                    var rev = ReadDecimal(item, "revenue");
                    if (rev > 0)
                    {
                        items.Add((ReadString(item, "label", "Autres"), rev));
                    }
                }
            }

            if (items.Count == 0)
            {
                DonutSeries = Array.Empty<ISeries>();
                DonutLegendItems = new ObservableCollection<DonutLegendItem>();
                HasDonutData = false;
                return;
            }

            var total = items.Sum(x => x.Revenue);
            var series = new List<ISeries>();
            var legend = new ObservableCollection<DonutLegendItem>();

            for (int i = 0; i < items.Count; i++)
            {
                var hex = PaletteHex[i % PaletteHex.Length];
                var skColor = SKColor.Parse(hex);
                var (label, rev) = items[i];
                var pct = total > 0 ? Math.Round((rev / total) * 100m, 1) : 0m;

                series.Add(new PieSeries<decimal>
                {
                    Name = label,
                    Values = new[] { rev },
                    InnerRadius = 56,
                    Fill = new SolidColorPaint(skColor),
                    DataLabelsSize = 11,
                    DataLabelsPaint = new SolidColorPaint(SKColors.White),
                    DataLabelsPosition = PolarLabelsPosition.Middle,
                    DataLabelsFormatter = _ => pct >= 8 ? $"{pct:0}%" : string.Empty
                });

                legend.Add(new DonutLegendItem
                {
                    Label = label,
                    ColorHex = hex,
                    FormattedRevenue = FormatCompactCurrency(rev),
                    PercentageText = $"{pct.ToString("0.#", FrCulture)}%"
                });
            }

            DonutSeries = series.ToArray();
            DonutLegendItems = legend;
            HasDonutData = true;
        }

        private void BuildTopClientsChart(JsonElement el)
        {
            var items = new List<(string Label, decimal Revenue, decimal Debt)>();
            if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in el.EnumerateArray())
                {
                    items.Add((
                        TruncateLabel(ReadString(item, "label", "Client"), 24),
                        ReadDecimal(item, "revenue"),
                        ReadDecimal(item, "debt")));
                }
            }

            if (items.Count == 0)
            {
                TopClientsSeries = Array.Empty<ISeries>();
                TopClientsYAxes = new[] { new Axis { Labels = Array.Empty<string>(), IsInverted = true } };
                HasTopClientsData = false;
                return;
            }

            TopClientsSeries = new ISeries[]
            {
                new RowSeries<decimal>
                {
                    Name = "Chiffre d'Affaires",
                    Values = items.Select(x => x.Revenue).ToArray(),
                    Fill = new SolidColorPaint(SKColor.Parse("#06B6D4")),
                    MaxBarWidth = 22
                },
                new RowSeries<decimal>
                {
                    Name = "Dette Actuelle",
                    Values = items.Select(x => x.Debt).ToArray(),
                    Fill = new SolidColorPaint(SKColor.Parse("#EF4444")),
                    MaxBarWidth = 22
                }
            };

            TopClientsYAxes = new[]
            {
                new Axis
                {
                    Labels = items.Select(x => x.Label).ToArray(),
                    TextSize = 11,
                    IsInverted = true,
                    MinStep = 1,
                    MinLimit = -0.5,
                    MaxLimit = Math.Max(1.5, items.Count - 0.5)
                }
            };

            HasTopClientsData = true;
        }

        private void BuildTopProductsChart(JsonElement el)
        {
            var items = new List<(string Label, decimal Revenue, decimal Profit)>();
            if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in el.EnumerateArray())
                {
                    items.Add((
                        TruncateLabel(ReadString(item, "label", "Produit"), 26),
                        ReadDecimal(item, "revenue"),
                        ReadDecimal(item, "profit")));
                }
            }

            if (items.Count == 0)
            {
                TopProductsSeries = Array.Empty<ISeries>();
                TopProductsYAxes = new[] { new Axis { Labels = Array.Empty<string>(), IsInverted = true } };
                HasTopProductsData = false;
                return;
            }

            TopProductsSeries = new ISeries[]
            {
                new RowSeries<decimal>
                {
                    Name = "Chiffre d'Affaires",
                    Values = items.Select(x => x.Revenue).ToArray(),
                    Fill = new SolidColorPaint(SKColor.Parse("#4F46E5")),
                    MaxBarWidth = 22
                },
                new RowSeries<decimal>
                {
                    Name = "Marge / Bénéfice",
                    Values = items.Select(x => x.Profit).ToArray(),
                    Fill = new SolidColorPaint(SKColor.Parse("#10B981")),
                    MaxBarWidth = 22
                }
            };

            TopProductsYAxes = new[]
            {
                new Axis
                {
                    Labels = items.Select(x => x.Label).ToArray(),
                    TextSize = 11,
                    IsInverted = true,
                    MinStep = 1,
                    MinLimit = -0.5,
                    MaxLimit = Math.Max(1.5, items.Count - 0.5)
                }
            };

            HasTopProductsData = true;
        }

        private void RenderBestDaysChart()
        {
            var source = IsBestDaysByWeekday ? _cachedBestDaysWeekday : _cachedBestDaysDate;
            if (source.Count == 0)
            {
                BestDaysSeries = Array.Empty<ISeries>();
                BestDaysXAxes = new[] { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
                HasBestDaysData = false;
                return;
            }

            BestDaysSeries = new ISeries[]
            {
                new ColumnSeries<decimal>
                {
                    Name = "Chiffre d'Affaires",
                    Values = source.Select(x => x.Revenue).ToArray(),
                    Fill = new SolidColorPaint(SKColor.Parse("#F59E0B")),
                    MaxBarWidth = 36
                }
            };

            BestDaysXAxes = new[]
            {
                new Axis
                {
                    Labels = source.Select(x => x.Label).ToArray(),
                    TextSize = 11,
                    MinStep = 1
                }
            };

            HasBestDaysData = true;
        }

        // ==================== HELPERS ====================

        private static List<(string Label, decimal Revenue, int SalesCount)> ParseBestDaysList(JsonElement el)
        {
            var list = new List<(string, decimal, int)>();
            if (el.ValueKind != JsonValueKind.Array) return list;

            foreach (var item in el.EnumerateArray())
            {
                list.Add((
                    ReadString(item, "label"),
                    ReadDecimal(item, "revenue"),
                    ReadInt(item, "sales_count")));
            }
            return list;
        }

        private static (bool HasTarget, string RatioText, double Progress, string Tooltip) ComputeTargetBadge(
            decimal actual,
            decimal? proratedTarget)
        {
            if (!proratedTarget.HasValue || proratedTarget.Value <= 0)
            {
                return (false, string.Empty, 0, string.Empty);
            }

            var pct = (actual / proratedTarget.Value) * 100m;
            var clamped = (double)Math.Min(Math.Max(pct, 0m), 100m);
            return (
                true,
                $"{Math.Round(pct, 0):0}% obj.",
                clamped,
                $"Objectif proratisé : {FormatCurrency(proratedTarget.Value)}");
        }

        private static (bool HasDelta, string Text, string Color) ComputeDelta(
            decimal current,
            decimal previous,
            bool higherIsBetter,
            bool neutralPositive = false)
        {
            if (previous == 0 && current == 0)
            {
                return (false, string.Empty, "#64748B");
            }

            if (previous == 0)
            {
                var color = neutralPositive ? "#3B82F6" : (higherIsBetter ? "#10B981" : "#EF4444");
                return (true, "Nouveau vs P-1", color);
            }

            var pct = Math.Round(((current - previous) / Math.Abs(previous)) * 100m, 1);
            var prefix = pct >= 0 ? "▲ +" : "▼ ";
            var text = $"{prefix}{pct.ToString("0.#", FrCulture)}% vs P-1";

            string badgeColor;
            if (pct == 0)
            {
                badgeColor = "#64748B";
            }
            else if (neutralPositive)
            {
                badgeColor = pct > 0 ? "#3B82F6" : "#64748B";
            }
            else
            {
                bool isFavorable = higherIsBetter ? pct > 0 : pct < 0;
                badgeColor = isFavorable ? "#10B981" : "#EF4444";
            }

            return (true, text, badgeColor);
        }

        private static string FormatAxisDateLabel(string rawDate, string interval)
        {
            if (!DateTime.TryParse(rawDate, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var dt))
            {
                return rawDate;
            }

            return interval switch
            {
                "month" => dt.ToString("MMM yyyy", FrCulture),
                "year" => dt.ToString("yyyy", FrCulture),
                _ => dt.ToString("dd/MM", FrCulture)
            };
        }

        private static string TruncateLabel(string text, int maxLen)
            => string.IsNullOrEmpty(text) || text.Length <= maxLen
                ? text
                : text.Substring(0, maxLen - 1) + "…";

        private static string FormatCurrency(decimal amount)
            => $"{amount.ToString("N2", FrCulture)} DA";

        private static string FormatCompactCurrency(decimal amount)
            => $"{amount.ToString("N0", FrCulture)} DA";

        private void NotifyEmptyChartBindings()
        {
            OnPropertyChanged(nameof(ShowLineChartEmpty));
            OnPropertyChanged(nameof(ShowDonutEmpty));
            OnPropertyChanged(nameof(ShowTopClientsEmpty));
            OnPropertyChanged(nameof(ShowTopProductsEmpty));
            OnPropertyChanged(nameof(ShowBestDaysEmpty));
        }

        private static decimal ReadDecimal(JsonElement element, string propertyName)
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propertyName, out var prop))
                return 0m;

            return prop.ValueKind switch
            {
                JsonValueKind.Number => prop.TryGetDecimal(out var d) ? d : (decimal)prop.GetDouble(),
                JsonValueKind.String => decimal.TryParse(prop.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var parsed) ? parsed : 0m,
                _ => 0m
            };
        }

        private static int ReadInt(JsonElement element, string propertyName)
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propertyName, out var prop))
                return 0;

            return prop.ValueKind switch
            {
                JsonValueKind.Number => prop.TryGetInt32(out var i) ? i : (int)Math.Round(prop.GetDouble()),
                JsonValueKind.String => int.TryParse(prop.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var parsed) ? parsed : 0,
                _ => 0
            };
        }

        private static string ReadString(JsonElement element, string propertyName, string fallback = "")
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propertyName, out var prop))
                return fallback;

            return prop.ValueKind == JsonValueKind.String
                ? (prop.GetString() ?? fallback)
                : fallback;
        }
    }
}
