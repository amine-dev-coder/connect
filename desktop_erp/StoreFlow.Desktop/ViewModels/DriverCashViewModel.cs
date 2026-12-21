using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DriverCashViewModel : ObservableObject
    {
        private readonly ICashRegisterService _cashRegisterService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly SupabaseService _supabaseService;
        private List<CashTransaction> _allTransactions = new();
        private bool _suppressSelectionLoad;
        private System.Threading.CancellationTokenSource? _txLoadCts;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(RefreshCommand))]
        [NotifyCanExecuteChangedFor(nameof(OpenRegisterCommand))]
        [NotifyCanExecuteChangedFor(nameof(TransferCashCommand))]
        [NotifyCanExecuteChangedFor(nameof(CloseRegisterCommand))]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasError))]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatus))]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private ObservableCollection<CashRegister> _myRegisters = new();

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(SelectedRegisterStatusText))]
        [NotifyPropertyChangedFor(nameof(CanOperateOnSelectedRegister))]
        private CashRegister? _selectedRegister;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsRegisterClosed))]
        [NotifyCanExecuteChangedFor(nameof(OpenRegisterCommand))]
        private CashRegister? _activeOpenRegister;

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _filteredTransactions = new();

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private ObservableCollection<TransferTargetRegisterOption> _transferTargets = new();

        [ObservableProperty]
        private TransferTargetRegisterOption? _selectedTransferTarget;

        [ObservableProperty]
        private string _adminCloseTargetLabel = "Caisse Admin";

        private TransferTargetRegisterOption? _adminCloseTarget;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool IsStrictDriverClose => !_supabaseService.IsAdmin;
        public bool CanViewCashBalance => _supabaseService.HasPermission(DriverPermissionKeys.CashViewBalance);
        public bool CanTransferCash => _supabaseService.HasPermission(DriverPermissionKeys.CashTransfer);
        public bool CanManualCashEntry => _supabaseService.HasPermission(DriverPermissionKeys.CashManualEntry);
        public bool ShowTransferSection => HasOpenRegister && CanTransferCash;
        public bool ShowCloseSection => HasOpenRegister && (IsAdmin || CanTransferCash);
        public bool ShowManualEntrySection => HasOpenRegister && CanManualCashEntry;

        public string SelectedBalanceDisplay => CanViewCashBalance
            ? $"{(SelectedRegister?.CurrentBalance ?? 0m):N2} DA"
            : "Solde masqué (droit requis)";
        public string InflowsDisplay => CanViewCashBalance ? $"+{TotalInflows:N2} DA" : "•••";
        public string OutflowsDisplay => CanViewCashBalance ? $"-{TotalOutflows:N2} DA" : "•••";

        [ObservableProperty]
        private string _manualEntryTitle = string.Empty;

        [ObservableProperty]
        private string _manualEntryAmountText = string.Empty;

        [ObservableProperty]
        private bool _manualEntryIsInflow = true;

        [ObservableProperty]
        private string _transferAmountText = string.Empty;

        [ObservableProperty]
        private string _transferNote = string.Empty;

        [ObservableProperty]
        private string _closingCountedAmountText = string.Empty;

        [ObservableProperty]
        private string _closingReason = string.Empty;

        [ObservableProperty]
        private decimal _totalInflows;

        [ObservableProperty]
        private decimal _totalOutflows;

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);
        public bool HasStatus => !string.IsNullOrWhiteSpace(StatusMessage);
        public bool HasOpenRegister => ActiveOpenRegister != null;
        public bool IsRegisterClosed => ActiveOpenRegister == null;
        public bool CanOperateOnSelectedRegister => SelectedRegister != null && !SelectedRegister.IsClosed;

        public string SelectedRegisterStatusText => SelectedRegister == null
            ? "Aucune caisse sélectionnée"
            : (SelectedRegister.IsClosed ? "Clôturée" : "Ouverte (Active)");

        public DriverCashViewModel(
            ICashRegisterService cashRegisterService,
            IPdfGenerationService pdfGenerationService,
            SupabaseService supabaseService)
        {
            _cashRegisterService = cashRegisterService;
            _pdfGenerationService = pdfGenerationService;
            _supabaseService = supabaseService;
        }

        private bool CanRun() => !IsLoading;
        private bool CanOpen() => !IsLoading && ActiveOpenRegister == null;
        private bool CanOperate() => !IsLoading && ActiveOpenRegister != null;

        public async Task InitializeAsync()
        {
            await RefreshAsync();
        }

        [RelayCommand(CanExecute = nameof(CanRun))]
        private async Task RefreshAsync()
        {
            if (IsLoading) return;
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var regs = await _cashRegisterService.GetDriverRegistersAsync();
                MyRegisters = new ObservableCollection<CashRegister>(regs);
                ActiveOpenRegister = regs.FirstOrDefault(r => !r.IsClosed);

                var prevId = SelectedRegister?.Id;
                _suppressSelectionLoad = true;
                try
                {
                    SelectedRegister = (!string.IsNullOrEmpty(prevId) ? regs.FirstOrDefault(r => r.Id == prevId) : null)
                        ?? ActiveOpenRegister
                        ?? regs.FirstOrDefault();
                }
                finally
                {
                    _suppressSelectionLoad = false;
                }

                var targets = await _cashRegisterService.GetTransferTargetRegistersAsync();
                var ownRegId = ActiveOpenRegister?.Id;
                var filteredTargets = targets.Where(t => !string.Equals(t.RegisterId, ownRegId, StringComparison.OrdinalIgnoreCase)).ToList();
                TransferTargets = new ObservableCollection<TransferTargetRegisterOption>(filteredTargets);
                _adminCloseTarget = filteredTargets.FirstOrDefault(t => string.Equals(t.DriverRole, "admin", StringComparison.OrdinalIgnoreCase));
                AdminCloseTargetLabel = _adminCloseTarget?.DisplayLabel ?? "Caisse Principale (Admin)";
                SelectedTransferTarget = _supabaseService.IsAdmin
                    ? TransferTargets.FirstOrDefault()
                    : (_adminCloseTarget ?? TransferTargets.FirstOrDefault());

                if (ActiveOpenRegister != null)
                {
                    ClosingCountedAmountText = ActiveOpenRegister.CurrentBalance.ToString("0.00", CultureInfo.InvariantCulture);
                }

                await LoadSelectedRegisterTransactionsAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur chargement caisse : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
                OnPropertyChanged(nameof(HasOpenRegister));
                OnPropertyChanged(nameof(IsRegisterClosed));
                OnPropertyChanged(nameof(CanViewCashBalance));
                OnPropertyChanged(nameof(CanTransferCash));
                OnPropertyChanged(nameof(CanManualCashEntry));
                OnPropertyChanged(nameof(ShowTransferSection));
                OnPropertyChanged(nameof(ShowCloseSection));
                OnPropertyChanged(nameof(ShowManualEntrySection));
                OnPropertyChanged(nameof(SelectedBalanceDisplay));
                OnPropertyChanged(nameof(InflowsDisplay));
                OnPropertyChanged(nameof(OutflowsDisplay));
            }
        }

        partial void OnSelectedRegisterChanged(CashRegister? value)
        {
            OnPropertyChanged(nameof(SelectedBalanceDisplay));
            if (_suppressSelectionLoad) return;
            _ = LoadSelectedRegisterTransactionsAsync();
        }

        partial void OnSearchQueryChanged(string value)
        {
            ApplyTransactionFilter();
        }

        private async Task LoadSelectedRegisterTransactionsAsync()
        {
            _txLoadCts?.Cancel();
            _txLoadCts?.Dispose();
            _txLoadCts = new System.Threading.CancellationTokenSource();
            var ct = _txLoadCts.Token;

            if (!CanViewCashBalance || SelectedRegister == null || string.IsNullOrEmpty(SelectedRegister.Id))
            {
                _allTransactions = new List<CashTransaction>();
                FilteredTransactions = new ObservableCollection<CashTransaction>();
                TotalInflows = 0;
                TotalOutflows = 0;
                OnPropertyChanged(nameof(InflowsDisplay));
                OnPropertyChanged(nameof(OutflowsDisplay));
                return;
            }

            try
            {
                var list = (await _cashRegisterService.GetRegisterTransactionsAsync(SelectedRegister.Id)).ToList();
                if (ct.IsCancellationRequested) return;
                _allTransactions = list;
                TotalInflows = list.Where(t => t.IsInflow).Sum(t => t.Amount);
                TotalOutflows = list.Where(t => !t.IsInflow).Sum(t => t.Amount);
                OnPropertyChanged(nameof(InflowsDisplay));
                OnPropertyChanged(nameof(OutflowsDisplay));
                ApplyTransactionFilter();
            }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested)
                    ErrorMessage = $"Erreur chargement mouvements : {ex.Message}";
            }
        }

        private void ApplyTransactionFilter()
        {
            var q = SearchQuery?.Trim();
            IEnumerable<CashTransaction> rows = _allTransactions;
            if (!string.IsNullOrWhiteSpace(q))
            {
                rows = rows.Where(t =>
                    (t.Title?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
                    (t.Category?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
                    (t.CounterpartyName?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false));
            }
            FilteredTransactions = new ObservableCollection<CashTransaction>(rows);
        }

        [RelayCommand(CanExecute = nameof(CanOpen))]
        private async Task OpenRegisterAsync()
        {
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

        [RelayCommand(CanExecute = nameof(CanOperate))]
        private async Task TransferCashAsync()
        {
            if (!CanTransferCash)
            {
                ErrorMessage = "Permission requise : transfert de caisse non autorisé.";
                return;
            }
            if (ActiveOpenRegister == null || string.IsNullOrEmpty(ActiveOpenRegister.Id)) return;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            if (SelectedTransferTarget == null)
            {
                ErrorMessage = "Veuillez sélectionner une caisse destinataire.";
                return;
            }

            if (!TryParseDecimal(TransferAmountText, out var amount) || amount <= 0)
            {
                ErrorMessage = "Montant de remise invalide.";
                return;
            }

            if (amount > ActiveOpenRegister.CurrentBalance)
            {
                ErrorMessage = $"Solde insuffisant ({ActiveOpenRegister.CurrentBalance:N2} DA disponibles).";
                return;
            }

            var confirm = MessageBox.Show(
                $"Confirmer la remise de {amount:N2} DA vers {SelectedTransferTarget.DisplayLabel} ?",
                "Confirmation de Remise",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);
            if (confirm != MessageBoxResult.Yes) return;

            try
            {
                IsLoading = true;
                var (ok, msg) = await _cashRegisterService.TransferDriverCashAsync(
                    ActiveOpenRegister.Id, SelectedTransferTarget, amount, TransferNote);
                if (!ok)
                {
                    ErrorMessage = msg;
                    return;
                }

                TransferAmountText = string.Empty;
                TransferNote = string.Empty;
                StatusMessage = msg;
            }
            finally
            {
                IsLoading = false;
            }
            await RefreshAsync();
        }

        [RelayCommand(CanExecute = nameof(CanOperate))]
        private async Task AddManualEntryAsync()
        {
            if (!CanManualCashEntry)
            {
                ErrorMessage = "Permission requise : opérations manuelles de caisse non autorisées.";
                return;
            }
            if (ActiveOpenRegister == null || string.IsNullOrEmpty(ActiveOpenRegister.Id)) return;

            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            if (!TryParseDecimal(ManualEntryAmountText, out var amount) || amount <= 0m)
            {
                ErrorMessage = "Montant invalide pour l'opération manuelle.";
                return;
            }

            if (string.IsNullOrWhiteSpace(ManualEntryTitle))
            {
                ErrorMessage = "Veuillez saisir un libellé / motif pour l'opération manuelle.";
                return;
            }

            try
            {
                IsLoading = true;
                var category = ManualEntryIsInflow ? "money income" : "expense";
                var (ok, msg) = await _cashRegisterService.AddManualCashEntryAsync(
                    ActiveOpenRegister.Id, amount, ManualEntryIsInflow, ManualEntryTitle, category);
                if (!ok)
                {
                    ErrorMessage = msg;
                    return;
                }

                ManualEntryAmountText = string.Empty;
                ManualEntryTitle = string.Empty;
                StatusMessage = msg;
            }
            finally
            {
                IsLoading = false;
            }

            await RefreshAsync();
        }

        [RelayCommand(CanExecute = nameof(CanOperate))]
        private async Task CloseRegisterAsync()
        {
            if (!IsAdmin && !CanTransferCash)
            {
                ErrorMessage = "Permission requise : le transfert vers l'admin est requis pour clôturer votre caisse.";
                return;
            }
            if (ActiveOpenRegister == null || string.IsNullOrEmpty(ActiveOpenRegister.Id)) return;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            var effectiveTarget = _supabaseService.IsAdmin
                ? SelectedTransferTarget
                : (_adminCloseTarget ?? SelectedTransferTarget);

            if (_supabaseService.IsAdmin && effectiveTarget == null)
            {
                ErrorMessage = "Veuillez sélectionner la caisse destinataire pour la remise de clôture.";
                return;
            }

            if (!TryParseDecimal(ClosingCountedAmountText, out var counted) || counted < 0)
            {
                ErrorMessage = "Montant compté invalide.";
                return;
            }

            decimal diff = Math.Round(counted - ActiveOpenRegister.CurrentBalance, 2);
            if (!_supabaseService.IsAdmin && diff != 0)
            {
                ErrorMessage = $"Écart détecté ({diff:+#,##0.00;-#,##0.00;0.00} DA) : la clôture stricte vendeur exige le montant exact.";
                return;
            }
            if (diff != 0 && string.IsNullOrWhiteSpace(ClosingReason))
            {
                ErrorMessage = $"Un écart de {diff:+#,##0.00;-#,##0.00;0.00} DA a été détecté : veuillez saisir un motif d'écart.";
                return;
            }

            var targetLabel = _supabaseService.IsAdmin
                ? effectiveTarget!.DisplayLabel
                : AdminCloseTargetLabel;

            var confirm = MessageBox.Show(
                $"Clôturer votre caisse et remettre {counted:N2} DA vers {targetLabel} ?\n(Solde théorique : {ActiveOpenRegister.CurrentBalance:N2} DA)",
                "Clôture de Caisse",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);
            if (confirm != MessageBoxResult.Yes) return;

            try
            {
                IsLoading = true;
                var (ok, msg) = await _cashRegisterService.CloseDriverRegisterAsync(
                    ActiveOpenRegister.Id,
                    effectiveTarget ?? new TransferTargetRegisterOption(),
                    counted,
                    ClosingReason);
                if (!ok)
                {
                    ErrorMessage = msg;
                    return;
                }

                ClosingReason = string.Empty;
                StatusMessage = msg;
            }
            finally
            {
                IsLoading = false;
            }
            await RefreshAsync();
        }

        [RelayCommand]
        private async Task ExportRegisterPdfAsync()
        {
            if (SelectedRegister == null) return;
            try
            {
                IsLoading = true;
                await _pdfGenerationService.GenerateCashRegisterReportPdfAsync(
                    SelectedRegister,
                    _allTransactions,
                    new List<CashRegisterAuditLog>(),
                    TotalInflows,
                    TotalOutflows,
                    SelectedRegister.ClosedAt);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur export PDF : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private static bool TryParseDecimal(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            var cleaned = raw.Trim().Replace(" ", "").Replace(",", ".");
            return decimal.TryParse(cleaned, NumberStyles.Number, CultureInfo.InvariantCulture, out value);
        }
    }
}
