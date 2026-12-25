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

    public class DriverPerformanceItem
    {
        public string DriverName { get; set; } = string.Empty;
        public string FormattedCaNet { get; set; } = "0 DA";
        public string FormattedEncaissements { get; set; } = "0 DA";
        public string CollectionRateText { get; set; } = "0%";
        public string ReturnsRateText { get; set; } = "0%";
        public string InvoicesText { get; set; } = "0 fact.";
        public string CollectionBadgeBg { get; set; } = "#EEF2FF";
        public string CollectionBadgeFg { get; set; } = "#4338CA";
        public string ReturnsBadgeFg { get; set; } = "#64748B";
    }

    public class MarginRiskProductItem
    {
        public string Label { get; set; } = string.Empty;
        public decimal Revenue { get; set; }
        public decimal Profit { get; set; }
        public decimal MarginPct { get; set; }
        public string FormattedRevenue { get; set; } = "0 DA";
        public string FormattedProfit { get; set; } = "0 DA";
        public string MarginPctText { get; set; } = "0%";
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
        public bool IsPresetThisYear => SelectedPreset == "ThisYear";

        partial void OnSelectedPresetChanged(string value)
        {
            OnPropertyChanged(nameof(IsPresetToday));
            OnPropertyChanged(nameof(IsPreset7Days));
            OnPropertyChanged(nameof(IsPresetThisMonth));
            OnPropertyChanged(nameof(IsPresetLastMonth));
            OnPropertyChanged(nameof(IsPresetThisYear));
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
        [ObservableProperty] private int _pendingOrdersCount;
        [ObservableProperty] private decimal _pendingOrdersAmount;
        [ObservableProperty] private int _openDevisCount;
        [ObservableProperty] private decimal _openDevisAmount;
        [ObservableProperty] private int _openBonsCommandeCount;
        [ObservableProperty] private decimal _openBonsCommandeAmount;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool HasOpenDriverRegisters => OpenDriverRegistersCount > 0;
        public bool HasDueReminders => DueRemindersCount > 0;
        public bool HasLowStockProducts => LowStockProductsCount > 0;
        public bool HasOutOfStockProducts => OutOfStockProductsCount > 0;
        public bool HasDeficitProducts => IsAdmin && DeficitProductsCount > 0;
        public bool HasPipelineAlerts => PendingOrdersCount > 0 || OpenDevisCount > 0;
        public bool HasOpenBonsCommande => OpenBonsCommandeCount > 0;
        public bool HasAnyAlerts => HasOpenDriverRegisters || HasDueReminders || HasLowStockProducts || HasOutOfStockProducts || HasDeficitProducts || HasPipelineAlerts || HasOpenBonsCommande;
        public bool AllClearAlerts => !HasAnyAlerts && !IsLoading && !HasErrorMessage;

        public string OpenBonsCommandeLabel => OpenBonsCommandeCount == 1
            ? $"1 BC Frs ouvert ({FormatCompactCurrency(OpenBonsCommandeAmount)})"
            : $"{OpenBonsCommandeCount} BC Frs ouverts ({FormatCompactCurrency(OpenBonsCommandeAmount)})";

        public string PipelineAlertsLabel
        {
            get
            {
                if (PendingOrdersCount > 0 && OpenDevisCount > 0)
                    return $"{PendingOrdersCount} cmd(s) mobile • {OpenDevisCount} devis ouvert(s)";
                if (PendingOrdersCount > 0)
                    return PendingOrdersCount == 1
                        ? "1 commande mobile en attente"
                        : $"{PendingOrdersCount} commandes mobile en attente";
                return OpenDevisCount == 1
                    ? "1 devis client ouvert"
                    : $"{OpenDevisCount} devis clients ouverts";
            }
        }

        public string PipelineAlertsTooltip =>
            $"Commandes mobile en attente : {FormatCompactCurrency(PendingOrdersAmount)} • Devis ouverts : {FormatCompactCurrency(OpenDevisAmount)}";

        public string OpenDriverRegistersLabel => OpenDriverRegistersCount == 1
            ? "1 caisse livreur ouverte"
            : $"{OpenDriverRegistersCount} caisses livreurs ouvertes";

        public string DueRemindersLabel => DueRemindersCount == 1
            ? "1 relance due aujourd'hui"
            : $"{DueRemindersCount} relances dues aujourd'hui";

        public string LowStockProductsLabel => LowStockProductsCount == 1
            ? "1 stock bas (<= min)"
            : $"{LowStockProductsCount} stocks bas (<= min)";

        public string OutOfStockProductsLabel => OutOfStockProductsCount == 1
            ? "1 rupture de stock"
            : $"{OutOfStockProductsCount} ruptures de stock";

        public string DeficitProductsLabel => DeficitUncostedCount > 0
            ? $"{DeficitProductsCount} déficit(s) FIFO ({DeficitUncostedCount} sans coût)"
            : $"{DeficitProductsCount} déficit(s) FIFO (< 0)";

        partial void OnOpenDriverRegistersCountChanged(int value) => NotifyAlertProperties();
        partial void OnDueRemindersCountChanged(int value) => NotifyAlertProperties();
        partial void OnLowStockProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnOutOfStockProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnDeficitProductsCountChanged(int value) => NotifyAlertProperties();
        partial void OnDeficitUncostedCountChanged(int value) => NotifyAlertProperties();
        partial void OnPendingOrdersCountChanged(int value) => NotifyAlertProperties();
        partial void OnPendingOrdersAmountChanged(decimal value) => NotifyAlertProperties();
        partial void OnOpenDevisCountChanged(int value) => NotifyAlertProperties();
        partial void OnOpenDevisAmountChanged(decimal value) => NotifyAlertProperties();
        partial void OnOpenBonsCommandeCountChanged(int value) => NotifyAlertProperties();
        partial void OnOpenBonsCommandeAmountChanged(decimal value) => NotifyAlertProperties();
        partial void OnIsLoadingChanged(bool value) => OnPropertyChanged(nameof(AllClearAlerts));
        partial void OnHasErrorMessageChanged(bool value) => OnPropertyChanged(nameof(AllClearAlerts));

        private void NotifyAlertProperties()
        {
            OnPropertyChanged(nameof(HasOpenDriverRegisters));
            OnPropertyChanged(nameof(HasDueReminders));
            OnPropertyChanged(nameof(HasLowStockProducts));
            OnPropertyChanged(nameof(HasOutOfStockProducts));
            OnPropertyChanged(nameof(HasDeficitProducts));
            OnPropertyChanged(nameof(HasPipelineAlerts));
            OnPropertyChanged(nameof(HasOpenBonsCommande));
            OnPropertyChanged(nameof(HasAnyAlerts));
            OnPropertyChanged(nameof(AllClearAlerts));
            OnPropertyChanged(nameof(OpenDriverRegistersLabel));
            OnPropertyChanged(nameof(DueRemindersLabel));
            OnPropertyChanged(nameof(LowStockProductsLabel));
            OnPropertyChanged(nameof(OutOfStockProductsLabel));
            OnPropertyChanged(nameof(DeficitProductsLabel));
            OnPropertyChanged(nameof(PipelineAlertsLabel));
            OnPropertyChanged(nameof(PipelineAlertsTooltip));
            OnPropertyChanged(nameof(OpenBonsCommandeLabel));
        }

        // ==================== KPI CARDS (8 EXECUTIVE METRICS) ====================

        // Card 1: Revenue
        [ObservableProperty] private decimal _revenue;
        [ObservableProperty] private int _salesInvoiceCount;
        [ObservableProperty] private decimal _salesRemises;
        [ObservableProperty] private decimal _salesRetours;
        [ObservableProperty] private decimal _salesEncaisse;
        [ObservableProperty] private decimal _salesCredit;
        [ObservableProperty] private decimal _salesCollectionRatePercent;
        [ObservableProperty] private string _salesSubtitle = "Encaissé 0% • Crédit 0 DA";
        [ObservableProperty] private string _salesTooltip = "Aucune vente sur la période";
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
        [ObservableProperty] private decimal _netMarginPercent;
        [ObservableProperty] private string _netMarginBadgeText = "Marge Nette 0%";
        [ObservableProperty] private string _profitSubtitle = "Marge Brute FIFO : 0 DA (0%)";
        [ObservableProperty] private string _profitDeltaText = string.Empty;
        [ObservableProperty] private string _profitDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasProfitDelta;
        [ObservableProperty] private bool _hasNetProfitTarget;
        [ObservableProperty] private string _netProfitTargetRatio = string.Empty;
        [ObservableProperty] private string _netProfitTargetTooltip = string.Empty;
        [ObservableProperty] private double _netProfitTargetProgress;

        // Card 3: Purchases
        [ObservableProperty] private decimal _purchases;
        [ObservableProperty] private decimal _purchasesBrut;
        [ObservableProperty] private int _purchasesInvoiceCount;
        [ObservableProperty] private decimal _purchasesRemises;
        [ObservableProperty] private decimal _purchasesRetours;
        [ObservableProperty] private decimal _purchasesPaid;
        [ObservableProperty] private decimal _purchasesUnpaid;
        [ObservableProperty] private decimal _purchasesSettledRatePercent;
        [ObservableProperty] private decimal _purchasesReturnsRatePercent;
        [ObservableProperty] private string _purchasesSettledBadgeText = "Réglé 0%";
        [ObservableProperty] private string _purchasesSettledBadgeBg = "#ECFDF5";
        [ObservableProperty] private string _purchasesSettledBadgeFg = "#047857";
        [ObservableProperty] private string _purchasesReturnsBadgeText = "Retours 0%";
        [ObservableProperty] private string _purchasesReturnsBadgeBg = "#F1F5F9";
        [ObservableProperty] private string _purchasesReturnsBadgeFg = "#64748B";
        [ObservableProperty] private string _purchasesSubtitle = "Payé 0 DA • Crédit Frs 0 DA";
        [ObservableProperty] private string _purchasesTooltip = "Aucun achat sur la période";
        [ObservableProperty] private string _purchasesDeltaText = string.Empty;
        [ObservableProperty] private string _purchasesDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasPurchasesDelta;

        // Card 4: Expenses & P&L Variances
        [ObservableProperty] private decimal _expenses;
        [ObservableProperty] private decimal _pnlNonCashExpenses;
        [ObservableProperty] private string _expensesSubtitle = "Charges d'exploitation décaissées";
        [ObservableProperty] private string _expensesDeltaText = string.Empty;
        [ObservableProperty] private string _expensesDeltaColor = "#64748B";
        [ObservableProperty] private bool _hasExpensesDelta;

        // Cards 5-8: Live Snapshots + Header BFR Net
        [ObservableProperty] private decimal _stockValue;
        [ObservableProperty] private long _stockTotalUnits;
        [ObservableProperty] private decimal _stockRetailValue;
        [ObservableProperty] private string _stockSubtitle = "Valorisation FIFO actuelle";

        [ObservableProperty] private decimal _customerDebts;
        [ObservableProperty] private decimal _customerOverdue30;
        [ObservableProperty] private decimal _dsoDays;
        [ObservableProperty] private string _customerDebtsSubtitle = "Encours à recouvrer";

        [ObservableProperty] private decimal _supplierDebts;
        [ObservableProperty] private decimal _supplierOverdue30;
        [ObservableProperty] private decimal _supplierOverdue60;
        [ObservableProperty] private decimal _supplierAdvanceCredit;
        [ObservableProperty] private decimal _dpoDays;
        [ObservableProperty] private string _supplierDebtsSubtitle = "Reste à régler aux fournisseurs";
        [ObservableProperty] private string _supplierDebtsTooltip = "Reste à régler aux fournisseurs";

        [ObservableProperty] private decimal _liquidity;
        [ObservableProperty] private decimal _adminLiquidity;
        [ObservableProperty] private decimal _driversLiquidity;
        [ObservableProperty] private string _liquiditySubtitle = "Trésorerie totale disponible";

        [ObservableProperty] private decimal _workingCapital;
        [ObservableProperty] private string _workingCapitalColor = "#34D399";

        public string FormattedRevenue => FormatCurrency(Revenue);
        public string FormattedNetProfit => FormatCurrency(NetProfit);
        public string FormattedPurchases => FormatCurrency(Purchases);
        public string FormattedExpenses => FormatCurrency(Expenses);
        public string FormattedStockValue => FormatCurrency(StockValue);
        public string FormattedCustomerDebts => FormatCurrency(CustomerDebts);
        public string FormattedSupplierDebts => FormatCurrency(SupplierDebts);
        public string FormattedLiquidity => FormatCurrency(Liquidity);
        public string FormattedWorkingCapital => FormatCompactCurrency(WorkingCapital);

        partial void OnRevenueChanged(decimal value) => OnPropertyChanged(nameof(FormattedRevenue));
        partial void OnNetProfitChanged(decimal value) => OnPropertyChanged(nameof(FormattedNetProfit));
        partial void OnPurchasesChanged(decimal value) => OnPropertyChanged(nameof(FormattedPurchases));
        partial void OnExpensesChanged(decimal value) => OnPropertyChanged(nameof(FormattedExpenses));
        partial void OnStockValueChanged(decimal value) => OnPropertyChanged(nameof(FormattedStockValue));
        partial void OnCustomerDebtsChanged(decimal value) => OnPropertyChanged(nameof(FormattedCustomerDebts));
        partial void OnSupplierDebtsChanged(decimal value) => OnPropertyChanged(nameof(FormattedSupplierDebts));
        partial void OnLiquidityChanged(decimal value) => OnPropertyChanged(nameof(FormattedLiquidity));
        partial void OnWorkingCapitalChanged(decimal value) => OnPropertyChanged(nameof(FormattedWorkingCapital));

        // ==================== FILTER STATE ====================

        [ObservableProperty] private ObservableCollection<SelectableItem<Wilaya>> _availableWilayas = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<Commune>> _availableCommunes = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<string>> _availableCategories = new();

        [ObservableProperty] private string _selectedDonutGrouping = "Marque";
        [ObservableProperty] private bool _showCollectionsSeries;
        [ObservableProperty] private string _selectedProductsChartMode = "Top";
        [ObservableProperty] private string _selectedPartiesChartMode = "Clients";

        public bool IsDonutByBrand => SelectedDonutGrouping == "Marque";
        public bool IsDonutByCategory => SelectedDonutGrouping == "Catégorie";
        public bool IsDonutByWilaya => SelectedDonutGrouping == "Wilaya";
        public bool IsDonutByClient => SelectedDonutGrouping == "Client";
        public bool IsProductsTopMode => SelectedProductsChartMode == "Top";
        public bool IsProductsRiskMode => SelectedProductsChartMode == "Risk";
        public bool IsPartiesClientsMode => SelectedPartiesChartMode == "Clients";
        public bool IsPartiesSuppliersMode => SelectedPartiesChartMode == "Suppliers";
        public string PartiesChartTitle => IsPartiesSuppliersMode ? "Top 5 Fournisseurs" : "Top 5 Clients";
        public string PartiesChartSubtitle => IsPartiesSuppliersMode
            ? "Achats nets, part % & dette actuelle"
            : "CA réalisé vs dette actuelle";
        public string PartiesEmptyText => IsPartiesSuppliersMode
            ? "Aucun fournisseur trouvé pour ces critères"
            : "Aucun client trouvé pour ces critères";

        partial void OnSelectedDonutGroupingChanged(string value)
        {
            OnPropertyChanged(nameof(IsDonutByBrand));
            OnPropertyChanged(nameof(IsDonutByCategory));
            OnPropertyChanged(nameof(IsDonutByWilaya));
            OnPropertyChanged(nameof(IsDonutByClient));
        }

        partial void OnShowCollectionsSeriesChanged(bool value) => RenderLineChart();

        partial void OnSelectedProductsChartModeChanged(string value)
        {
            OnPropertyChanged(nameof(IsProductsTopMode));
            OnPropertyChanged(nameof(IsProductsRiskMode));
            RenderProductsChart();
        }

        partial void OnSelectedPartiesChartModeChanged(string value)
        {
            OnPropertyChanged(nameof(IsPartiesClientsMode));
            OnPropertyChanged(nameof(IsPartiesSuppliersMode));
            OnPropertyChanged(nameof(PartiesChartTitle));
            OnPropertyChanged(nameof(PartiesChartSubtitle));
            OnPropertyChanged(nameof(PartiesEmptyText));
            RenderTopPartiesChart();
        }

        // ==================== CHARTS, SCOREBOARD & EMPTY STATES ====================

        [ObservableProperty] private ISeries[] _analyticsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ISeries[] _donutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<DonutLegendItem> _donutLegendItems = new();
        [ObservableProperty] private ISeries[] _topClientsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ISeries[] _topProductsSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<DriverPerformanceItem> _driverPerformanceList = new();
        [ObservableProperty] private ObservableCollection<MarginRiskProductItem> _marginRiskProductsList = new();
        [ObservableProperty] private int _deadStock90dCount;

        [ObservableProperty] private bool _hasLineChartData;
        [ObservableProperty] private bool _hasDonutData;
        [ObservableProperty] private bool _hasTopClientsData;
        [ObservableProperty] private bool _hasTopProductsData;
        [ObservableProperty] private bool _hasDriverPerformanceData;

        public bool ShowLineChartEmpty => !HasLineChartData && !IsLoading;
        public bool ShowDonutEmpty => !HasDonutData && !IsLoading;
        public bool ShowTopClientsEmpty => !HasTopClientsData && !IsLoading;
        public bool ShowTopProductsEmpty => !HasTopProductsData && !IsLoading;
        public bool ShowDriverPerformanceEmpty => !HasDriverPerformanceData && !IsLoading;
        public bool HasMarginRiskProducts => MarginRiskProductsList.Count > 0;
        public bool MarginRiskAllClear => !HasMarginRiskProducts && !IsLoading;
        public bool HasDeadStock90d => DeadStock90dCount > 0;
        public string DeadStock90dLabel => DeadStock90dCount == 1
            ? "1 SKU dormant (> 90j)"
            : $"{DeadStock90dCount} SKUs dormants (> 90j)";
        public string MarginRiskBadgeLabel => HasMarginRiskProducts
            ? $"{MarginRiskProductsList.Count} alerte(s) marge"
            : "Marges saines";

        partial void OnHasLineChartDataChanged(bool value) => OnPropertyChanged(nameof(ShowLineChartEmpty));
        partial void OnHasDonutDataChanged(bool value) => OnPropertyChanged(nameof(ShowDonutEmpty));
        partial void OnHasTopClientsDataChanged(bool value) => OnPropertyChanged(nameof(ShowTopClientsEmpty));
        partial void OnHasTopProductsDataChanged(bool value) => OnPropertyChanged(nameof(ShowTopProductsEmpty));
        partial void OnHasDriverPerformanceDataChanged(bool value) => OnPropertyChanged(nameof(ShowDriverPerformanceEmpty));
        partial void OnDeadStock90dCountChanged(int value)
        {
            OnPropertyChanged(nameof(HasDeadStock90d));
            OnPropertyChanged(nameof(DeadStock90dLabel));
        }

        [ObservableProperty]
        private Axis[] _analyticsXAxes = new Axis[]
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

        private readonly List<(string Label, decimal Revenue, decimal Profit, decimal Expenses, decimal Collections)> _cachedLinePoints = new();
        private readonly List<(string Label, decimal Revenue, decimal Debt)> _cachedTopClients = new();
        private readonly List<(string Label, decimal NetPurchases, decimal Debt, decimal SharePct)> _cachedTopSuppliers = new();
        private readonly List<(string Label, decimal Revenue, decimal Profit)> _cachedTopProducts = new();
        private readonly List<(string Label, decimal Revenue, decimal Profit)> _cachedMarginRiskTopProducts = new();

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
            ShowCollectionsSeries = false;
            SelectedProductsChartMode = "Top";
            SelectedPartiesChartMode = "Clients";

            Revenue = 0; SalesInvoiceCount = 0; SalesRemises = 0; SalesRetours = 0;
            SalesEncaisse = 0; SalesCredit = 0; SalesCollectionRatePercent = 0;
            SalesSubtitle = "Encaissé 0% • Crédit 0 DA"; SalesTooltip = string.Empty;
            HasRevenueDelta = false; RevenueDeltaText = string.Empty;
            HasRevenueTarget = false; RevenueTargetRatio = string.Empty; RevenueTargetProgress = 0;

            NetProfit = 0; GrossMargin = 0; GrossMarginPercent = 0;
            NetMarginPercent = 0; NetMarginBadgeText = "Marge Nette 0%";
            ProfitSubtitle = "Marge Brute FIFO : 0 DA (0%)";
            HasProfitDelta = false; ProfitDeltaText = string.Empty;
            HasNetProfitTarget = false; NetProfitTargetRatio = string.Empty; NetProfitTargetProgress = 0; NetProfitTargetTooltip = string.Empty;

            Purchases = 0; PurchasesBrut = 0; PurchasesInvoiceCount = 0; PurchasesRemises = 0; PurchasesRetours = 0;
            PurchasesPaid = 0; PurchasesUnpaid = 0;
            PurchasesSettledRatePercent = 0; PurchasesReturnsRatePercent = 0;
            PurchasesSettledBadgeText = "Réglé 0%"; PurchasesSettledBadgeBg = "#ECFDF5"; PurchasesSettledBadgeFg = "#047857";
            PurchasesReturnsBadgeText = "Retours 0%"; PurchasesReturnsBadgeBg = "#F1F5F9"; PurchasesReturnsBadgeFg = "#64748B";
            PurchasesSubtitle = "Payé 0 DA • Crédit Frs 0 DA"; PurchasesTooltip = string.Empty;
            HasPurchasesDelta = false; PurchasesDeltaText = string.Empty;

            Expenses = 0; PnlNonCashExpenses = 0;
            ExpensesSubtitle = "Charges d'exploitation décaissées";
            HasExpensesDelta = false; ExpensesDeltaText = string.Empty;
            StockValue = 0; StockTotalUnits = 0; StockRetailValue = 0; StockSubtitle = "Valorisation FIFO actuelle";
            CustomerDebts = 0; CustomerOverdue30 = 0; DsoDays = 0; CustomerDebtsSubtitle = "Encours à recouvrer";
            SupplierDebts = 0; SupplierOverdue30 = 0; SupplierOverdue60 = 0; SupplierAdvanceCredit = 0; DpoDays = 0;
            SupplierDebtsSubtitle = "Reste à régler aux fournisseurs";
            SupplierDebtsTooltip = "Reste à régler aux fournisseurs";
            Liquidity = 0; AdminLiquidity = 0; DriversLiquidity = 0; LiquiditySubtitle = "Trésorerie totale disponible";
            WorkingCapital = 0; WorkingCapitalColor = "#34D399";

            OpenDriverRegistersCount = 0; DueRemindersCount = 0;
            LowStockProductsCount = 0; OutOfStockProductsCount = 0;
            DeficitProductsCount = 0; DeficitUncostedCount = 0;
            PendingOrdersCount = 0; PendingOrdersAmount = 0;
            OpenDevisCount = 0; OpenDevisAmount = 0;
            OpenBonsCommandeCount = 0; OpenBonsCommandeAmount = 0;

            AvailableWilayas.Clear();
            AvailableCommunes.Clear();
            AvailableCategories.Clear();
            DonutLegendItems.Clear();

            AnalyticsSeries = Array.Empty<ISeries>();
            DonutSeries = Array.Empty<ISeries>();
            TopClientsSeries = Array.Empty<ISeries>();
            TopProductsSeries = Array.Empty<ISeries>();
            DriverPerformanceList.Clear();
            MarginRiskProductsList.Clear();
            DeadStock90dCount = 0;
            _cachedLinePoints.Clear();
            _cachedTopClients.Clear();
            _cachedTopSuppliers.Clear();
            _cachedTopProducts.Clear();
            _cachedMarginRiskTopProducts.Clear();

            HasLineChartData = false;
            HasDonutData = false;
            HasTopClientsData = false;
            HasTopProductsData = false;
            HasDriverPerformanceData = false;
            OnPropertyChanged(nameof(HasMarginRiskProducts));
            OnPropertyChanged(nameof(MarginRiskAllClear));
            OnPropertyChanged(nameof(MarginRiskBadgeLabel));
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

                var analyticsTask = FetchAnalyticsAsync(startStr, endStr);
                var driversTask = _analyticsService.GetDriverPerformanceSummaryAsync(start, end);

                await Task.WhenAll(masterTask, analyticsTask, driversTask);

                if (ct.IsCancellationRequested || seq != _loadSequence) return;

                var masterResponse = await masterTask;
                if (string.IsNullOrWhiteSpace(masterResponse?.Content))
                {
                    throw new InvalidOperationException("Réponse vide du serveur pour get_dashboard_master_kpi.");
                }

                ApplyMasterKpiJson(masterResponse.Content);

                var analyticsJson = await analyticsTask;
                if (!string.IsNullOrWhiteSpace(analyticsJson))
                {
                    ApplyAnalyticsJson(analyticsJson);
                }

                var driversJson = (await driversTask)?.Content;
                ApplyDriverPerformanceJson(driversJson);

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
                case "ThisYear":
                    StartDate = new DateTime(today.Year, 1, 1);
                    EndDate = today;
                    SelectedInterval = "month";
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
        private void ToggleCollectionsSeries()
        {
            ShowCollectionsSeries = !ShowCollectionsSeries;
        }

        [RelayCommand]
        private void ChangeProductsChartMode(string mode)
        {
            if (string.IsNullOrWhiteSpace(mode) || SelectedProductsChartMode == mode) return;
            SelectedProductsChartMode = mode;
        }

        [RelayCommand]
        private void ChangePartiesChartMode(string mode)
        {
            if (string.IsNullOrWhiteSpace(mode) || SelectedPartiesChartMode == mode) return;
            SelectedPartiesChartMode = mode;
        }

        [RelayCommand]
        private void NavigateToBonsDeCommande()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToBonsDeCommandeCommand.Execute(null);
            }
        }

        [RelayCommand]
        private void NavigateToVentesHistorique()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToVentesHistoriqueCommand.Execute(null);
            }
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
        private void NavigateToLowStock(string? stockFilter)
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                if (!string.IsNullOrWhiteSpace(stockFilter))
                {
                    mainVm.NavigateToProductsFiltered(stockFilter);
                }
                else
                {
                    mainVm.NavigateToProductsCommand.Execute(null);
                }
            }
        }

        [RelayCommand]
        private void NavigateToDebts(string? route)
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                var parts = (route ?? "customer|debtors").Split('|');
                bool isClient = !string.Equals(parts[0], "supplier", StringComparison.OrdinalIgnoreCase);
                string mode = parts.Length > 1 && !string.IsNullOrWhiteSpace(parts[1]) ? parts[1] : "debtors";
                mainVm.NavigateToDebtsFiltered(isClient, mode);
            }
        }

        [RelayCommand]
        private void NavigateToPipeline()
        {
            if (System.Windows.Application.Current.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToPipeline(OpenDevisCount > 0);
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

        private void ApplyMasterKpiJson(string json)
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            var targets = root.TryGetProperty("targets", out var tEl) ? tEl : default;
            decimal? proratedRevenueTarget = targets.ValueKind == JsonValueKind.Object ? ReadDecimal(targets, "revenue") : null;
            decimal? proratedProfitTarget = targets.ValueKind == JsonValueKind.Object ? ReadDecimal(targets, "net_profit") : null;

            // Sales
            var sales = root.TryGetProperty("sales", out var sEl) ? sEl : default;
            Revenue = ReadDecimal(sales, "net");
            SalesInvoiceCount = ReadInt(sales, "nb_factures");
            SalesRemises = ReadDecimal(sales, "remises");
            SalesRetours = ReadDecimal(sales, "retours");
            SalesEncaisse = ReadDecimal(sales, "encaisse");
            SalesCredit = ReadDecimal(sales, "credit");
            SalesCollectionRatePercent = Revenue > 0 ? Math.Round((SalesEncaisse / Revenue) * 100m, 1) : 0m;

            SalesSubtitle = Revenue > 0
                ? $"Encaissé {SalesCollectionRatePercent.ToString("0.#", FrCulture)}% • Crédit : {FormatCompactCurrency(SalesCredit)}"
                : "Aucune vente sur la période";
            SalesTooltip = $"{SalesInvoiceCount} facture{(SalesInvoiceCount > 1 ? "s" : "")} • Encaissé : {FormatCompactCurrency(SalesEncaisse)} • Remises : {FormatCompactCurrency(SalesRemises)} • Retours : {FormatCompactCurrency(SalesRetours)}";

            (HasRevenueTarget, RevenueTargetRatio, RevenueTargetProgress, RevenueTargetTooltip) =
                ComputeTargetBadge(Revenue, proratedRevenueTarget);

            // Net Profit & Gross FIFO Margin (strictly aligned with get_profit_and_loss)
            GrossMargin = root.TryGetProperty("gross_profit", out _)
                ? ReadDecimal(root, "gross_profit")
                : ReadDecimal(sales, "marge_brute");
            GrossMarginPercent = Revenue > 0 ? Math.Round((GrossMargin / Revenue) * 100m, 1) : 0m;
            NetProfit = ReadDecimal(root, "net_profit");
            NetMarginPercent = Revenue > 0 ? Math.Round((NetProfit / Revenue) * 100m, 1) : 0m;
            NetMarginBadgeText = $"Marge Nette {NetMarginPercent.ToString("0.#", FrCulture)}%";
            ProfitSubtitle = $"Marge Brute FIFO : {FormatCompactCurrency(GrossMargin)} ({GrossMarginPercent.ToString("0.#", FrCulture)}%)";

            (HasNetProfitTarget, NetProfitTargetRatio, NetProfitTargetProgress, NetProfitTargetTooltip) =
                ComputeTargetBadge(NetProfit, proratedProfitTarget);

            // Purchases
            var purch = root.TryGetProperty("purchases", out var pEl) ? pEl : default;
            Purchases = ReadDecimal(purch, "net");
            PurchasesBrut = ReadDecimal(purch, "brut");
            PurchasesInvoiceCount = ReadInt(purch, "nb_factures");
            PurchasesRemises = ReadDecimal(purch, "remises");
            PurchasesRetours = ReadDecimal(purch, "retours");
            PurchasesPaid = ReadDecimal(purch, "paye");
            PurchasesUnpaid = ReadDecimal(purch, "reste_a_payer");
            PurchasesSettledRatePercent = Purchases > 0m ? Math.Round((PurchasesPaid / Purchases) * 100m, 1) : 0m;
            PurchasesReturnsRatePercent = PurchasesBrut > 0m ? Math.Round((PurchasesRetours / PurchasesBrut) * 100m, 1) : 0m;

            PurchasesSettledBadgeText = $"Réglé {PurchasesSettledRatePercent.ToString("0.#", FrCulture)}%";
            if (Purchases <= 0m)
            {
                PurchasesSettledBadgeBg = "#F1F5F9";
                PurchasesSettledBadgeFg = "#64748B";
            }
            else if (PurchasesSettledRatePercent >= 80m)
            {
                PurchasesSettledBadgeBg = "#ECFDF5";
                PurchasesSettledBadgeFg = "#047857";
            }
            else if (PurchasesSettledRatePercent >= 40m)
            {
                PurchasesSettledBadgeBg = "#EEF2FF";
                PurchasesSettledBadgeFg = "#4338CA";
            }
            else
            {
                PurchasesSettledBadgeBg = "#FEF3C7";
                PurchasesSettledBadgeFg = "#92400E";
            }

            PurchasesReturnsBadgeText = $"Ret. {PurchasesReturnsRatePercent.ToString("0.#", FrCulture)}%";
            if (PurchasesRetours <= 0m)
            {
                PurchasesReturnsBadgeBg = "#F1F5F9";
                PurchasesReturnsBadgeFg = "#64748B";
            }
            else
            {
                PurchasesReturnsBadgeBg = PurchasesReturnsRatePercent >= 10m ? "#FFE4E6" : "#FFF7ED";
                PurchasesReturnsBadgeFg = PurchasesReturnsRatePercent >= 10m ? "#BE123C" : "#C2410C";
            }

            PurchasesSubtitle = PurchasesInvoiceCount > 0 || Purchases != 0
                ? $"Payé : {FormatCompactCurrency(PurchasesPaid)} • Crédit Frs : {FormatCompactCurrency(PurchasesUnpaid)}"
                : "Aucun achat sur la période";
            PurchasesTooltip = $"{PurchasesInvoiceCount} bon{(PurchasesInvoiceCount > 1 ? "s" : "")} • Brut : {FormatCompactCurrency(PurchasesBrut)} • Remises : {FormatCompactCurrency(PurchasesRemises)} • Retours : {FormatCompactCurrency(PurchasesRetours)}";

            // Expenses & Live Snapshots + BFR Net
            Expenses = ReadDecimal(root, "expenses");
            PnlNonCashExpenses = ReadDecimal(root, "pnl_non_cash_expenses");
            ExpensesSubtitle = Math.Abs(PnlNonCashExpenses) > 0m
                ? $"Charges caisse • Pertes/écarts P&L : {FormatCompactCurrency(PnlNonCashExpenses)}"
                : "Charges d'exploitation décaissées";

            StockValue = ReadDecimal(root, "stock_value");
            StockTotalUnits = ReadInt(root, "stock_total_units");
            StockRetailValue = ReadDecimal(root, "stock_retail_value");
            StockSubtitle = $"{StockTotalUnits.ToString("N0", FrCulture)} unités • Potentiel vente : {FormatCompactCurrency(StockRetailValue)}";

            CustomerDebts = ReadDecimal(root, "customer_debts");
            CustomerOverdue30 = ReadDecimal(root, "customer_overdue_30");
            DsoDays = ReadDecimal(root, "dso_days");
            CustomerDebtsSubtitle = CustomerOverdue30 > 0m
                ? $"DSO {DsoDays.ToString("0.#", FrCulture)}j • Retard > 30j : {FormatCompactCurrency(CustomerOverdue30)}"
                : $"DSO {DsoDays.ToString("0.#", FrCulture)}j • Aucun retard > 30j";

            SupplierDebts = ReadDecimal(root, "supplier_debts");
            SupplierOverdue30 = ReadDecimal(root, "supplier_overdue_30");
            SupplierOverdue60 = ReadDecimal(root, "supplier_overdue_60");
            SupplierAdvanceCredit = ReadDecimal(root, "supplier_advance_credit");
            DpoDays = ReadDecimal(root, "dpo_days");
            SupplierDebtsSubtitle = SupplierOverdue30 > 0m
                ? $"DPO {DpoDays.ToString("0.#", FrCulture)}j • Retard > 30j : {FormatCompactCurrency(SupplierOverdue30)}"
                : $"DPO {DpoDays.ToString("0.#", FrCulture)}j • Aucun retard > 30j";
            SupplierDebtsTooltip = $"DPO : {DpoDays.ToString("0.#", FrCulture)}j • Retard > 30j : {FormatCompactCurrency(SupplierOverdue30)} • Retard > 60j : {FormatCompactCurrency(SupplierOverdue60)}"
                + (SupplierAdvanceCredit > 0m ? $" • Avances Frs : {FormatCompactCurrency(SupplierAdvanceCredit)}" : string.Empty);

            Liquidity = ReadDecimal(root, "liquidity");
            AdminLiquidity = ReadDecimal(root, "admin_liquidity");
            DriversLiquidity = ReadDecimal(root, "drivers_liquidity");
            LiquiditySubtitle = $"Admin : {FormatCompactCurrency(AdminLiquidity)} • Livreurs : {FormatCompactCurrency(DriversLiquidity)}";

            WorkingCapital = Math.Round(StockValue + CustomerDebts + Liquidity - SupplierDebts, 2);
            WorkingCapitalColor = WorkingCapital >= 0m ? "#34D399" : "#FCA5A5";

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

            // Operational Alerts & Pipeline
            var alerts = root.TryGetProperty("alerts", out var aEl) ? aEl : default;
            OpenDriverRegistersCount = ReadInt(alerts, "open_driver_registers");
            DueRemindersCount = ReadInt(alerts, "due_collection_reminders");
            LowStockProductsCount = ReadInt(alerts, "low_stock_products");
            OutOfStockProductsCount = ReadInt(alerts, "out_of_stock_products");
            DeficitProductsCount = ReadInt(alerts, "deficit_products_count");
            DeficitUncostedCount = ReadInt(alerts, "deficit_uncosted_count");
            PendingOrdersCount = ReadInt(alerts, "pending_orders_count");
            PendingOrdersAmount = ReadDecimal(alerts, "pending_orders_amount");
            OpenDevisCount = ReadInt(alerts, "open_devis_count");
            OpenDevisAmount = ReadDecimal(alerts, "open_devis_amount");
            OpenBonsCommandeCount = ReadInt(alerts, "open_bc_count");
            OpenBonsCommandeAmount = ReadDecimal(alerts, "open_bc_amount");
        }

        private void ApplyAnalyticsJson(string json)
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            BuildLineChart(root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default);
            BuildDonutChart(root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default);
            CacheTopParties(
                root.TryGetProperty("top_clients", out var clientsEl) ? clientsEl : default,
                root.TryGetProperty("top_suppliers", out var suppliersEl) ? suppliersEl : default);

            _cachedTopProducts.Clear();
            if (root.TryGetProperty("top_products", out var prodEl) && prodEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in prodEl.EnumerateArray())
                {
                    _cachedTopProducts.Add((
                        TruncateLabel(ReadString(item, "label", "Produit"), 26),
                        ReadDecimal(item, "revenue"),
                        ReadDecimal(item, "profit")));
                }
            }

            _cachedMarginRiskTopProducts.Clear();
            var riskRows = new ObservableCollection<MarginRiskProductItem>();
            if (root.TryGetProperty("margin_risk_products", out var riskEl) && riskEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in riskEl.EnumerateArray())
                {
                    var label = TruncateLabel(ReadString(item, "label", "Produit"), 28);
                    var rev = ReadDecimal(item, "revenue");
                    var prof = ReadDecimal(item, "profit");
                    var pct = ReadDecimal(item, "margin_pct");

                    _cachedMarginRiskTopProducts.Add((label, rev, prof));
                    riskRows.Add(new MarginRiskProductItem
                    {
                        Label = ReadString(item, "label", "Produit"),
                        Revenue = rev,
                        Profit = prof,
                        MarginPct = pct,
                        FormattedRevenue = FormatCompactCurrency(rev),
                        FormattedProfit = FormatCompactCurrency(prof),
                        MarginPctText = $"{pct.ToString("0.#", FrCulture)}%"
                    });
                }
            }

            MarginRiskProductsList = riskRows;
            DeadStock90dCount = ReadInt(root, "dead_stock_90d_count");
            OnPropertyChanged(nameof(HasMarginRiskProducts));
            OnPropertyChanged(nameof(MarginRiskAllClear));
            OnPropertyChanged(nameof(MarginRiskBadgeLabel));

            RenderProductsChart();
        }

        private void ApplyDriverPerformanceJson(string? json)
        {
            var rows = new ObservableCollection<DriverPerformanceItem>();
            if (!string.IsNullOrWhiteSpace(json))
            {
                using var doc = JsonDocument.Parse(json);
                if (doc.RootElement.ValueKind == JsonValueKind.Array)
                {
                    foreach (var el in doc.RootElement.EnumerateArray())
                    {
                        var colRate = ReadDecimal(el, "collection_rate_pct");
                        var retRate = ReadDecimal(el, "returns_rate_pct");
                        var invCnt = ReadInt(el, "invoices_count");

                        string colBg = colRate >= 80m ? "#ECFDF5" : (colRate >= 50m ? "#FEF3C7" : "#FFE4E6");
                        string colFg = colRate >= 80m ? "#065F46" : (colRate >= 50m ? "#92400E" : "#9F1239");

                        rows.Add(new DriverPerformanceItem
                        {
                            DriverName = ReadString(el, "driver_name", "Livreur"),
                            FormattedCaNet = FormatCompactCurrency(ReadDecimal(el, "ca_net")),
                            FormattedEncaissements = FormatCompactCurrency(ReadDecimal(el, "encaissements")),
                            CollectionRateText = $"{colRate.ToString("0.#", FrCulture)}%",
                            ReturnsRateText = $"{retRate.ToString("0.#", FrCulture)}%",
                            InvoicesText = $"{invCnt} fact.",
                            CollectionBadgeBg = colBg,
                            CollectionBadgeFg = colFg,
                            ReturnsBadgeFg = retRate > 5m ? "#DC2626" : "#64748B"
                        });
                    }
                }
            }

            DriverPerformanceList = rows;
            HasDriverPerformanceData = rows.Count > 0;
        }

        private void BuildLineChart(JsonElement el)
        {
            _cachedLinePoints.Clear();
            if (el.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in el.EnumerateArray())
                {
                    _cachedLinePoints.Add((
                        FormatAxisDateLabel(ReadString(item, "date"), SelectedInterval),
                        ReadDecimal(item, "revenue"),
                        ReadDecimal(item, "profit"),
                        ReadDecimal(item, "expenses"),
                        ReadDecimal(item, "collections")));
                }
            }

            RenderLineChart();
        }

        private void RenderLineChart()
        {
            if (_cachedLinePoints.Count == 0)
            {
                AnalyticsSeries = Array.Empty<ISeries>();
                AnalyticsXAxes = new[] { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
                HasLineChartData = false;
                return;
            }

            var labels = _cachedLinePoints.Select(x => x.Label).ToList();
            var revVals = _cachedLinePoints.Select(x => x.Revenue).ToList();
            var profitVals = _cachedLinePoints.Select(x => x.Profit).ToList();
            var expVals = _cachedLinePoints.Select(x => x.Expenses).ToList();
            var colVals = _cachedLinePoints.Select(x => x.Collections).ToList();

            var cRev = SKColor.Parse("#4F46E5");
            var cProfit = SKColor.Parse("#10B981");
            var cExp = SKColor.Parse("#EF4444");
            var cCol = SKColor.Parse("#0284C7");

            var seriesList = new List<ISeries>
            {
                new LineSeries<decimal>
                {
                    Name = "Chiffre d'Affaires",
                    Values = revVals,
                    Stroke = new SolidColorPaint(cRev, 2.5f),
                    Fill = new SolidColorPaint(cRev.WithAlpha(30)),
                    GeometrySize = revVals.Count <= 35 ? 6 : 0,
                    GeometryStroke = new SolidColorPaint(cRev, 2)
                },
                new LineSeries<decimal>
                {
                    Name = "Marge Brute",
                    Values = profitVals,
                    Stroke = new SolidColorPaint(cProfit, 2.5f),
                    Fill = new SolidColorPaint(cProfit.WithAlpha(25)),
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

            if (ShowCollectionsSeries)
            {
                seriesList.Add(new LineSeries<decimal>
                {
                    Name = "Encaissements",
                    Values = colVals,
                    Stroke = new SolidColorPaint(cCol, 2.2f),
                    Fill = new SolidColorPaint(cCol.WithAlpha(20)),
                    GeometrySize = colVals.Count <= 35 ? 5 : 0,
                    GeometryStroke = new SolidColorPaint(cCol, 2)
                });
            }

            AnalyticsSeries = seriesList.ToArray();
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

        private void CacheTopParties(JsonElement clientsEl, JsonElement suppliersEl)
        {
            _cachedTopClients.Clear();
            if (clientsEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in clientsEl.EnumerateArray())
                {
                    _cachedTopClients.Add((
                        TruncateLabel(ReadString(item, "label", "Client"), 24),
                        ReadDecimal(item, "revenue"),
                        ReadDecimal(item, "debt")));
                }
            }

            _cachedTopSuppliers.Clear();
            if (suppliersEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in suppliersEl.EnumerateArray())
                {
                    _cachedTopSuppliers.Add((
                        TruncateLabel(ReadString(item, "label", "Fournisseur"), 24),
                        ReadDecimal(item, "net_purchases"),
                        ReadDecimal(item, "current_debt"),
                        ReadDecimal(item, "share_pct")));
                }
            }

            RenderTopPartiesChart();
        }

        private void RenderTopPartiesChart()
        {
            if (IsPartiesSuppliersMode)
            {
                if (_cachedTopSuppliers.Count == 0)
                {
                    TopClientsSeries = Array.Empty<ISeries>();
                    TopClientsYAxes = new[] { new Axis { Labels = Array.Empty<string>(), IsInverted = true } };
                    HasTopClientsData = false;
                    return;
                }

                var rowLabels = _cachedTopSuppliers.Select(x => x.Label).ToArray();
                var shareSuffixes = _cachedTopSuppliers.Select(x => $"{x.SharePct.ToString("0.#", FrCulture)}%").ToArray();

                TopClientsSeries = new ISeries[]
                {
                    CreateHorizontalBarSeries("Achats Nets", _cachedTopSuppliers.Select(x => x.NetPurchases).ToArray(), "#4F46E5", rowLabels, shareSuffixes),
                    CreateHorizontalBarSeries("Dette Actuelle", _cachedTopSuppliers.Select(x => x.Debt).ToArray(), "#EA580C", rowLabels)
                };

                TopClientsYAxes = new[]
                {
                    new Axis
                    {
                        Labels = rowLabels,
                        TextSize = 11,
                        IsInverted = true,
                        MinStep = 1,
                        MinLimit = -0.5,
                        MaxLimit = Math.Max(1.5, _cachedTopSuppliers.Count - 0.5)
                    }
                };

                HasTopClientsData = true;
                return;
            }

            if (_cachedTopClients.Count == 0)
            {
                TopClientsSeries = Array.Empty<ISeries>();
                TopClientsYAxes = new[] { new Axis { Labels = Array.Empty<string>(), IsInverted = true } };
                HasTopClientsData = false;
                return;
            }

            var clientLabels = _cachedTopClients.Select(x => x.Label).ToArray();

            TopClientsSeries = new ISeries[]
            {
                CreateHorizontalBarSeries("Chiffre d'Affaires", _cachedTopClients.Select(x => x.Revenue).ToArray(), "#06B6D4", clientLabels),
                CreateHorizontalBarSeries("Dette Actuelle", _cachedTopClients.Select(x => x.Debt).ToArray(), "#EF4444", clientLabels)
            };

            TopClientsYAxes = new[]
            {
                new Axis
                {
                    Labels = clientLabels,
                    TextSize = 11,
                    IsInverted = true,
                    MinStep = 1,
                    MinLimit = -0.5,
                    MaxLimit = Math.Max(1.5, _cachedTopClients.Count - 0.5)
                }
            };

            HasTopClientsData = true;
        }

        private void RenderProductsChart()
        {
            var items = IsProductsRiskMode ? _cachedMarginRiskTopProducts : _cachedTopProducts;

            if (items.Count == 0)
            {
                TopProductsSeries = Array.Empty<ISeries>();
                TopProductsYAxes = new[] { new Axis { Labels = Array.Empty<string>(), IsInverted = true } };
                HasTopProductsData = false;
                return;
            }

            var rowLabels = items.Select(x => x.Label).ToArray();
            var profitHex = IsProductsRiskMode ? "#EF4444" : "#10B981";

            TopProductsSeries = new ISeries[]
            {
                CreateHorizontalBarSeries("Chiffre d'Affaires", items.Select(x => x.Revenue).ToArray(), "#4F46E5", rowLabels),
                CreateHorizontalBarSeries("Marge / Bénéfice", items.Select(x => x.Profit).ToArray(), profitHex, rowLabels)
            };

            TopProductsYAxes = new[]
            {
                new Axis
                {
                    Labels = rowLabels,
                    TextSize = 11,
                    IsInverted = true,
                    MinStep = 1,
                    MinLimit = -0.5,
                    MaxLimit = Math.Max(1.5, items.Count - 0.5)
                }
            };

            HasTopProductsData = true;
        }

        private static RowSeries<decimal> CreateHorizontalBarSeries(
            string name,
            decimal[] values,
            string hexColor,
            IReadOnlyList<string> rowLabels,
            IReadOnlyList<string>? extraTooltipLabels = null)
        {
            // LiveChartsCore 2.0.5 RowSeries reads category header via XToolTipLabelFormatter
            // and series row value via YToolTipLabelFormatter.
            return new RowSeries<decimal>
            {
                Name = name,
                Values = values,
                Fill = new SolidColorPaint(SKColor.Parse(hexColor)),
                MaxBarWidth = 22,
                XToolTipLabelFormatter = point =>
                {
                    int idx = (int)Math.Round(point.Coordinate.SecondaryValue);
                    return (idx >= 0 && idx < rowLabels.Count) ? rowLabels[idx] : string.Empty;
                },
                YToolTipLabelFormatter = point =>
                {
                    var val = FormatCurrency((decimal)point.Coordinate.PrimaryValue);
                    if (extraTooltipLabels != null)
                    {
                        int idx = (int)Math.Round(point.Coordinate.SecondaryValue);
                        if (idx >= 0 && idx < extraTooltipLabels.Count && !string.IsNullOrEmpty(extraTooltipLabels[idx]))
                        {
                            return $"{val} ({extraTooltipLabels[idx]})";
                        }
                    }
                    return val;
                }
            };
        }

        // ==================== HELPERS ====================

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
        {
            if (string.IsNullOrWhiteSpace(text)) return string.Empty;
            var clean = text.Replace("\r", " ").Replace("\n", " ").Trim();
            return clean.Length <= maxLen
                ? clean
                : clean.Substring(0, maxLen - 1) + "…";
        }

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
            OnPropertyChanged(nameof(ShowDriverPerformanceEmpty));
            OnPropertyChanged(nameof(MarginRiskAllClear));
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
