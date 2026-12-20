using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Data;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using LiveChartsCore;
using LiveChartsCore.SkiaSharpView;
using LiveChartsCore.SkiaSharpView.Painting;
using Microsoft.Win32;
using SkiaSharp;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public class ChartLegendItem
    {
        public string Label { get; set; } = string.Empty;
        public string PercentageText { get; set; } = "0%";
        public string ValueText { get; set; } = "0 DA";
        public string ColorHex { get; set; } = "#3B82F6";
    }

    public class SalesBreakdownRow
    {
        public string Label { get; set; } = string.Empty;
        public decimal Qty { get; set; }
        public decimal Revenue { get; set; }
        public decimal Cogs { get; set; }
        public decimal Profit { get; set; }
        public decimal MarginPercent { get; set; }
    }

    public class SupplierBreakdownRow
    {
        public string Label { get; set; } = string.Empty;
        public int InvoicesCount { get; set; }
        public decimal Cost { get; set; }
    }

    public class StockBreakdownRow
    {
        public string Label { get; set; } = string.Empty;
        public decimal Qty { get; set; }
        public decimal StockValue { get; set; }
    }

    public class RegisterBreakdownRow
    {
        public string Label { get; set; } = string.Empty;
        public string RegisterType { get; set; } = string.Empty;
        public decimal OpeningBalance { get; set; }
        public decimal Balance { get; set; }
    }

    public class DebtBreakdownRow
    {
        public string Label { get; set; } = string.Empty;
        public decimal DebtValue { get; set; }
    }

    public partial class AnalyticsViewModel : ObservableObject
    {
        private static readonly CultureInfo FrCulture = CultureInfo.GetCultureInfo("fr-FR");

        private static readonly string[] ChartColors =
        {
            "#3B82F6", "#10B981", "#F59E0B", "#EF4444", "#8B5CF6", "#14B8A6", "#F97316", "#6366F1", "#EC4899"
        };

        private readonly IAnalyticsService _analyticsService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly SupabaseService _supabaseService;

        private CancellationTokenSource? _loadCts;
        private int _loadSequence;
        private bool _isRouting;
        private bool _isAdjustingInterval;
        private bool _filtersLoaded;
        private bool _filtersLoading;

        public AnalyticsViewModel(
            IAnalyticsService analyticsService,
            IPdfGenerationService pdfGenerationService,
            SupabaseService supabaseService)
        {
            _analyticsService = analyticsService;
            _pdfGenerationService = pdfGenerationService;
            _supabaseService = supabaseService;

            var today = DateTime.Today;
            _startDate = new DateTime(today.Year, today.Month, 1);
            _endDate = today;
        }

        // ==================== LIFECYCLE, ERRORS & PRESETS ====================

        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _hasErrorMessage;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _statusBannerText = string.Empty;
        [ObservableProperty] private bool _hasStatusBanner;

        [ObservableProperty] private string _activeTab = "PnL";
        [ObservableProperty] private string _activeSubTab = "CustomerDebts";
        [ObservableProperty] private DateTime _startDate;
        [ObservableProperty] private DateTime _endDate;
        [ObservableProperty] private string _selectedInterval = "day";
        [ObservableProperty] private string _selectedPreset = "ThisMonth";
        [ObservableProperty] private string _selectedGroupBy = "Marque";

        public ObservableCollection<string> AvailableGroupByOptions { get; } = new() { "Marque", "Catégorie", "Client", "Produit" };

        public bool IsPnLTab => ActiveTab == "PnL";
        public bool IsSalesTab => ActiveTab == "Sales";
        public bool IsPurchasesTab => ActiveTab == "Purchases";
        public bool IsExpensesTab => ActiveTab == "Expenses";
        public bool IsStockTab => ActiveTab == "Stock";
        public bool IsLiquidityTab => ActiveTab == "Liquidity";
        public bool IsDebtsTab => ActiveTab == "Debts";

        public bool IsCustomerDebtsSubTab => ActiveSubTab == "CustomerDebts";
        public bool IsSupplierDebtsSubTab => ActiveSubTab == "SupplierDebts";

        public bool IsPresetToday => SelectedPreset == "Today";
        public bool IsPreset7Days => SelectedPreset == "7Days";
        public bool IsPresetThisMonth => SelectedPreset == "ThisMonth";
        public bool IsPresetLastMonth => SelectedPreset == "LastMonth";

        public bool IsIntervalDay => SelectedInterval == "day";
        public bool IsIntervalWeek => SelectedInterval == "week";
        public bool IsIntervalMonth => SelectedInterval == "month";
        public bool IsIntervalYear => SelectedInterval == "year";

        partial void OnActiveTabChanged(string value)
        {
            OnPropertyChanged(nameof(IsPnLTab));
            OnPropertyChanged(nameof(IsSalesTab));
            OnPropertyChanged(nameof(IsPurchasesTab));
            OnPropertyChanged(nameof(IsExpensesTab));
            OnPropertyChanged(nameof(IsStockTab));
            OnPropertyChanged(nameof(IsLiquidityTab));
            OnPropertyChanged(nameof(IsDebtsTab));

            if (!_isRouting)
            {
                _ = LoadActiveTabAsync();
            }
        }

        partial void OnActiveSubTabChanged(string value)
        {
            OnPropertyChanged(nameof(IsCustomerDebtsSubTab));
            OnPropertyChanged(nameof(IsSupplierDebtsSubTab));
        }

        partial void OnSelectedPresetChanged(string value)
        {
            OnPropertyChanged(nameof(IsPresetToday));
            OnPropertyChanged(nameof(IsPreset7Days));
            OnPropertyChanged(nameof(IsPresetThisMonth));
            OnPropertyChanged(nameof(IsPresetLastMonth));
        }

        partial void OnSelectedIntervalChanged(string value)
        {
            OnPropertyChanged(nameof(IsIntervalDay));
            OnPropertyChanged(nameof(IsIntervalWeek));
            OnPropertyChanged(nameof(IsIntervalMonth));
            OnPropertyChanged(nameof(IsIntervalYear));

            if (!_isRouting && !_isAdjustingInterval)
            {
                InvalidateAllCachesAndReload();
            }
        }

        partial void OnStartDateChanged(DateTime value)
        {
            if (!_isRouting && !_isAdjustingInterval)
            {
                SelectedPreset = string.Empty;
                AdjustIntervalAndReload();
            }
        }

        partial void OnEndDateChanged(DateTime value)
        {
            if (!_isRouting && !_isAdjustingInterval)
            {
                SelectedPreset = string.Empty;
                AdjustIntervalAndReload();
            }
        }

        partial void OnSelectedGroupByChanged(string value)
        {
            if (!_isRouting && _salesLoaded)
            {
                _salesLoaded = false;
                _ = LoadActiveTabAsync();
            }
        }

        // ==================== TAB CACHE FLAGS ====================

        private bool _pnlLoaded;
        private bool _salesLoaded;
        private bool _purchasesLoaded;
        private bool _expensesLoaded;
        private bool _stockLoaded;
        private bool _liquidityLoaded;
        private bool _debtsLoaded;

        // ==================== SHARED CHART AXES ====================

        [ObservableProperty]
        private Axis[] _commonYAxes =
        {
            new Axis { TextSize = 11, Labeler = value => $"{value.ToString("N0", FrCulture)} DA" }
        };

        // ==================== TAB 0: P&L ====================

        [ObservableProperty] private decimal _grossSales;
        [ObservableProperty] private decimal _salesReturns;
        [ObservableProperty] private decimal _netSales;
        [ObservableProperty] private decimal _customerReturnFees;
        [ObservableProperty] private decimal _inventoryGains;
        [ObservableProperty] private decimal _registerSurpluses;
        [ObservableProperty] private decimal _otherIncome;
        [ObservableProperty] private decimal _totalRevenue;
        [ObservableProperty] private decimal _grossCogs;
        [ObservableProperty] private decimal _returnsCogs;
        [ObservableProperty] private decimal _cogsVariance;
        [ObservableProperty] private decimal _netCogs;
        [ObservableProperty] private int _openDeficitsCount;
        [ObservableProperty] private decimal _openDeficitUnits;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool HasCogsVariance => CogsVariance != 0m;
        public bool HasOpenDeficits => IsAdmin && OpenDeficitsCount > 0;
        public string OpenDeficitsNote => OpenDeficitsCount == 1
            ? $"Note comptable : 1 produit (-{OpenDeficitUnits:N0} u) est en déficit FIFO sans facture d'achat finalisée."
            : $"Note comptable : {OpenDeficitsCount} produits (-{OpenDeficitUnits:N0} u) sont en déficit FIFO sans facture d'achat finalisée.";

        partial void OnCogsVarianceChanged(decimal value) => OnPropertyChanged(nameof(HasCogsVariance));
        partial void OnOpenDeficitsCountChanged(int value)
        {
            OnPropertyChanged(nameof(HasOpenDeficits));
            OnPropertyChanged(nameof(OpenDeficitsNote));
        }
        partial void OnOpenDeficitUnitsChanged(decimal value) => OnPropertyChanged(nameof(OpenDeficitsNote));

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
        [ObservableProperty] private decimal _inventoryLosses;
        [ObservableProperty] private decimal _registerShortages;
        [ObservableProperty] private decimal _supplierReturnVariances;
        [ObservableProperty] private decimal _operatingExpenses;
        [ObservableProperty] private decimal _totalExpenses;
        [ObservableProperty] private decimal _grossProfit;
        [ObservableProperty] private decimal _netProfit;
        [ObservableProperty] private decimal _pnlGrossMarginPercent;
        [ObservableProperty] private decimal _pnlNetMarginPercent;

        // ==================== TAB 1: SALES ====================

        [ObservableProperty] private decimal _totalSalesBrut;
        [ObservableProperty] private decimal _totalSalesRemises;
        [ObservableProperty] private decimal _totalSalesDiscountRate;
        [ObservableProperty] private decimal _totalSalesRetours;
        [ObservableProperty] private decimal _totalSalesNet;
        [ObservableProperty] private decimal _salesGrossMargin;
        [ObservableProperty] private decimal _salesMarginPercent;
        [ObservableProperty] private int _salesInvoiceCount;

        [ObservableProperty] private ISeries[] _salesLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _salesXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _salesDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _salesDonutLegend = new();
        [ObservableProperty] private string _salesDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<SalesBreakdownRow> _salesBreakdownItems = new();
        [ObservableProperty] private bool _hasSalesLineData;
        [ObservableProperty] private bool _hasSalesDonutData;

        public bool ShowSalesLineEmpty => !HasSalesLineData && !IsLoading;
        public bool ShowSalesDonutEmpty => !HasSalesDonutData && !IsLoading;

        [ObservableProperty] private ObservableCollection<SelectableItem<string>> _availableBrands = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<Product>> _availableProducts = new();
        [ObservableProperty] private ObservableCollection<SelectableItem<Profile>> _availableCustomers = new();

        // ==================== TAB 2: PURCHASES ====================

        [ObservableProperty] private decimal _totalPurchasesBrut;
        [ObservableProperty] private decimal _totalPurchasesRemises;
        [ObservableProperty] private decimal _totalPurchasesRetours;
        [ObservableProperty] private decimal _totalPurchasesNet;
        [ObservableProperty] private int _purchasesInvoiceCount;

        [ObservableProperty] private ISeries[] _purchasesLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _purchasesXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _purchasesDonutSuppliers = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _purchasesDonutLegend = new();
        [ObservableProperty] private string _purchasesDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<SupplierBreakdownRow> _topSuppliers = new();
        [ObservableProperty] private bool _hasPurchasesLineData;
        [ObservableProperty] private bool _hasPurchasesDonutData;

        public bool ShowPurchasesLineEmpty => !HasPurchasesLineData && !IsLoading;
        public bool ShowPurchasesDonutEmpty => !HasPurchasesDonutData && !IsLoading;

        // ==================== TAB 3: EXPENSES ====================

        [ObservableProperty] private decimal _expensesTotal;
        [ObservableProperty] private int _expensesCount;
        [ObservableProperty] private decimal _expensesAverage;
        [ObservableProperty] private string _expensesTopCategory = "Aucune";

        [ObservableProperty] private ISeries[] _expensesLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _expensesXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _expensesDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _expensesDonutLegend = new();
        [ObservableProperty] private string _expensesDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<ExpenseDetail> _topExpenses = new();
        [ObservableProperty] private bool _hasExpensesLineData;
        [ObservableProperty] private bool _hasExpensesDonutData;

        public bool ShowExpensesLineEmpty => !HasExpensesLineData && !IsLoading;
        public bool ShowExpensesDonutEmpty => !HasExpensesDonutData && !IsLoading;

        // ==================== TAB 4: STOCK ====================

        [ObservableProperty] private decimal _stockCurrentValue;
        [ObservableProperty] private decimal _stockTotalUnits;
        [ObservableProperty] private int _stockActiveBatches;
        [ObservableProperty] private int _stockLowCount;

        [ObservableProperty] private ISeries[] _stockLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _stockXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _stockDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _stockDonutLegend = new();
        [ObservableProperty] private string _stockDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<StockBreakdownRow> _topStockProducts = new();
        [ObservableProperty] private bool _hasStockLineData;
        [ObservableProperty] private bool _hasStockDonutData;

        public bool ShowStockLineEmpty => !HasStockLineData && !IsLoading;
        public bool ShowStockDonutEmpty => !HasStockDonutData && !IsLoading;

        // ==================== TAB 5: LIQUIDITY ====================

        [ObservableProperty] private decimal _liquidityTotal;
        [ObservableProperty] private decimal _liquidityAdminBalance;
        [ObservableProperty] private decimal _liquidityDriversBalance;
        [ObservableProperty] private int _liquidityOpenDriversCount;

        [ObservableProperty] private ISeries[] _liquidityLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _liquidityXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _liquidityDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _liquidityDonutLegend = new();
        [ObservableProperty] private string _liquidityDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<RegisterBreakdownRow> _activeRegisters = new();
        [ObservableProperty] private bool _hasLiquidityLineData;
        [ObservableProperty] private bool _hasLiquidityDonutData;

        public bool ShowLiquidityLineEmpty => !HasLiquidityLineData && !IsLoading;
        public bool ShowLiquidityDonutEmpty => !HasLiquidityDonutData && !IsLoading;

        // ==================== TAB 6: DEBTS ====================

        [ObservableProperty] private decimal _customerDebtsTotal;
        [ObservableProperty] private int _customerDebtsCount;
        [ObservableProperty] private decimal _supplierDebtsTotal;
        [ObservableProperty] private int _supplierDebtsCount;

        [ObservableProperty] private ISeries[] _customerDebtsLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _customerDebtsXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _customerDebtsDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _customerDebtsDonutLegend = new();
        [ObservableProperty] private string _customerDebtsDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<DebtBreakdownRow> _customerDebtsBreakdown = new();
        [ObservableProperty] private bool _hasCustomerDebtsLineData;
        [ObservableProperty] private bool _hasCustomerDebtsDonutData;

        [ObservableProperty] private ISeries[] _supplierDebtsLineSeries = Array.Empty<ISeries>();
        [ObservableProperty] private Axis[] _supplierDebtsXAxes = { new Axis { Labels = Array.Empty<string>(), TextSize = 11 } };
        [ObservableProperty] private ISeries[] _supplierDebtsDonutSeries = Array.Empty<ISeries>();
        [ObservableProperty] private ObservableCollection<ChartLegendItem> _supplierDebtsDonutLegend = new();
        [ObservableProperty] private string _supplierDebtsDonutTotalText = "0 DA";
        [ObservableProperty] private ObservableCollection<DebtBreakdownRow> _supplierDebtsBreakdown = new();
        [ObservableProperty] private bool _hasSupplierDebtsLineData;
        [ObservableProperty] private bool _hasSupplierDebtsDonutData;

        public bool ShowCustomerDebtsLineEmpty => !HasCustomerDebtsLineData && !IsLoading;
        public bool ShowCustomerDebtsDonutEmpty => !HasCustomerDebtsDonutData && !IsLoading;
        public bool ShowSupplierDebtsLineEmpty => !HasSupplierDebtsLineData && !IsLoading;
        public bool ShowSupplierDebtsDonutEmpty => !HasSupplierDebtsDonutData && !IsLoading;

        // ==================== ROUTE INITIALIZATION ====================

        public async Task InitializeWithRouteAsync(
            string targetTab = "PnL",
            string targetSubTab = "CustomerDebts",
            DateTime? startDate = null,
            DateTime? endDate = null)
        {
            _isRouting = true;
            try
            {
                if (startDate.HasValue) StartDate = startDate.Value.Date;
                if (endDate.HasValue) EndDate = endDate.Value.Date;
                if (EndDate < StartDate) (StartDate, EndDate) = (EndDate, StartDate);

                SelectedInterval = ComputeAutoInterval(StartDate, EndDate);
                SelectedPreset = DetectMatchingPreset(StartDate, EndDate);
                ActiveTab = string.IsNullOrWhiteSpace(targetTab) ? "PnL" : targetTab;
                ActiveSubTab = string.IsNullOrWhiteSpace(targetSubTab) ? "CustomerDebts" : targetSubTab;
                InvalidateFlags();
            }
            finally
            {
                _isRouting = false;
            }

            await LoadActiveTabAsync();
        }

        // ==================== COMMANDS ====================

        [RelayCommand]
        private void SelectTab(string tab)
        {
            if (string.IsNullOrWhiteSpace(tab)) return;
            ActiveTab = tab;
        }

        [RelayCommand]
        private void SelectSubTab(string subTab)
        {
            if (string.IsNullOrWhiteSpace(subTab)) return;
            ActiveSubTab = subTab;
        }

        [RelayCommand]
        private async Task SelectPresetRangeAsync(string preset)
        {
            var today = DateTime.Today;
            _isAdjustingInterval = true;
            try
            {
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
            }
            finally
            {
                _isAdjustingInterval = false;
            }

            InvalidateFlags();
            await LoadActiveTabAsync();
        }

        [RelayCommand]
        private async Task ChangeIntervalAsync(string interval)
        {
            if (string.IsNullOrWhiteSpace(interval) || SelectedInterval == interval) return;
            SelectedInterval = interval;
            await Task.CompletedTask;
        }

        [RelayCommand]
        private async Task ApplyDateRangeAsync()
        {
            InvalidateFlags();
            await LoadActiveTabAsync();
        }

        [RelayCommand]
        private async Task RefreshActiveTabAsync()
        {
            InvalidateCurrentTabFlag();
            await LoadActiveTabAsync();
        }

        [RelayCommand]
        private async Task ApplyFiltersAsync()
        {
            await UpdateCascadingFiltersAsync();
            _salesLoaded = false;
            if (ActiveTab == "Sales")
            {
                await LoadActiveTabAsync();
            }
        }

        [RelayCommand]
        private async Task ExportPnlPdfAsync()
        {
            try
            {
                if (!_pnlLoaded)
                {
                    await LoadPnLAsync(CancellationToken.None);
                }

                await _pdfGenerationService.GenerateFinancialPnlPdfAsync(new PnlPdfReportData
                {
                    StartDate = StartDate,
                    EndDate = EndDate,
                    GrossSales = GrossSales,
                    SalesReturns = SalesReturns,
                    NetSales = NetSales,
                    CustomerReturnFees = CustomerReturnFees,
                    InventoryGains = InventoryGains,
                    RegisterSurpluses = RegisterSurpluses,
                    OtherIncome = OtherIncome,
                    TotalRevenue = TotalRevenue,
                    GrossCogs = GrossCogs,
                    ReturnsCogs = ReturnsCogs,
                    CogsVariance = CogsVariance,
                    NetCogs = NetCogs,
                    GrossProfit = GrossProfit,
                    GrossMarginPercent = PnlGrossMarginPercent,
                    OperatingExpenses = OperatingExpenses,
                    RegisterShortages = RegisterShortages,
                    InventoryLosses = InventoryLosses,
                    SupplierReturnVariances = SupplierReturnVariances,
                    TotalExpenses = TotalExpenses,
                    NetProfit = NetProfit,
                    NetMarginPercent = PnlNetMarginPercent
                });

                ShowStatusMessage("PDF du Compte de Résultat généré et ouvert.");
            }
            catch (Exception ex)
            {
                HasErrorMessage = true;
                ErrorMessage = $"Erreur lors de l'export PDF : {ex.Message}";
            }
        }

        [RelayCommand]
        private void ExportActiveTabCsv()
        {
            try
            {
                var dlg = new SaveFileDialog
                {
                    Filter = "Fichier CSV (*.csv)|*.csv",
                    FileName = $"Rapport_{ActiveTab}_{StartDate:yyyyMMdd}_{EndDate:yyyyMMdd}.csv"
                };
                if (dlg.ShowDialog() != true) return;

                var sb = new StringBuilder();
                switch (ActiveTab)
                {
                    case "PnL":
                        sb.AppendLine("Rubrique;Montant (DZD)");
                        sb.AppendLine($"Ventes Brutes;{GrossSales:F2}");
                        sb.AppendLine($"Retours sur Ventes;-{SalesReturns:F2}");
                        sb.AppendLine($"Chiffre d'Affaires Net;{NetSales:F2}");
                        sb.AppendLine($"Frais de Retours Clients;{CustomerReturnFees:F2}");
                        sb.AppendLine($"Gains d'Inventaire;{InventoryGains:F2}");
                        sb.AppendLine($"Excédents de Caisse;{RegisterSurpluses:F2}");
                        sb.AppendLine($"Autres Revenus;{OtherIncome:F2}");
                        sb.AppendLine($"Total Revenus;{TotalRevenue:F2}");
                        sb.AppendLine($"COGS Brut (FIFO);{GrossCogs:F2}");
                        sb.AppendLine($"COGS Retours;-{ReturnsCogs:F2}");
                        if (CogsVariance != 0)
                            sb.AppendLine($"Écart COGS Déficits;{CogsVariance:F2}");
                        sb.AppendLine($"COGS Net;{NetCogs:F2}");
                        sb.AppendLine($"Marge Brute;{GrossProfit:F2}");
                        sb.AppendLine($"Frais Opérationnels;-{OperatingExpenses:F2}");
                        sb.AppendLine($"Manquants de Caisse;-{RegisterShortages:F2}");
                        sb.AppendLine($"Pertes d'Inventaire;-{InventoryLosses:F2}");
                        sb.AppendLine($"Frais Retours Fournisseurs;-{SupplierReturnVariances:F2}");
                        sb.AppendLine($"Total Dépenses;-{TotalExpenses:F2}");
                        sb.AppendLine($"Bénéfice Net;{NetProfit:F2}");
                        break;

                    case "Sales":
                        sb.AppendLine($"Libellé ({SelectedGroupBy});Quantité;Chiffre d'Affaires (DZD);COGS (DZD);Marge (DZD);Marge (%)");
                        foreach (var r in SalesBreakdownItems)
                            sb.AppendLine($"{EscapeCsv(r.Label)};{r.Qty:F2};{r.Revenue:F2};{r.Cogs:F2};{r.Profit:F2};{r.MarginPercent:F1}%");
                        break;

                    case "Purchases":
                        sb.AppendLine("Fournisseur;Nb Bons;Montant Net (DZD)");
                        foreach (var r in TopSuppliers)
                            sb.AppendLine($"{EscapeCsv(r.Label)};{r.InvoicesCount};{r.Cost:F2}");
                        break;

                    case "Expenses":
                        sb.AppendLine("Date;Libellé;Catégorie;Montant (DZD)");
                        foreach (var e in TopExpenses)
                            sb.AppendLine($"{e.Timestamp:dd/MM/yyyy HH:mm};{EscapeCsv(e.Title)};{EscapeCsv(e.ExpenseCategoryName ?? "Divers")};{e.Amount:F2}");
                        break;

                    case "Stock":
                        sb.AppendLine("Produit;Quantité Restante;Valeur FIFO (DZD)");
                        foreach (var r in TopStockProducts)
                            sb.AppendLine($"{EscapeCsv(r.Label)};{r.Qty:F2};{r.StockValue:F2}");
                        break;

                    case "Liquidity":
                        sb.AppendLine("Caisse / Responsable;Type;Ouverture (DZD);Solde Actuel (DZD)");
                        foreach (var r in ActiveRegisters)
                            sb.AppendLine($"{EscapeCsv(r.Label)};{EscapeCsv(r.RegisterType)};{r.OpeningBalance:F2};{r.Balance:F2}");
                        break;

                    case "Debts":
                        sb.AppendLine("Type;Tiers;Solde Dû (DZD)");
                        foreach (var r in CustomerDebtsBreakdown)
                            sb.AppendLine($"Client;{EscapeCsv(r.Label)};{r.DebtValue:F2}");
                        foreach (var r in SupplierDebtsBreakdown)
                            sb.AppendLine($"Fournisseur;{EscapeCsv(r.Label)};{r.DebtValue:F2}");
                        break;
                }

                File.WriteAllText(dlg.FileName, sb.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                ShowStatusMessage($"Export CSV enregistré : {Path.GetFileName(dlg.FileName)}");
            }
            catch (Exception ex)
            {
                HasErrorMessage = true;
                ErrorMessage = $"Erreur lors de l'export CSV : {ex.Message}";
            }
        }

        // ==================== TAB LOADING & CANCELLATION ====================

        private void AdjustIntervalAndReload()
        {
            _isAdjustingInterval = true;
            try
            {
                SelectedInterval = ComputeAutoInterval(StartDate, EndDate);
            }
            finally
            {
                _isAdjustingInterval = false;
            }
            InvalidateAllCachesAndReload();
        }

        private void InvalidateAllCachesAndReload()
        {
            InvalidateFlags();
            _ = LoadActiveTabAsync();
        }

        private void InvalidateFlags()
        {
            _pnlLoaded = false;
            _salesLoaded = false;
            _purchasesLoaded = false;
            _expensesLoaded = false;
            _stockLoaded = false;
            _liquidityLoaded = false;
            _debtsLoaded = false;
        }

        private void InvalidateCurrentTabFlag()
        {
            switch (ActiveTab)
            {
                case "PnL": _pnlLoaded = false; break;
                case "Sales": _salesLoaded = false; break;
                case "Purchases": _purchasesLoaded = false; break;
                case "Expenses": _expensesLoaded = false; break;
                case "Stock": _stockLoaded = false; break;
                case "Liquidity": _liquidityLoaded = false; break;
                case "Debts": _debtsLoaded = false; break;
            }
        }

        private async Task LoadActiveTabAsync()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;
            var seq = Interlocked.Increment(ref _loadSequence);

            IsLoading = true;
            HasErrorMessage = false;
            ErrorMessage = string.Empty;
            NotifyEmptyOverlays();

            try
            {
                switch (ActiveTab)
                {
                    case "PnL":
                        if (!_pnlLoaded) await LoadPnLAsync(ct);
                        break;
                    case "Sales":
                        await EnsureSalesFiltersLoadedAsync();
                        if (!ct.IsCancellationRequested && !_salesLoaded) await LoadSalesAsync(ct);
                        break;
                    case "Purchases":
                        if (!_purchasesLoaded) await LoadPurchasesAsync(ct);
                        break;
                    case "Expenses":
                        if (!_expensesLoaded) await LoadExpensesAsync(ct);
                        break;
                    case "Stock":
                        if (!_stockLoaded) await LoadStockAsync(ct);
                        break;
                    case "Liquidity":
                        if (!_liquidityLoaded) await LoadLiquidityAsync(ct);
                        break;
                    case "Debts":
                        if (!_debtsLoaded) await LoadDebtsAsync(ct);
                        break;
                }
            }
            catch (OperationCanceledException)
            {
                // Superseded by newer route/filter/tab action.
            }
            catch (Exception ex)
            {
                if (seq == _loadSequence)
                {
                    HasErrorMessage = true;
                    ErrorMessage = $"Impossible de charger l'onglet {ActiveTab} : {ex.Message}";
                }
            }
            finally
            {
                if (seq == _loadSequence)
                {
                    IsLoading = false;
                    NotifyEmptyOverlays();
                }
            }
        }

        private Dictionary<string, object> GetBaseParams() => new()
        {
            { "p_start_date", StartDate.ToString("yyyy-MM-dd") },
            { "p_end_date", EndDate.ToString("yyyy-MM-dd") },
            { "p_interval", SelectedInterval }
        };

        // ==================== LAZY SALES FILTERS ====================

        private async Task EnsureSalesFiltersLoadedAsync()
        {
            if (_filtersLoaded || _filtersLoading) return;
            _filtersLoading = true;

            try
            {
                var lookupCache = App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache;
                List<Profile> rawCustomers;
                List<Product> rawProducts;

                if (lookupCache != null)
                {
                    var customersTask = lookupCache.GetPartiesAsync("customer", deltaRefresh: false);
                    var productsTask = lookupCache.GetProductsAsync(deltaRefresh: false);
                    await Task.WhenAll(customersTask, productsTask);
                    rawCustomers = await customersTask;
                    rawProducts = await productsTask;
                }
                else
                {
                    rawCustomers = new List<Profile>();
                    rawProducts = new List<Product>();
                    const int pageSize = 1000;

                    int cOffset = 0;
                    while (true)
                    {
                        var cResp = await _supabaseService.Client.From<Profile>()
                            .Select("id, name")
                            .Filter("role", Postgrest.Constants.Operator.Equals, "customer")
                            .Order(p => p.Name, Postgrest.Constants.Ordering.Ascending)
                            .Range(cOffset, cOffset + pageSize - 1)
                            .Get();
                        var batch = cResp?.Models ?? new List<Profile>();
                        if (batch.Count == 0) break;
                        rawCustomers.AddRange(batch);
                        if (batch.Count < pageSize) break;
                        cOffset += pageSize;
                    }

                    int pOffset = 0;
                    while (true)
                    {
                        var pResp = await _supabaseService.Client.From<Product>()
                            .Select("id, name, brand")
                            .Order(p => p.Name, Postgrest.Constants.Ordering.Ascending)
                            .Range(pOffset, pOffset + pageSize - 1)
                            .Get();
                        var batch = pResp?.Models ?? new List<Product>();
                        if (batch.Count == 0) break;
                        rawProducts.AddRange(batch);
                        if (batch.Count < pageSize) break;
                        pOffset += pageSize;
                    }
                }

                var customers = rawCustomers
                    .Where(c => !string.IsNullOrEmpty(c.Id) && c.Id != Guid.Empty.ToString())
                    .OrderBy(c => c.Name)
                    .Select(c => new SelectableItem<Profile>(c, c.Name?.Trim() ?? "Client"))
                    .ToList();

                var products = rawProducts
                    .Where(p => p.Id != Guid.Empty)
                    .OrderBy(p => p.Name)
                    .ToList();

                var brands = products
                    .Where(p => !string.IsNullOrWhiteSpace(p.Brand) && p.Brand != "Toutes les Marques")
                    .Select(p => p.Brand!.Trim())
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .OrderBy(b => b)
                    .Select(b => new SelectableItem<string>(b, b))
                    .ToList();

                AvailableCustomers = new ObservableCollection<SelectableItem<Profile>>(customers);
                AvailableProducts = new ObservableCollection<SelectableItem<Product>>(
                    products.Select(p => new SelectableItem<Product>(p, p.Name ?? "Produit")));
                AvailableBrands = new ObservableCollection<SelectableItem<string>>(brands);

                _filtersLoaded = true;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Analytics filter load failed: {ex.Message}");
            }
            finally
            {
                _filtersLoading = false;
            }
        }

        private async Task UpdateCascadingFiltersAsync()
        {
            var selectedBrands = AvailableBrands.Where(b => b.IsSelected && !string.IsNullOrEmpty(b.Item))
                .Select(b => b.Item).ToList();
            var selectedProductIds = AvailableProducts.Where(p => p.IsSelected && p.Item.Id != Guid.Empty)
                .Select(p => p.Item.Id).ToList();

            var parameters = new Dictionary<string, object>();
            if (selectedBrands.Count > 0 && selectedBrands.Count < AvailableBrands.Count)
                parameters["p_brands"] = selectedBrands;
            if (selectedProductIds.Count > 0 && selectedProductIds.Count < AvailableProducts.Count)
                parameters["p_product_ids"] = selectedProductIds;

            List<string> validClientIds = new();
            try
            {
                var response = await _analyticsService.GetActiveClientsForFiltersAsync(parameters);
                if (!string.IsNullOrWhiteSpace(response?.Content))
                {
                    validClientIds = JsonSerializer.Deserialize<List<string>>(response.Content) ?? new();
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"Cascading client filter error: {ex.Message}");
                return;
            }

            var viewProducts = CollectionViewSource.GetDefaultView(AvailableProducts);
            var viewClients = CollectionViewSource.GetDefaultView(AvailableCustomers);

            viewProducts.Filter = selectedBrands.Count > 0
                ? item => item is SelectableItem<Product> p && selectedBrands.Contains(p.Item.Brand ?? string.Empty)
                : null;

            foreach (var p in AvailableProducts)
            {
                if (p.IsSelected && viewProducts.Filter != null && !viewProducts.Filter(p))
                    p.IsSelected = false;
            }

            viewClients.Filter = (selectedBrands.Count > 0 || selectedProductIds.Count > 0)
                ? item => item is SelectableItem<Profile> c && validClientIds.Contains(c.Item.Id ?? string.Empty)
                : null;

            foreach (var c in AvailableCustomers)
            {
                if (c.IsSelected && viewClients.Filter != null && !viewClients.Filter(c))
                    c.IsSelected = false;
            }
        }

        // ==================== TAB LOADERS ====================

        private async Task LoadPnLAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetComprehensiveFinancialReportAsync(new Dictionary<string, object>
            {
                { "p_start_date", StartDate.ToString("yyyy-MM-dd") },
                { "p_end_date", EndDate.ToString("yyyy-MM-dd") }
            });
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_comprehensive_financial_report.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("revenue", out var rev))
            {
                GrossSales = ReadDecimal(rev, "gross_sales");
                SalesReturns = ReadDecimal(rev, "sales_returns");
                NetSales = ReadDecimal(rev, "net_sales");
                CustomerReturnFees = ReadDecimal(rev, "customer_return_fees");
                InventoryGains = ReadDecimal(rev, "inventory_gains");
                RegisterSurpluses = ReadDecimal(rev, "register_surpluses");
                OtherIncome = ReadDecimal(rev, "other_income");
                TotalRevenue = ReadDecimal(rev, "total_revenue");
            }

            if (root.TryGetProperty("cogs", out var cogs))
            {
                GrossCogs = ReadDecimal(cogs, "gross_cogs");
                ReturnsCogs = ReadDecimal(cogs, "returns_cogs");
                CogsVariance = ReadDecimal(cogs, "cogs_variance");
                NetCogs = ReadDecimal(cogs, "net_cogs");
            }

            if (root.TryGetProperty("expenses", out var exp))
            {
                InventoryLosses = ReadDecimal(exp, "inventory_losses");
                RegisterShortages = ReadDecimal(exp, "register_shortages");
                SupplierReturnVariances = ReadDecimal(exp, "supplier_return_variances");
                OperatingExpenses = ReadDecimal(exp, "operating_expenses");
                TotalExpenses = ReadDecimal(exp, "total_expenses");
            }

            if (root.TryGetProperty("summary", out var sum))
            {
                GrossProfit = ReadDecimal(sum, "gross_profit");
                NetProfit = ReadDecimal(sum, "net_profit");
                OpenDeficitsCount = sum.TryGetProperty("open_deficits_count", out var odc) ? odc.GetInt32() : 0;
                OpenDeficitUnits = ReadDecimal(sum, "open_deficit_units");
            }

            PnlGrossMarginPercent = NetSales > 0 ? Math.Round((GrossProfit / NetSales) * 100m, 1) : 0m;
            PnlNetMarginPercent = NetSales > 0 ? Math.Round((NetProfit / NetSales) * 100m, 1) : 0m;
            _pnlLoaded = true;
        }

        private async Task LoadSalesAsync(CancellationToken ct)
        {
            var parameters = GetBaseParams();
            parameters["p_donut_grouping"] = SelectedGroupBy;

            var selectedClientIds = AvailableCustomers
                .Where(c => c.IsSelected && Guid.TryParse(c.Item.Id, out _))
                .Select(c => Guid.Parse(c.Item.Id!))
                .ToArray();
            var selectedProductIds = AvailableProducts
                .Where(p => p.IsSelected && p.Item.Id != Guid.Empty)
                .Select(p => p.Item.Id)
                .ToArray();
            var selectedBrands = AvailableBrands
                .Where(b => b.IsSelected && !string.IsNullOrWhiteSpace(b.Item))
                .Select(b => b.Item)
                .ToArray();

            if (selectedClientIds.Length > 0 && selectedClientIds.Length < AvailableCustomers.Count)
                parameters["p_target_client_ids"] = selectedClientIds;
            if (selectedProductIds.Length > 0 && selectedProductIds.Length < AvailableProducts.Count)
                parameters["p_target_product_ids"] = selectedProductIds;
            if (selectedBrands.Length > 0 && selectedBrands.Length < AvailableBrands.Count)
                parameters["p_target_brands"] = selectedBrands;

            var response = await _analyticsService.GetAnalyticsSalesAsync(parameters);
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_sales.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                TotalSalesBrut = ReadDecimal(sum, "brut");
                TotalSalesRemises = ReadDecimal(sum, "remises");
                TotalSalesRetours = ReadDecimal(sum, "retours");
                TotalSalesNet = ReadDecimal(sum, "net");
                SalesGrossMargin = ReadDecimal(sum, "gross_margin");
                SalesMarginPercent = ReadDecimal(sum, "margin_percent");
                SalesInvoiceCount = ReadInt(sum, "nb_factures");
                TotalSalesDiscountRate = TotalSalesBrut > 0 ? Math.Round((TotalSalesRemises / TotalSalesBrut) * 100m, 1) : 0m;
            }

            var (lineSeries, labels, hasLine) = BuildLineSeries(
                root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default,
                "revenue", "profit", "Chiffre d'Affaires", "Marge Brute", "#6366F1", "#10B981");

            SalesLineSeries = lineSeries;
            SalesXAxes = CreateDateAxes(labels);
            HasSalesLineData = hasLine;

            var (donutSeries, legend, totalText, hasDonut) = BuildDonutSeries(
                root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default, "revenue");
            SalesDonutSeries = donutSeries;
            SalesDonutLegend = legend;
            SalesDonutTotalText = totalText;
            HasSalesDonutData = hasDonut;

            var breakdown = new ObservableCollection<SalesBreakdownRow>();
            if (root.TryGetProperty("top_breakdown", out var tbEl) && tbEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in tbEl.EnumerateArray())
                {
                    breakdown.Add(new SalesBreakdownRow
                    {
                        Label = ReadString(item, "label", "Inconnu").Trim(),
                        Qty = ReadDecimal(item, "qty"),
                        Revenue = ReadDecimal(item, "revenue"),
                        Cogs = ReadDecimal(item, "cogs"),
                        Profit = ReadDecimal(item, "profit"),
                        MarginPercent = ReadDecimal(item, "margin_percent")
                    });
                }
            }
            SalesBreakdownItems = breakdown;
            _salesLoaded = true;
        }

        private async Task LoadPurchasesAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetAnalyticsPurchasesAsync(GetBaseParams());
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_purchases.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                TotalPurchasesBrut = ReadDecimal(sum, "brut");
                TotalPurchasesRemises = ReadDecimal(sum, "remises");
                TotalPurchasesRetours = ReadDecimal(sum, "retours");
                TotalPurchasesNet = ReadDecimal(sum, "net");
                PurchasesInvoiceCount = ReadInt(sum, "nb_factures");
            }

            var (lineSeries, labels, hasLine) = BuildLineSeries(
                root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default,
                "purchase_cost", "expense_cost", "Achats Nets", "Dépenses", "#3B82F6", "#EF4444");
            PurchasesLineSeries = lineSeries;
            PurchasesXAxes = CreateDateAxes(labels);
            HasPurchasesLineData = hasLine;

            var (donutSeries, legend, totalText, hasDonut) = BuildDonutSeries(
                root.TryGetProperty("donut_suppliers", out var donutEl) ? donutEl : default, "cost");
            PurchasesDonutSuppliers = donutSeries;
            PurchasesDonutLegend = legend;
            PurchasesDonutTotalText = totalText;
            HasPurchasesDonutData = hasDonut;

            var suppliers = new ObservableCollection<SupplierBreakdownRow>();
            if (donutEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in donutEl.EnumerateArray())
                {
                    suppliers.Add(new SupplierBreakdownRow
                    {
                        Label = ReadString(item, "label", "Fournisseur").Trim(),
                        InvoicesCount = ReadInt(item, "invoices_count"),
                        Cost = ReadDecimal(item, "cost")
                    });
                }
            }
            TopSuppliers = suppliers;
            _purchasesLoaded = true;
        }

        private async Task LoadExpensesAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetAnalyticsExpensesAsync(GetBaseParams());
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_expenses.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                ExpensesTotal = ReadDecimal(sum, "total_expenses");
                ExpensesCount = ReadInt(sum, "expense_count");
                ExpensesAverage = ReadDecimal(sum, "avg_expense");
                ExpensesTopCategory = ReadString(sum, "top_category", "Aucune");
            }

            var (lineSeries, labels, hasLine) = BuildLineSeries(
                root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default,
                "expense_cost", null, "Dépenses", null, "#EF4444", null);
            ExpensesLineSeries = lineSeries;
            ExpensesXAxes = CreateDateAxes(labels);
            HasExpensesLineData = hasLine;

            var (donutSeries, legend, totalText, hasDonut) = BuildDonutSeries(
                root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default, "cost");
            ExpensesDonutSeries = donutSeries;
            ExpensesDonutLegend = legend;
            ExpensesDonutTotalText = totalText;
            HasExpensesDonutData = hasDonut;

            var topList = new ObservableCollection<ExpenseDetail>();
            if (root.TryGetProperty("top_expenses", out var topEl) && topEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in topEl.EnumerateArray())
                {
                    topList.Add(new ExpenseDetail
                    {
                        TransactionId = ReadString(item, "Id"),
                        Amount = ReadDecimal(item, "Amount"),
                        Title = ReadString(item, "Title", "Dépense"),
                        Timestamp = DateTime.TryParse(ReadString(item, "Timestamp"), out var dt) ? dt.ToLocalTime() : DateTime.Now,
                        ExpenseCategoryName = ReadString(item, "ExpenseCategoryName", "Divers")
                    });
                }
            }
            TopExpenses = topList;
            _expensesLoaded = true;
        }

        private async Task LoadStockAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetAnalyticsInventoryAsync(GetBaseParams());
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_inventory.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                StockCurrentValue = ReadDecimal(sum, "current_stock_value");
                StockTotalUnits = ReadDecimal(sum, "total_units");
                StockActiveBatches = ReadInt(sum, "active_batches");
                StockLowCount = ReadInt(sum, "low_stock_count");
            }

            var (lineSeries, labels, hasLine) = BuildLineSeries(
                root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default,
                "stock_value", null, "Valeur du Stock (FIFO)", null, "#F59E0B", null);
            StockLineSeries = lineSeries;
            StockXAxes = CreateDateAxes(labels);
            HasStockLineData = hasLine;

            var (donutSeries, legend, totalText, hasDonut) = BuildDonutSeries(
                root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default, "stock_value");
            StockDonutSeries = donutSeries;
            StockDonutLegend = legend;
            StockDonutTotalText = totalText;
            HasStockDonutData = hasDonut;

            var products = new ObservableCollection<StockBreakdownRow>();
            if (root.TryGetProperty("top_products", out var tpEl) && tpEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in tpEl.EnumerateArray())
                {
                    products.Add(new StockBreakdownRow
                    {
                        Label = ReadString(item, "label", "Produit").Trim(),
                        Qty = ReadDecimal(item, "qty"),
                        StockValue = ReadDecimal(item, "stock_value")
                    });
                }
            }
            TopStockProducts = products;
            _stockLoaded = true;
        }

        private async Task LoadLiquidityAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetAnalyticsLiquidityAsync(GetBaseParams());
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_liquidity.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                LiquidityTotal = ReadDecimal(sum, "total_liquidity");
                LiquidityAdminBalance = ReadDecimal(sum, "admin_balance");
                LiquidityDriversBalance = ReadDecimal(sum, "drivers_balance");
                LiquidityOpenDriversCount = ReadInt(sum, "open_driver_count");
            }

            var (lineSeries, labels, hasLine) = BuildLineSeries(
                root.TryGetProperty("line_chart", out var lineEl) ? lineEl : default,
                "balance", null, "Liquidité Totale", null, "#10B981", null);
            LiquidityLineSeries = lineSeries;
            LiquidityXAxes = CreateDateAxes(labels);
            HasLiquidityLineData = hasLine;

            var (donutSeries, legend, totalText, hasDonut) = BuildDonutSeries(
                root.TryGetProperty("donut_chart", out var donutEl) ? donutEl : default, "balance");
            LiquidityDonutSeries = donutSeries;
            LiquidityDonutLegend = legend;
            LiquidityDonutTotalText = totalText;
            HasLiquidityDonutData = hasDonut;

            var registers = new ObservableCollection<RegisterBreakdownRow>();
            if (root.TryGetProperty("active_registers", out var regEl) && regEl.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in regEl.EnumerateArray())
                {
                    registers.Add(new RegisterBreakdownRow
                    {
                        Label = ReadString(item, "label", "Caisse").Trim(),
                        RegisterType = ReadString(item, "register_type", "Caisse"),
                        OpeningBalance = ReadDecimal(item, "opening_balance"),
                        Balance = ReadDecimal(item, "balance")
                    });
                }
            }
            ActiveRegisters = registers;
            _liquidityLoaded = true;
        }

        private async Task LoadDebtsAsync(CancellationToken ct)
        {
            var response = await _analyticsService.GetAnalyticsDebtsAsync(GetBaseParams());
            ct.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(response?.Content))
                throw new InvalidOperationException("Réponse vide de get_analytics_debts.");

            using var doc = JsonDocument.Parse(response.Content);
            var root = doc.RootElement;

            if (root.TryGetProperty("summary", out var sum))
            {
                CustomerDebtsTotal = ReadDecimal(sum, "customer_debts_total");
                CustomerDebtsCount = ReadInt(sum, "customer_count_in_debt");
                SupplierDebtsTotal = ReadDecimal(sum, "supplier_debts_total");
                SupplierDebtsCount = ReadInt(sum, "supplier_count_in_debt");
            }

            var (cLine, cLabels, hasCLine) = BuildLineSeries(
                root.TryGetProperty("customer_line_chart", out var cLineEl) ? cLineEl : default,
                "debt_value", null, "Créances Clients", null, "#3B82F6", null);
            CustomerDebtsLineSeries = cLine;
            CustomerDebtsXAxes = CreateDateAxes(cLabels);
            HasCustomerDebtsLineData = hasCLine;

            var (cDonut, cLegend, cTotal, hasCDonut) = BuildDonutSeries(
                root.TryGetProperty("customer_donut_chart", out var cDonutEl) ? cDonutEl : default, "debt_value");
            CustomerDebtsDonutSeries = cDonut;
            CustomerDebtsDonutLegend = cLegend;
            CustomerDebtsDonutTotalText = cTotal;
            HasCustomerDebtsDonutData = hasCDonut;
            CustomerDebtsBreakdown = ParseDebtBreakdown(cDonutEl);

            var (sLine, sLabels, hasSLine) = BuildLineSeries(
                root.TryGetProperty("supplier_line_chart", out var sLineEl) ? sLineEl : default,
                "debt_value", null, "Dettes Fournisseurs", null, "#EF4444", null);
            SupplierDebtsLineSeries = sLine;
            SupplierDebtsXAxes = CreateDateAxes(sLabels);
            HasSupplierDebtsLineData = hasSLine;

            var (sDonut, sLegend, sTotal, hasSDonut) = BuildDonutSeries(
                root.TryGetProperty("supplier_donut_chart", out var sDonutEl) ? sDonutEl : default, "debt_value");
            SupplierDebtsDonutSeries = sDonut;
            SupplierDebtsDonutLegend = sLegend;
            SupplierDebtsDonutTotalText = sTotal;
            HasSupplierDebtsDonutData = hasSDonut;
            SupplierDebtsBreakdown = ParseDebtBreakdown(sDonutEl);

            _debtsLoaded = true;
        }

        // ==================== CHART BUILDERS ====================

        private (ISeries[] Series, string[] Labels, bool HasAnyNonZeroData) BuildLineSeries(
            JsonElement lineChart,
            string valueProp1,
            string? valueProp2,
            string seriesTitle1,
            string? seriesTitle2,
            string color1,
            string? color2)
        {
            if (lineChart.ValueKind != JsonValueKind.Array || lineChart.GetArrayLength() == 0)
            {
                return (Array.Empty<ISeries>(), Array.Empty<string>(), false);
            }

            var labels = new List<string>();
            var values1 = new List<decimal>();
            var values2 = new List<decimal>();
            bool hasNonZero = false;

            foreach (var el in lineChart.EnumerateArray())
            {
                labels.Add(FormatAxisDateLabel(ReadString(el, "date"), SelectedInterval));
                var v1 = ReadDecimal(el, valueProp1);
                values1.Add(v1);
                if (v1 != 0) hasNonZero = true;

                if (!string.IsNullOrEmpty(valueProp2))
                {
                    var v2 = ReadDecimal(el, valueProp2);
                    values2.Add(v2);
                    if (v2 != 0) hasNonZero = true;
                }
            }

            var list = new List<ISeries>();
            var sk1 = SKColor.Parse(color1);
            list.Add(new LineSeries<decimal>
            {
                Name = seriesTitle1,
                Values = values1,
                Stroke = new SolidColorPaint(sk1, 2.5f),
                Fill = new SolidColorPaint(sk1.WithAlpha(35)),
                GeometrySize = values1.Count <= 35 ? 6 : 0,
                GeometryStroke = new SolidColorPaint(sk1, 2),
                LineSmoothness = 0.35
            });

            if (!string.IsNullOrEmpty(valueProp2) && !string.IsNullOrEmpty(color2))
            {
                var sk2 = SKColor.Parse(color2);
                list.Add(new LineSeries<decimal>
                {
                    Name = seriesTitle2 ?? valueProp2,
                    Values = values2,
                    Stroke = new SolidColorPaint(sk2, 2.5f),
                    Fill = new SolidColorPaint(sk2.WithAlpha(30)),
                    GeometrySize = values2.Count <= 35 ? 6 : 0,
                    GeometryStroke = new SolidColorPaint(sk2, 2),
                    LineSmoothness = 0.35
                });
            }

            return (list.ToArray(), labels.ToArray(), hasNonZero);
        }

        private (ISeries[] Series, ObservableCollection<ChartLegendItem> Legend, string TotalText, bool HasData) BuildDonutSeries(
            JsonElement donutChart,
            string valueProp)
        {
            if (donutChart.ValueKind != JsonValueKind.Array || donutChart.GetArrayLength() == 0)
            {
                return (Array.Empty<ISeries>(), new ObservableCollection<ChartLegendItem>(), "0 DA", false);
            }

            var rawItems = new List<(string Label, decimal Value)>();
            foreach (var el in donutChart.EnumerateArray())
            {
                var val = ReadDecimal(el, valueProp);
                if (val > 0)
                {
                    rawItems.Add((ReadString(el, "label", "Inconnu").Trim(), val));
                }
            }

            if (rawItems.Count == 0)
            {
                return (Array.Empty<ISeries>(), new ObservableCollection<ChartLegendItem>(), "0 DA", false);
            }

            decimal total = rawItems.Sum(x => x.Value);
            var series = new List<ISeries>();
            var legend = new ObservableCollection<ChartLegendItem>();
            decimal otherTotal = 0m;
            int colorIdx = 0;

            foreach (var (label, val) in rawItems)
            {
                if (total > 0 && (val / total) < 0.03m && rawItems.Count > 5)
                {
                    otherTotal += val;
                    continue;
                }

                string hex = ChartColors[colorIdx % ChartColors.Length];
                colorIdx++;

                series.Add(new PieSeries<decimal>
                {
                    Name = label,
                    Values = new[] { val },
                    InnerRadius = 56,
                    HoverPushout = 4,
                    Fill = new SolidColorPaint(SKColor.Parse(hex))
                });

                legend.Add(new ChartLegendItem
                {
                    Label = label,
                    PercentageText = total > 0 ? $"{((val / total) * 100m).ToString("0.#", FrCulture)}%" : "0%",
                    ValueText = $"{FormatShortNumber(val)} DA",
                    ColorHex = hex
                });
            }

            if (otherTotal > 0)
            {
                const string otherHex = "#64748B";
                series.Add(new PieSeries<decimal>
                {
                    Name = "Autres",
                    Values = new[] { otherTotal },
                    InnerRadius = 56,
                    HoverPushout = 4,
                    Fill = new SolidColorPaint(SKColor.Parse(otherHex))
                });

                legend.Add(new ChartLegendItem
                {
                    Label = "Autres",
                    PercentageText = total > 0 ? $"{((otherTotal / total) * 100m).ToString("0.#", FrCulture)}%" : "0%",
                    ValueText = $"{FormatShortNumber(otherTotal)} DA",
                    ColorHex = otherHex
                });
            }

            return (series.ToArray(), legend, $"{FormatShortNumber(total)} DA", true);
        }

        private static ObservableCollection<DebtBreakdownRow> ParseDebtBreakdown(JsonElement el)
        {
            var list = new ObservableCollection<DebtBreakdownRow>();
            if (el.ValueKind != JsonValueKind.Array) return list;

            foreach (var item in el.EnumerateArray())
            {
                list.Add(new DebtBreakdownRow
                {
                    Label = ReadString(item, "label", "Tiers").Trim(),
                    DebtValue = ReadDecimal(item, "debt_value")
                });
            }
            return list;
        }

        private static Axis[] CreateDateAxes(string[] labels) => new[]
        {
            new Axis
            {
                Labels = labels,
                TextSize = 11,
                MinStep = 1,
                LabelsRotation = labels.Length > 12 ? -25 : 0
            }
        };

        // ==================== HELPERS ====================

        private void NotifyEmptyOverlays()
        {
            OnPropertyChanged(nameof(ShowSalesLineEmpty));
            OnPropertyChanged(nameof(ShowSalesDonutEmpty));
            OnPropertyChanged(nameof(ShowPurchasesLineEmpty));
            OnPropertyChanged(nameof(ShowPurchasesDonutEmpty));
            OnPropertyChanged(nameof(ShowExpensesLineEmpty));
            OnPropertyChanged(nameof(ShowExpensesDonutEmpty));
            OnPropertyChanged(nameof(ShowStockLineEmpty));
            OnPropertyChanged(nameof(ShowStockDonutEmpty));
            OnPropertyChanged(nameof(ShowLiquidityLineEmpty));
            OnPropertyChanged(nameof(ShowLiquidityDonutEmpty));
            OnPropertyChanged(nameof(ShowCustomerDebtsLineEmpty));
            OnPropertyChanged(nameof(ShowCustomerDebtsDonutEmpty));
            OnPropertyChanged(nameof(ShowSupplierDebtsLineEmpty));
            OnPropertyChanged(nameof(ShowSupplierDebtsDonutEmpty));
        }

        private void ShowStatusMessage(string message) => _ = ShowStatusMessageAsync(message);

        private async Task ShowStatusMessageAsync(string message)
        {
            try
            {
                StatusBannerText = message;
                HasStatusBanner = true;
                await Task.Delay(4000);
                if (StatusBannerText == message)
                {
                    HasStatusBanner = false;
                }
            }
            catch
            {
                // Ignore status banner timing errors.
            }
        }

        private static string ComputeAutoInterval(DateTime start, DateTime end)
        {
            var days = (end.Date - start.Date).TotalDays;
            if (days >= 200) return "month";
            if (days > 60) return "week";
            return "day";
        }

        private static string DetectMatchingPreset(DateTime start, DateTime end)
        {
            var today = DateTime.Today;
            if (start.Date == today && end.Date == today) return "Today";
            if (start.Date == today.AddDays(-6) && end.Date == today) return "7Days";
            if (start.Date == new DateTime(today.Year, today.Month, 1) && end.Date == today) return "ThisMonth";
            var prev = today.AddMonths(-1);
            if (start.Date == new DateTime(prev.Year, prev.Month, 1) &&
                end.Date == new DateTime(prev.Year, prev.Month, DateTime.DaysInMonth(prev.Year, prev.Month)))
                return "LastMonth";
            return string.Empty;
        }

        private static string FormatAxisDateLabel(string rawDate, string interval)
        {
            if (!DateTime.TryParse(rawDate, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var dt))
                return rawDate;

            return interval switch
            {
                "year" => dt.ToString("yyyy", FrCulture),
                "month" => dt.ToString("MMM yy", FrCulture),
                _ => dt.ToString("dd/MM", FrCulture)
            };
        }

        private static string FormatShortNumber(decimal num)
        {
            if (Math.Abs(num) >= 1_000_000) return $"{(num / 1_000_000).ToString("0.##", FrCulture)}M";
            if (Math.Abs(num) >= 1_000) return $"{(num / 1_000).ToString("0.#", FrCulture)}K";
            return num.ToString("0.##", FrCulture);
        }

        private static string EscapeCsv(string? value)
        {
            if (string.IsNullOrEmpty(value)) return string.Empty;
            var cleaned = value.Replace("\r", " ").Replace("\n", " ").Replace("\"", "\"\"");
            return cleaned.Contains(';') ? $"\"{cleaned}\"" : cleaned;
        }

        private static decimal ReadDecimal(JsonElement element, string propName)
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propName, out var prop))
                return 0m;

            return prop.ValueKind switch
            {
                JsonValueKind.Number => prop.TryGetDecimal(out var val) ? val : (decimal)prop.GetDouble(),
                JsonValueKind.String => decimal.TryParse(prop.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var d) ? d : 0m,
                _ => 0m
            };
        }

        private static int ReadInt(JsonElement element, string propName)
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propName, out var prop))
                return 0;

            return prop.ValueKind switch
            {
                JsonValueKind.Number => prop.TryGetInt32(out var val) ? val : (int)Math.Round(prop.GetDouble()),
                JsonValueKind.String => int.TryParse(prop.GetString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var i) ? i : 0,
                _ => 0
            };
        }

        private static string ReadString(JsonElement element, string propName, string fallback = "")
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(propName, out var prop))
                return fallback;

            return prop.ValueKind == JsonValueKind.String ? (prop.GetString() ?? fallback) : fallback;
        }
    }
}
