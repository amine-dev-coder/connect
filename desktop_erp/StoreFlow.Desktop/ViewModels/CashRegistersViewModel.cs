using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CashRegistersViewModel : ObservableObject
    {
        private readonly ICashRegisterService _cashRegisterService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly SupabaseService _supabaseService;

        // Toutes les caisses récupérées depuis la base
        private List<CashRegister> _allRegisters = new();
        private List<CashTransaction> _allSelectedRegisterTransactions = new();
        private DateTime? _selectedRegisterClosedAt;
        private bool _isInitialized;

        [ObservableProperty]
        private ObservableCollection<CashRegister> _employeeRegisters = new();

        [ObservableProperty]
        private string _registerFilter = "Toutes";
        public List<string> AvailableFilters { get; } = new List<string> { "Toutes", "Ouvertes", "Fermées" };

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasAdminRegister))]
        [NotifyPropertyChangedFor(nameof(IsAdminRegisterMissing))]
        [NotifyPropertyChangedFor(nameof(AdminCashBalance))]
        [NotifyPropertyChangedFor(nameof(TotalCashAvailable))]
        [NotifyPropertyChangedFor(nameof(AdminStatusSubtitle))]
        private CashRegister? _myOpenRegister;

        public bool HasAdminRegister => MyOpenRegister != null;
        public bool IsAdminRegisterMissing => MyOpenRegister == null;
        public decimal AdminCashBalance => MyOpenRegister?.CurrentBalance ?? 0m;
        public int OpenDriversCount => _allRegisters.Count(r => !r.IsClosed && !r.IsAdminRegister);
        public decimal OpenDriversCashTotal => _allRegisters.Where(r => !r.IsClosed && !r.IsAdminRegister).Sum(r => r.CurrentBalance);
        public decimal TotalCashAvailable => AdminCashBalance + OpenDriversCashTotal;
        public string AdminStatusSubtitle => MyOpenRegister != null ? "Permanente (Active)" : "Non initialisée";

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _recentTransactions = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatusMessage))]
        private string _statusMessage = string.Empty;

        public bool HasStatusMessage => !string.IsNullOrWhiteSpace(StatusMessage);

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasErrorMessage))]
        private string _errorMessage = string.Empty;

        public bool HasErrorMessage => !string.IsNullOrWhiteSpace(ErrorMessage);

        public bool IsAdmin => _supabaseService.IsAdmin;

        [ObservableProperty]
        private CashRegister? _selectedEmployeeRegister;

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _selectedRegisterTransactions = new();

        [ObservableProperty]
        private ObservableCollection<CashRegisterAuditLog> _selectedRegisterAuditLogs = new();

        [ObservableProperty]
        private bool _isDetailsLoading;

        [ObservableProperty]
        private string _detailsSearchQuery = string.Empty;

        [ObservableProperty]
        private string _detailsDateFilter = "Tout";

        [ObservableProperty]
        private string _detailsTypeFilter = "Tout";

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsTransactionsTabActive))]
        [NotifyPropertyChangedFor(nameof(IsAuditTabActive))]
        private string _detailsActiveTab = "Transactions";

        public bool IsTransactionsTabActive => DetailsActiveTab == "Transactions";
        public bool IsAuditTabActive => DetailsActiveTab == "Audit";

        public bool IsDateFilterToday => DetailsDateFilter == "Aujourd'hui";
        public bool IsDateFilter7Days => DetailsDateFilter == "7 jours";
        public bool IsDateFilterMonth => DetailsDateFilter == "Ce mois";
        public bool IsDateFilterAll => DetailsDateFilter == "Tout";

        public bool IsTypeFilterAll => DetailsTypeFilter == "Tout";
        public bool IsTypeFilterInflows => DetailsTypeFilter == "Entrées";
        public bool IsTypeFilterOutflows => DetailsTypeFilter == "Sorties";
        public bool IsTypeFilterTransfers => DetailsTypeFilter == "Remises";

        public string DetailsModalTitle => SelectedEmployeeRegister == null
            ? "Détails de la Caisse"
            : (SelectedEmployeeRegister.IsAdminRegister
                ? $"Caisse Admin Permanente ({SelectedEmployeeRegister.DriverName})"
                : $"Détails de la Caisse — {SelectedEmployeeRegister.DriverName}");

        public string DetailsTypeBadgeLabel => SelectedEmployeeRegister?.IsAdminRegister == true
            ? "Caisse Admin Permanente"
            : "Caisse Livreur";

        public string DetailsStatusBadgeLabel => SelectedEmployeeRegister == null
            ? string.Empty
            : (SelectedEmployeeRegister.IsAdminRegister
                ? "Permanente"
                : (SelectedEmployeeRegister.IsClosed ? "Fermée" : "Ouverte"));

        public string DetailsStatusBadgeBackground => SelectedEmployeeRegister == null
            ? "#F1F5F9"
            : (SelectedEmployeeRegister.IsAdminRegister
                ? "#E0F2FE"
                : (SelectedEmployeeRegister.IsClosed ? "#F1F5F9" : "#DCFCE7"));

        public string DetailsStatusBadgeForeground => SelectedEmployeeRegister == null
            ? "#475569"
            : (SelectedEmployeeRegister.IsAdminRegister
                ? "#0369A1"
                : (SelectedEmployeeRegister.IsClosed ? "#475569" : "#166534"));

        public string DetailsOpenedAtText
        {
            get
            {
                if (SelectedEmployeeRegister?.OpenedAt == null) return "—";
                var dt = SelectedEmployeeRegister.OpenedAt.Value;
                var local = dt.Kind == DateTimeKind.Unspecified ? DateTime.SpecifyKind(dt, DateTimeKind.Utc).ToLocalTime() : dt.ToLocalTime();
                return local.ToString("dd/MM/yyyy HH:mm");
            }
        }

        public string DetailsClosedAtText => SelectedEmployeeRegister?.IsClosed == true
            ? (_selectedRegisterClosedAt.HasValue ? _selectedRegisterClosedAt.Value.ToString("dd/MM/yyyy HH:mm") : "Clôturée")
            : "En cours";

        public bool HasDetailsClosedAt => SelectedEmployeeRegister?.IsClosed == true;

        public decimal DetailsTotalInflows => _allSelectedRegisterTransactions.Where(t => t.IsInflow).Sum(t => t.Amount);
        public decimal DetailsTotalOutflows => _allSelectedRegisterTransactions.Where(t => !t.IsInflow).Sum(t => t.Amount);

        public string DetailsEndingAmountLabel => SelectedEmployeeRegister?.IsClosed == true
            ? "Remis à la Clôture"
            : "Solde Actif";

        public decimal DetailsEndingAmountValue => SelectedEmployeeRegister == null
            ? 0m
            : (SelectedEmployeeRegister.IsClosed
                ? (SelectedEmployeeRegister.ActualClosingBalance ?? 0m)
                : SelectedEmployeeRegister.DisplayBalance);

        public bool HasDetailsDiscrepancy => SelectedEmployeeRegister?.DiscrepancyAmount is decimal d && d != 0;

        public string DetailsDiscrepancyBannerText
        {
            get
            {
                if (SelectedEmployeeRegister?.DiscrepancyAmount is not decimal d || d == 0)
                    return string.Empty;

                var sign = d > 0 ? "+" : string.Empty;
                var reasonPart = string.IsNullOrWhiteSpace(SelectedEmployeeRegister.DiscrepancyReason)
                    ? string.Empty
                    : $"  —  Motif : {SelectedEmployeeRegister.DiscrepancyReason}";
                return $"Écart constaté à la clôture : {sign}{d:N2} DZD{reasonPart}";
            }
        }

        public string DetailsTransactionsTabLabel => $"Historique des Mouvements ({_allSelectedRegisterTransactions.Count})";
        public string DetailsAuditTabLabel => $"Journal d'Audit ({SelectedRegisterAuditLogs.Count})";
        public string DetailsFilteredCountText => $"{SelectedRegisterTransactions.Count} / {_allSelectedRegisterTransactions.Count} mouvement(s)";
        public bool IsTransactionsEmpty => !IsDetailsLoading && SelectedRegisterTransactions.Count == 0;
        public bool IsAuditLogsEmpty => !IsDetailsLoading && SelectedRegisterAuditLogs.Count == 0;

        // --- Modals State ---
        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isClosingModalVisible;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isDetailsModalVisible;

        public bool IsAnyModalVisible => IsClosingModalVisible || IsDetailsModalVisible;

        // --- Form Properties ---
        [ObservableProperty]
        private CashRegister? _selectedRegisterToClose;

        [ObservableProperty]
        private decimal _actualClosingBalanceForm;

        [ObservableProperty]
        private string _discrepancyReasonForm = string.Empty;

        public decimal ComputedDiscrepancy => SelectedRegisterToClose != null ? ActualClosingBalanceForm - SelectedRegisterToClose.CurrentBalance : 0;

        public CashRegistersViewModel(
            ICashRegisterService cashRegisterService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService,
            SupabaseService supabaseService)
        {
            _cashRegisterService = cashRegisterService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;
            _supabaseService = supabaseService;
        }

        public async Task InitializeAsync()
        {
            if (_isInitialized) return;
            _isInitialized = true;
            await LoadDashboardDataAsync();
        }

        [RelayCommand]
        public async Task LoadDashboardDataAsync()
        {
            if (IsLoading) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            
            try
            {
                var workspace = await _cashRegisterService.GetCashArchiveWorkspaceAsync(limit: 200);
                _allRegisters = workspace.Registers;
                MyOpenRegister = _allRegisters.FirstOrDefault(r => r.IsAdminRegister && !r.IsClosed);

                ApplyFilter();
                NotifyLiquiditySummaryChanged();

                if (MyOpenRegister != null && !string.IsNullOrEmpty(MyOpenRegister.Id))
                {
                    var details = await _cashRegisterService.GetCashRegisterDetailsAsync(MyOpenRegister.Id, txLimit: 50);
                    RecentTransactions = new ObservableCollection<CashTransaction>(details.Transactions);
                }
                else
                {
                    RecentTransactions.Clear();
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage($"Erreur lors du chargement du tableau de bord : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnRegisterFilterChanged(string value)
        {
            ApplyFilter();
        }

        private void ApplyFilter()
        {
            if (_allRegisters == null) return;
            
            IEnumerable<CashRegister> filtered = _allRegisters.Where(r => !r.IsAdminRegister);
            
            if (RegisterFilter == "Ouvertes")
                filtered = filtered.Where(r => !r.IsClosed);
            else if (RegisterFilter == "Fermées")
                filtered = filtered.Where(r => r.IsClosed);
                
            EmployeeRegisters = new ObservableCollection<CashRegister>(filtered);
        }

        private void NotifyLiquiditySummaryChanged()
        {
            OnPropertyChanged(nameof(HasAdminRegister));
            OnPropertyChanged(nameof(IsAdminRegisterMissing));
            OnPropertyChanged(nameof(AdminCashBalance));
            OnPropertyChanged(nameof(OpenDriversCount));
            OnPropertyChanged(nameof(OpenDriversCashTotal));
            OnPropertyChanged(nameof(TotalCashAvailable));
            OnPropertyChanged(nameof(AdminStatusSubtitle));
        }

        partial void OnActualClosingBalanceFormChanged(decimal value)
        {
            OnPropertyChanged(nameof(ComputedDiscrepancy));
        }

        // --- Explicit Initialization of Permanent Admin Register (Never Auto-Created) ---
        [RelayCommand]
        private async Task InitializeAdminRegisterAsync()
        {
            var confirm = MessageBox.Show(
                "Initialiser la caisse Admin permanente ? Elle restera ouverte en permanence pour recevoir les remises des livreurs.",
                "Initialiser Caisse Admin",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);
            if (confirm != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.InitializeAdminRegisterAsync();
                if (success)
                {
                    ShowStatusMessage(msg);
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        // --- Admin Exceptional Closure of a Driver Register ---
        [RelayCommand]
        private void ShowAdminCloseModal(CashRegister register)
        {
            if (register == null || register.IsClosed || register.IsAdminRegister) return;
            SelectedRegisterToClose = register;
            ActualClosingBalanceForm = register.CurrentBalance;
            DiscrepancyReasonForm = string.Empty;
            IsClosingModalVisible = true;
            OnPropertyChanged(nameof(ComputedDiscrepancy));
        }

        [RelayCommand]
        private async Task ConfirmAdminCloseAsync()
        {
            if (SelectedRegisterToClose == null || string.IsNullOrEmpty(SelectedRegisterToClose.Id)) return;

            if (ComputedDiscrepancy != 0 && string.IsNullOrWhiteSpace(DiscrepancyReasonForm))
            {
                MessageBox.Show("Vous avez un écart de caisse. Le motif est obligatoire.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var result = MessageBox.Show(
                $"Confirmer la clôture exceptionnelle de la caisse de {SelectedRegisterToClose.DriverName} avec un montant compté de {ActualClosingBalanceForm:N2} DZD ?\nLes fonds seront transférés vers la Caisse Admin permanente.",
                "Confirmation Clôture Exceptionnelle",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);
            if (result != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.AdminCloseDriverRegisterAsync(
                    SelectedRegisterToClose.Id,
                    ActualClosingBalanceForm,
                    DiscrepancyReasonForm);

                if (success)
                {
                    ShowStatusMessage(msg);
                    IsClosingModalVisible = false;
                    SelectedRegisterToClose = null;
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ReopenDriverRegisterAsync(CashRegister register)
        {
            if (register == null || !register.IsClosed || register.IsAdminRegister || string.IsNullOrEmpty(register.Id)) return;

            var confirm = MessageBox.Show(
                $"Réouvrir la caisse de {register.DriverName} du {register.OpenedAt:dd/MM/yyyy} ?",
                "Réouvrir la Caisse",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);
            if (confirm != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.ReopenDriverRegisterAsync(register.Id, "Réouverture par Admin");
                if (success)
                {
                    ShowStatusMessage(msg);
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void CancelModal()
        {
            IsClosingModalVisible = false;
            IsDetailsModalVisible = false;
            SelectedRegisterToClose = null;
            ActualClosingBalanceForm = 0;
            DiscrepancyReasonForm = string.Empty;
        }

        partial void OnDetailsSearchQueryChanged(string value) => ApplyDetailsFilters();
        partial void OnDetailsDateFilterChanged(string value)
        {
            OnPropertyChanged(nameof(IsDateFilterToday));
            OnPropertyChanged(nameof(IsDateFilter7Days));
            OnPropertyChanged(nameof(IsDateFilterMonth));
            OnPropertyChanged(nameof(IsDateFilterAll));
            ApplyDetailsFilters();
        }

        partial void OnDetailsTypeFilterChanged(string value)
        {
            OnPropertyChanged(nameof(IsTypeFilterAll));
            OnPropertyChanged(nameof(IsTypeFilterInflows));
            OnPropertyChanged(nameof(IsTypeFilterOutflows));
            OnPropertyChanged(nameof(IsTypeFilterTransfers));
            ApplyDetailsFilters();
        }

        [RelayCommand]
        private void SelectDetailsTab(string tab)
        {
            if (!string.IsNullOrWhiteSpace(tab))
            {
                DetailsActiveTab = tab;
            }
        }

        [RelayCommand]
        private void SelectDetailsDateFilter(string filter)
        {
            if (!string.IsNullOrWhiteSpace(filter))
            {
                DetailsDateFilter = filter;
            }
        }

        [RelayCommand]
        private void SelectDetailsTypeFilter(string filter)
        {
            if (!string.IsNullOrWhiteSpace(filter))
            {
                DetailsTypeFilter = filter;
            }
        }

        [RelayCommand]
        private async Task ShowRegisterDetailsAsync(CashRegister register)
        {
            if (register == null) return;
            
            SelectedEmployeeRegister = register;
            DetailsActiveTab = "Transactions";
            DetailsSearchQuery = string.Empty;
            DetailsDateFilter = "Tout";
            DetailsTypeFilter = "Tout";
            _allSelectedRegisterTransactions = new List<CashTransaction>();
            _selectedRegisterClosedAt = null;
            SelectedRegisterTransactions.Clear();
            SelectedRegisterAuditLogs.Clear();
            IsDetailsModalVisible = true;
            IsDetailsLoading = true;
            ErrorMessage = string.Empty;
            NotifyDetailsSummaryChanged();
            
            try
            {
                var details = await _cashRegisterService.GetCashRegisterDetailsAsync(register.Id!, txLimit: 500);
                var rawTransactions = details.Transactions;
                var auditLogs = details.AuditLogs;

                // Compute chronological running balance on full ledger before filtering
                var chronological = rawTransactions
                    .OrderBy(t => t.LocalTimestamp)
                    .ThenBy(t => t.CreatedAt)
                    .ToList();

                decimal running = register.OpeningBalance;
                foreach (var tx in chronological)
                {
                    running += tx.IsInflow ? tx.Amount : -tx.Amount;
                    tx.RunningBalance = running;
                }

                _allSelectedRegisterTransactions = chronological
                    .OrderByDescending(t => t.LocalTimestamp)
                    .ThenByDescending(t => t.CreatedAt)
                    .ToList();

                SelectedRegisterAuditLogs = new ObservableCollection<CashRegisterAuditLog>(auditLogs);

                if (register.IsClosed)
                {
                    var closeLog = auditLogs.FirstOrDefault(l =>
                        string.Equals(l.ActionType, "STRICT_CLOSE_REGISTER", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(l.ActionType, "ADMIN_EXCEPTIONAL_CLOSURE", StringComparison.OrdinalIgnoreCase));

                    _selectedRegisterClosedAt = closeLog?.LocalPerformedAt
                        ?? _allSelectedRegisterTransactions.FirstOrDefault()?.LocalTimestamp;
                }

                ApplyDetailsFilters();
            }
            catch (Exception ex)
            {
                ShowErrorMessage($"Erreur chargement détails de caisse : {ex.Message}");
            }
            finally
            {
                IsDetailsLoading = false;
                NotifyDetailsSummaryChanged();
            }
        }

        private void ApplyDetailsFilters()
        {
            IEnumerable<CashTransaction> query = _allSelectedRegisterTransactions;

            var nowLocal = DateTime.Now;
            if (DetailsDateFilter == "Aujourd'hui")
            {
                var todayStart = nowLocal.Date;
                query = query.Where(t => t.LocalTimestamp >= todayStart);
            }
            else if (DetailsDateFilter == "7 jours")
            {
                var sevenDaysAgo = nowLocal.Date.AddDays(-6);
                query = query.Where(t => t.LocalTimestamp >= sevenDaysAgo);
            }
            else if (DetailsDateFilter == "Ce mois")
            {
                var monthStart = new DateTime(nowLocal.Year, nowLocal.Month, 1);
                query = query.Where(t => t.LocalTimestamp >= monthStart);
            }

            if (DetailsTypeFilter == "Entrées")
            {
                query = query.Where(t => t.IsInflow);
            }
            else if (DetailsTypeFilter == "Sorties")
            {
                query = query.Where(t => !t.IsInflow);
            }
            else if (DetailsTypeFilter == "Remises")
            {
                query = query.Where(t => t.IsTransfer);
            }

            if (!string.IsNullOrWhiteSpace(DetailsSearchQuery))
            {
                var term = DetailsSearchQuery.Trim();
                query = query.Where(t =>
                    (!string.IsNullOrEmpty(t.DisplayTitleWithCounterparty) && t.DisplayTitleWithCounterparty.Contains(term, StringComparison.OrdinalIgnoreCase)) ||
                    (!string.IsNullOrEmpty(t.DisplayCategoryLabel) && t.DisplayCategoryLabel.Contains(term, StringComparison.OrdinalIgnoreCase)) ||
                    (!string.IsNullOrEmpty(t.CounterpartyName) && t.CounterpartyName.Contains(term, StringComparison.OrdinalIgnoreCase)) ||
                    t.Amount.ToString("N2", CultureInfo.InvariantCulture).Contains(term, StringComparison.OrdinalIgnoreCase) ||
                    t.Amount.ToString("0.##", CultureInfo.InvariantCulture).Contains(term, StringComparison.OrdinalIgnoreCase));
            }

            SelectedRegisterTransactions = new ObservableCollection<CashTransaction>(query);
            NotifyDetailsSummaryChanged();
        }

        private void NotifyDetailsSummaryChanged()
        {
            OnPropertyChanged(nameof(DetailsModalTitle));
            OnPropertyChanged(nameof(DetailsTypeBadgeLabel));
            OnPropertyChanged(nameof(DetailsStatusBadgeLabel));
            OnPropertyChanged(nameof(DetailsStatusBadgeBackground));
            OnPropertyChanged(nameof(DetailsStatusBadgeForeground));
            OnPropertyChanged(nameof(DetailsOpenedAtText));
            OnPropertyChanged(nameof(DetailsClosedAtText));
            OnPropertyChanged(nameof(HasDetailsClosedAt));
            OnPropertyChanged(nameof(DetailsTotalInflows));
            OnPropertyChanged(nameof(DetailsTotalOutflows));
            OnPropertyChanged(nameof(DetailsEndingAmountLabel));
            OnPropertyChanged(nameof(DetailsEndingAmountValue));
            OnPropertyChanged(nameof(HasDetailsDiscrepancy));
            OnPropertyChanged(nameof(DetailsDiscrepancyBannerText));
            OnPropertyChanged(nameof(DetailsTransactionsTabLabel));
            OnPropertyChanged(nameof(DetailsAuditTabLabel));
            OnPropertyChanged(nameof(DetailsFilteredCountText));
            OnPropertyChanged(nameof(IsTransactionsEmpty));
            OnPropertyChanged(nameof(IsAuditLogsEmpty));
        }

        [RelayCommand]
        private async Task OpenLinkedTransactionAsync(CashTransaction? cashTx)
        {
            if (cashTx == null || string.IsNullOrWhiteSpace(cashTx.TransactionId)) return;

            try
            {
                IsDetailsLoading = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(cashTx.TransactionId);
                if (fullTx == null)
                {
                    MessageBox.Show("La pièce liée est introuvable ou a été supprimée.", "Pièce Introuvable", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var detailsWindow = new Views.TransactionDetailsWindow
                {
                    DataContext = detailsVm
                };
                detailsVm.CloseRequested += (_, _) => detailsWindow.Close();

                if (Application.Current.MainWindow != null && Application.Current.MainWindow.IsVisible)
                {
                    detailsWindow.Owner = Application.Current.MainWindow;
                }

                detailsWindow.ShowDialog();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Impossible d'ouvrir la pièce : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsDetailsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ExportRegisterPdfAsync()
        {
            if (SelectedEmployeeRegister == null) return;

            try
            {
                IsDetailsLoading = true;
                await _pdfGenerationService.GenerateCashRegisterReportPdfAsync(
                    SelectedEmployeeRegister,
                    SelectedRegisterTransactions.ToList(),
                    SelectedRegisterAuditLogs.ToList(),
                    DetailsTotalInflows,
                    DetailsTotalOutflows,
                    _selectedRegisterClosedAt);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la génération du PDF : {ex.Message}", "Erreur PDF", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsDetailsLoading = false;
            }
        }

        [RelayCommand]
        private void ExportRegisterCsv()
        {
            if (SelectedEmployeeRegister == null) return;

            try
            {
                var safeName = string.Join("_", (SelectedEmployeeRegister.DriverName ?? "Caisse").Split(Path.GetInvalidFileNameChars()));
                var dialog = new SaveFileDialog
                {
                    Filter = "Fichier CSV (*.csv)|*.csv",
                    FileName = $"Journal_Caisse_{safeName}_{DateTime.Now:yyyyMMdd_HHmm}.csv",
                    Title = "Exporter le journal de caisse (CSV)"
                };

                if (dialog.ShowDialog() != true) return;

                var sb = new StringBuilder();
                sb.AppendLine("Date/Heure;Type;Libelle;Contrepartie;Entree (DZD);Sortie (DZD);Solde Apres (DZD)");

                foreach (var tx in SelectedRegisterTransactions)
                {
                    string inflow = tx.IsInflow ? tx.Amount.ToString("0.00", CultureInfo.InvariantCulture) : "0.00";
                    string outflow = !tx.IsInflow ? tx.Amount.ToString("0.00", CultureInfo.InvariantCulture) : "0.00";
                    string running = tx.RunningBalance.ToString("0.00", CultureInfo.InvariantCulture);

                    sb.AppendLine(string.Join(";", new[]
                    {
                        EscapeCsv(tx.DisplayDateTime),
                        EscapeCsv(tx.DisplayCategoryLabel),
                        EscapeCsv(tx.Title ?? string.Empty),
                        EscapeCsv(tx.CounterpartyName ?? string.Empty),
                        inflow,
                        outflow,
                        running
                    }));
                }

                File.WriteAllText(dialog.FileName, sb.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
                ShowStatusMessage("Export CSV enregistré avec succès.");
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de l'export CSV : {ex.Message}", "Erreur CSV", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        private static string EscapeCsv(string input)
        {
            if (string.IsNullOrEmpty(input)) return string.Empty;
            var cleaned = input.Replace("\r", " ").Replace("\n", " ");
            if (cleaned.Contains(';') || cleaned.Contains('"'))
            {
                return $"\"{cleaned.Replace("\"", "\"\"")}\"";
            }
            return cleaned;
        }

        private void ShowStatusMessage(string message)
        {
            StatusMessage = message;
            ClearMessageAfterDelay(true);
        }

        private void ShowErrorMessage(string message)
        {
            ErrorMessage = message;
            ClearMessageAfterDelay(false);
        }

        private void ClearMessageAfterDelay(bool isStatus)
        {
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            timer.Tick += (s, e) =>
            {
                if (isStatus) StatusMessage = string.Empty;
                else ErrorMessage = string.Empty;
                timer.Stop();
            };
            timer.Start();
        }
    }
}
