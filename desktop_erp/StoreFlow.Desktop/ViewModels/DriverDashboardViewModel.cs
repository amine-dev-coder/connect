using System;
using System.Collections.ObjectModel;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DriverDashboardViewModel : ObservableObject
    {
        private readonly ICashRegisterService _cashRegisterService;
        private readonly SupabaseService _supabaseService;
        private Action<string>? _navigateAction;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(RefreshCommand))]
        [NotifyCanExecuteChangedFor(nameof(OpenRegisterCommand))]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasError))]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatus))]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private string _driverDisplayName = "Vendeur";

        [ObservableProperty]
        private string _asOfDateDisplay = string.Empty;

        // Summary KPIs
        [ObservableProperty]
        private decimal _todaySalesAmount;

        [ObservableProperty]
        private int _todaySalesCount;

        [ObservableProperty]
        private decimal _todayCollected;

        [ObservableProperty]
        private decimal _todayReturnsAmount;

        [ObservableProperty]
        private decimal _weekSalesAmount;

        [ObservableProperty]
        private int _weekSalesCount;

        [ObservableProperty]
        private decimal _monthSalesAmount;

        [ObservableProperty]
        private int _monthSalesCount;

        // Cash Register State
        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsRegisterClosed))]
        private bool _hasOpenRegister;

        [ObservableProperty]
        private decimal _cashRegisterBalance;

        [ObservableProperty]
        private decimal _cashRegisterOpeningBalance;

        // Personal KPI Targets
        [ObservableProperty]
        private bool _hasActiveMonthTarget;

        [ObservableProperty]
        private decimal _todayRevenueActual;

        [ObservableProperty]
        private decimal _todayRevenueTarget;

        [ObservableProperty]
        private double _todayRevenueProgressPct;

        [ObservableProperty]
        private decimal _monthRevenueActual;

        [ObservableProperty]
        private decimal _monthRevenueTarget;

        [ObservableProperty]
        private double _monthRevenueProgressPct;

        [ObservableProperty]
        private decimal _todayCollectionsActual;

        [ObservableProperty]
        private decimal _todayCollectionsTarget;

        [ObservableProperty]
        private double _todayCollectionsProgressPct;

        [ObservableProperty]
        private decimal _monthCollectionsActual;

        [ObservableProperty]
        private decimal _monthCollectionsTarget;

        [ObservableProperty]
        private double _monthCollectionsProgressPct;

        [ObservableProperty]
        private int _daysRemaining;

        [ObservableProperty]
        private DriverKpiExceptionData? _activeException;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasNoTodayTransactions))]
        private ObservableCollection<DriverTodayTransactionItem> _todayTransactions = new();

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasAssignedOrders))]
        private ObservableCollection<DriverAssignedOrderItem> _assignedOrders = new();

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasDueReminders))]
        private ObservableCollection<DriverDueReminderItem> _dueReminders = new();

        [ObservableProperty]
        private ObservableCollection<DriverKpiMonthBreakdown> _monthlyBreakdown = new();

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);
        public bool HasStatus => !string.IsNullOrWhiteSpace(StatusMessage);
        public bool IsRegisterClosed => !HasOpenRegister;
        public bool HasNoTodayTransactions => TodayTransactions.Count == 0;
        public bool HasAssignedOrders => AssignedOrders.Count > 0;
        public bool HasDueReminders => DueReminders.Count > 0;
        public bool HasActiveException => ActiveException != null;

        public bool CanCreatePosSale => _supabaseService.HasPermission(DriverPermissionKeys.SalesPos);
        public bool CanCollectCustomerDebt => _supabaseService.HasPermission(DriverPermissionKeys.DebtsCollectCustomer);
        public bool CanViewCashBalance => _supabaseService.HasPermission(DriverPermissionKeys.CashViewBalance);
        public bool CanManageCash =>
            _supabaseService.HasPermission(DriverPermissionKeys.CashViewBalance) ||
            _supabaseService.HasPermission(DriverPermissionKeys.CashTransfer) ||
            _supabaseService.HasPermission(DriverPermissionKeys.CashManualEntry);
        public bool CanOpenRegisterBtn => IsRegisterClosed && CanManageCash;

        public string CashRegisterBalanceDisplay => CanViewCashBalance ? $"{CashRegisterBalance:N2} DA" : "••• DA";
        public string CashRegisterOpeningDisplay => CanViewCashBalance
            ? $"Ouverture : {CashRegisterOpeningBalance:N2} DA  (Voir détails →)"
            : "Solde masqué (droit requis)";

        public string TodayRevenueProgressLabel => TodayRevenueTarget > 0
            ? $"{TodayRevenueActual:N0} / {TodayRevenueTarget:N0} DA ({TodayRevenueProgressPct:N0}%)"
            : $"{TodayRevenueActual:N0} DA (Aucun objectif)";

        public string MonthRevenueProgressLabel => MonthRevenueTarget > 0
            ? $"{MonthRevenueActual:N0} / {MonthRevenueTarget:N0} DA ({MonthRevenueProgressPct:N0}%)"
            : $"{MonthRevenueActual:N0} DA (Aucun objectif)";

        public string TodayCollectionsProgressLabel => TodayCollectionsTarget > 0
            ? $"{TodayCollectionsActual:N0} / {TodayCollectionsTarget:N0} DA ({TodayCollectionsProgressPct:N0}%)"
            : $"{TodayCollectionsActual:N0} DA (Aucun objectif)";

        public string MonthCollectionsProgressLabel => MonthCollectionsTarget > 0
            ? $"{MonthCollectionsActual:N0} / {MonthCollectionsTarget:N0} DA ({MonthCollectionsProgressPct:N0}%)"
            : $"{MonthCollectionsActual:N0} DA (Aucun objectif)";

        public DriverDashboardViewModel(
            ICashRegisterService cashRegisterService,
            SupabaseService supabaseService)
        {
            _cashRegisterService = cashRegisterService;
            _supabaseService = supabaseService;
            DriverDisplayName = _supabaseService.GetCurrentUserDisplayName();
        }

        public void SetNavigator(Action<string> navigateAction) => _navigateAction = navigateAction;

        private bool CanRunCommand() => !IsLoading;

        public async Task InitializeAsync()
        {
            await RefreshAsync();
        }

        [RelayCommand(CanExecute = nameof(CanRunCommand))]
        private async Task RefreshAsync()
        {
            if (IsLoading) return;
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                DriverDisplayName = _supabaseService.GetCurrentUserDisplayName();

                var ws = await _cashRegisterService.GetDriverDashboardWorkspaceAsync();

                AsOfDateDisplay = ws.AsOfDate;
                TodaySalesAmount = ws.Stats.TodaySalesAmount;
                TodaySalesCount = ws.Stats.TodaySalesCount;
                TodayCollected = ws.Stats.TodayCollected;
                TodayReturnsAmount = ws.Stats.TodayReturnsAmount;
                WeekSalesAmount = ws.Stats.WeekSalesAmount;
                WeekSalesCount = ws.Stats.WeekSalesCount;
                MonthSalesAmount = ws.Stats.MonthSalesAmount;
                MonthSalesCount = ws.Stats.MonthSalesCount;

                HasOpenRegister = ws.CashRegister != null && !ws.CashRegister.IsClosed;
                CashRegisterBalance = ws.CashRegister?.CurrentBalance ?? 0m;
                CashRegisterOpeningBalance = ws.CashRegister?.OpeningBalance ?? 0m;

                if (ws.KpiProgress != null)
                {
                    var kp = ws.KpiProgress;
                    HasActiveMonthTarget = kp.HasActiveMonthTarget;
                    DaysRemaining = kp.DaysRemaining;
                    TodayRevenueActual = kp.TodayRevenueActual;
                    TodayRevenueTarget = kp.TodayRevenueTarget;
                    MonthRevenueActual = kp.MonthRevenueActual;
                    MonthRevenueTarget = kp.MonthRevenueTarget;
                    TodayCollectionsActual = kp.TodayCollectionsActual;
                    TodayCollectionsTarget = kp.TodayCollectionsTarget;
                    MonthCollectionsActual = kp.MonthCollectionsActual;
                    MonthCollectionsTarget = kp.MonthCollectionsTarget;

                    TodayRevenueProgressPct = TodayRevenueTarget > 0 ? Math.Min(100.0, (double)(TodayRevenueActual / TodayRevenueTarget * 100m)) : 0;
                    MonthRevenueProgressPct = MonthRevenueTarget > 0 ? Math.Min(100.0, (double)(MonthRevenueActual / MonthRevenueTarget * 100m)) : 0;
                    TodayCollectionsProgressPct = TodayCollectionsTarget > 0 ? Math.Min(100.0, (double)(TodayCollectionsActual / TodayCollectionsTarget * 100m)) : 0;
                    MonthCollectionsProgressPct = MonthCollectionsTarget > 0 ? Math.Min(100.0, (double)(MonthCollectionsActual / MonthCollectionsTarget * 100m)) : 0;

                    ActiveException = kp.ActiveException;
                    MonthlyBreakdown = new ObservableCollection<DriverKpiMonthBreakdown>(kp.MonthlyBreakdown);
                }

                TodayTransactions = new ObservableCollection<DriverTodayTransactionItem>(ws.TodayTransactions);
                AssignedOrders = new ObservableCollection<DriverAssignedOrderItem>(ws.AssignedOrders);
                DueReminders = new ObservableCollection<DriverDueReminderItem>(ws.TodayReminders);

                NotifyComputedLabels();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur chargement espace vendeur : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand(CanExecute = nameof(CanRunCommand))]
        private async Task OpenRegisterAsync()
        {
            if (!CanManageCash)
            {
                ErrorMessage = "Permission requise : gestion de caisse non autorisée.";
                return;
            }
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                StatusMessage = string.Empty;

                var (ok, msg) = await _cashRegisterService.OpenDriverRegisterAsync();
                if (!ok)
                {
                    ErrorMessage = msg;
                    return;
                }

                StatusMessage = msg;
            }
            finally
            {
                IsLoading = false;
            }

            await RefreshAsync();
        }

        [RelayCommand]
        private void GoToPos()
        {
            if (CanCreatePosSale) _navigateAction?.Invoke("sales");
        }

        [RelayCommand]
        private void GoToCustomerDebts()
        {
            if (CanCollectCustomerDebt) _navigateAction?.Invoke("debts");
        }

        [RelayCommand]
        private void GoToMyCash()
        {
            if (CanManageCash) _navigateAction?.Invoke("cash");
        }

        [RelayCommand]
        private async Task OpenTransactionDetailsAsync(DriverTodayTransactionItem? item)
        {
            if (item == null || string.IsNullOrWhiteSpace(item.Id)) return;
            try
            {
                var txService = App.AppHost!.Services.GetRequiredService<ITransactionService>();
                var fullTx = await txService.GetTransactionByIdAsync(item.Id);
                if (fullTx == null) return;

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var win = new TransactionDetailsWindow
                {
                    DataContext = detailsVm,
                    Owner = Application.Current.MainWindow
                };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += async (_, _) => await RefreshAsync();
                win.ShowDialog();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Impossible d'ouvrir la pièce : {ex.Message}";
            }
        }

        private void NotifyComputedLabels()
        {
            OnPropertyChanged(nameof(HasActiveException));
            OnPropertyChanged(nameof(HasNoTodayTransactions));
            OnPropertyChanged(nameof(HasAssignedOrders));
            OnPropertyChanged(nameof(HasDueReminders));
            OnPropertyChanged(nameof(TodayRevenueProgressLabel));
            OnPropertyChanged(nameof(MonthRevenueProgressLabel));
            OnPropertyChanged(nameof(TodayCollectionsProgressLabel));
            OnPropertyChanged(nameof(MonthCollectionsProgressLabel));
            OnPropertyChanged(nameof(CanCreatePosSale));
            OnPropertyChanged(nameof(CanCollectCustomerDebt));
            OnPropertyChanged(nameof(CanViewCashBalance));
            OnPropertyChanged(nameof(CanManageCash));
            OnPropertyChanged(nameof(CanOpenRegisterBtn));
            OnPropertyChanged(nameof(CashRegisterBalanceDisplay));
            OnPropertyChanged(nameof(CashRegisterOpeningDisplay));
        }
    }
}
