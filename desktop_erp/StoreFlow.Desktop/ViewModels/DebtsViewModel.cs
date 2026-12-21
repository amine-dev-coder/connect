using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DebtsViewModel : ObservableObject, IDisposable
    {
        private readonly IDebtService _debtService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ICustomerService _customerService;
        private readonly ISupplierService _supplierService;
        private readonly SupabaseService _supabaseService;

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private List<ExpenseRegisterOptionDto> _openRegisters = new();

        public CollectionRemindersViewModel CollectionRemindersVM { get; }

        [ObservableProperty] private bool _isClientContext = true; // True = Créances Clients, False = Dettes Fournisseurs
        [ObservableProperty] private DebtWorkspaceSummaryDto _summary = new();
        [ObservableProperty] private ObservableCollection<DebtorWorkspaceItemDto> _debtors = new();
        [ObservableProperty] private DebtorWorkspaceItemDto? _selectedDebtor;
        [ObservableProperty] private int _totalCount;
        [ObservableProperty] private decimal _filteredDebtSum;

        // Filters & Sort
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private string _selectedFilterMode = "debtors"; // debtors, overdue_30, overdue_60, credits, all
        [ObservableProperty] private string _selectedSortOption = "Plus grand solde";

        public ObservableCollection<string> SortOptions { get; } = new()
        {
            "Plus grand solde", "Plus ancien retard", "Plus petit solde", "Nom A→Z"
        };

        // Pagination
        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 50;
        public int TotalPages => Math.Max(1, (int)Math.Ceiling((double)TotalCount / Math.Max(PageSize, 1)));
        public string PaginationSummary => TotalCount == 0
            ? "Aucun tiers trouvé"
            : $"{(CurrentPage - 1) * PageSize + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} • Total filtré : {FilteredDebtSum:N2} DA";

        // UI State & Reminders
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _statusMessage = string.Empty;
        [ObservableProperty] private bool _isCollectionRemindersVisible;
        [ObservableProperty] private int _pendingRemindersCount;

        // Strict context-isolated UI properties
        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanShowRemindersButton => IsAdmin && IsClientContext;
        public bool CanCollectOrPay => IsClientContext
            ? _supabaseService.HasPermission(DriverPermissionKeys.DebtsCollectCustomer)
            : _supabaseService.HasPermission(DriverPermissionKeys.DebtsPaySupplier);
        public bool CanApplyDebtDiscount => _supabaseService.HasPermission(DriverPermissionKeys.DebtsApplyDiscount);

        public string PageTitle => IsClientContext ? "Créances Clients" : "Dettes Fournisseurs";
        public string PageSubtitle => IsClientContext
            ? "Suivi des créances clients, factures impayées (#FAC-), ancienneté et encaissements FIFO / PE"
            : "Suivi des dettes fournisseurs, achats impayés (#ACH-), ancienneté et règlements FIFO / PE";

        public string PrimaryKpiTitle => IsClientContext ? "TOTAL CRÉANCES CLIENTS" : "TOTAL DETTES FOURNISSEURS";
        public string PrimaryKpiAccent => IsClientContext ? "#0284C7" : "#D97706";
        public string PrimaryActionLabel => IsClientContext ? "💵 Encaisser une créance" : "💸 Régler une dette";
        public string PrimaryActionBg => IsClientContext ? "#059669" : "#2563EB";
        public string RowActionLabel => IsClientContext ? "💵 Encaisser" : "💸 Régler";
        public string PartyTypeHeader => IsClientContext ? "CLIENT" : "FOURNISSEUR";
        public string CreditsKpiTitle => IsClientContext ? "AVANCES / CRÉDITS CLIENTS" : "AVANCES FOURNISSEURS";
        public string SearchPlaceholder => IsClientContext
            ? "Rechercher client par nom, téléphone ou wilaya..."
            : "Rechercher fournisseur par nom, téléphone, wilaya ou RC/NIF...";
        public string InvoicesHeaderLabel => IsClientContext
            ? "Factures clients impayées (#FAC)"
            : "Achats fournisseurs impayés (#ACH)";

        public bool IsFilterDebtors => SelectedFilterMode == "debtors";
        public bool IsFilterOverdue30 => SelectedFilterMode == "overdue_30";
        public bool IsFilterOverdue60 => SelectedFilterMode == "overdue_60";
        public bool IsFilterCredits => SelectedFilterMode == "credits";
        public bool IsFilterAll => SelectedFilterMode == "all";
        public bool HasSelectedDebtor => SelectedDebtor != null;

        partial void OnIsClientContextChanged(bool value)
        {
            OnPropertyChanged(nameof(PageTitle));
            OnPropertyChanged(nameof(PageSubtitle));
            OnPropertyChanged(nameof(PrimaryKpiTitle));
            OnPropertyChanged(nameof(PrimaryKpiAccent));
            OnPropertyChanged(nameof(PrimaryActionLabel));
            OnPropertyChanged(nameof(PrimaryActionBg));
            OnPropertyChanged(nameof(RowActionLabel));
            OnPropertyChanged(nameof(PartyTypeHeader));
            OnPropertyChanged(nameof(CreditsKpiTitle));
            OnPropertyChanged(nameof(SearchPlaceholder));
            OnPropertyChanged(nameof(InvoicesHeaderLabel));
            OnPropertyChanged(nameof(CanShowRemindersButton));
            OnPropertyChanged(nameof(CanCollectOrPay));
            OnPropertyChanged(nameof(CanApplyDebtDiscount));
        }

        partial void OnSelectedDebtorChanged(DebtorWorkspaceItemDto? value)
        {
            OnPropertyChanged(nameof(HasSelectedDebtor));
        }

        private bool _suppressFilterLoad;

        partial void OnSelectedFilterModeChanged(string value)
        {
            OnPropertyChanged(nameof(IsFilterDebtors));
            OnPropertyChanged(nameof(IsFilterOverdue30));
            OnPropertyChanged(nameof(IsFilterOverdue60));
            OnPropertyChanged(nameof(IsFilterCredits));
            OnPropertyChanged(nameof(IsFilterAll));
            if (!_suppressFilterLoad)
                _ = LoadWorkspaceAsync(resetPage: true);
        }

        partial void OnSelectedSortOptionChanged(string value)
        {
            _ = LoadWorkspaceAsync(resetPage: true);
        }

        partial void OnSearchQueryChanged(string value)
        {
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            _searchDebounceCts = new CancellationTokenSource();
            var token = _searchDebounceCts.Token;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(320, token);
                    if (token.IsCancellationRequested) return;
                    Application.Current?.Dispatcher.Invoke(() =>
                    {
                        _ = LoadWorkspaceAsync(resetPage: true);
                    });
                }
                catch (OperationCanceledException) { }
            }, token);
        }

        public DebtsViewModel(
            IDebtService debtService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService,
            ICustomerService customerService,
            ISupplierService supplierService,
            SupabaseService supabaseService)
        {
            _debtService = debtService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;
            _customerService = customerService;
            _supplierService = supplierService;
            _supabaseService = supabaseService;

            CollectionRemindersVM = new CollectionRemindersViewModel(customerService, supabaseService, debtService);
            CollectionRemindersVM.CloseRequested += async (_, _) =>
            {
                IsCollectionRemindersVisible = false;
                _ = LoadPendingRemindersCountAsync();
                if (CollectionRemindersVM.AnyPaymentCollected)
                {
                    await LoadWorkspaceAsync(resetPage: false);
                }
            };
        }

        public void ApplyRoute(bool isClientContext, string filterMode = "debtors")
        {
            _suppressFilterLoad = true;
            try
            {
                IsClientContext = isClientContext;
                SelectedFilterMode = string.IsNullOrWhiteSpace(filterMode) ? "debtors" : filterMode;
            }
            finally
            {
                _suppressFilterLoad = false;
            }
            _ = LoadDataAsync();
        }

        public async Task LoadDataAsync()
        {
            await LoadWorkspaceAsync(resetPage: true);
            if (IsClientContext)
                _ = LoadPendingRemindersCountAsync();
        }

        [RelayCommand]
        private void SetFilterMode(string mode)
        {
            if (string.IsNullOrWhiteSpace(mode)) return;
            SelectedFilterMode = mode;
        }

        [RelayCommand]
        private async Task RefreshAsync()
        {
            await LoadWorkspaceAsync(resetPage: false);
            if (IsClientContext)
                _ = LoadPendingRemindersCountAsync();
        }

        [RelayCommand]
        private async Task PreviousPageAsync()
        {
            if (CurrentPage <= 1) return;
            CurrentPage--;
            await LoadWorkspaceAsync(resetPage: false);
        }

        [RelayCommand]
        private async Task NextPageAsync()
        {
            if (CurrentPage >= TotalPages) return;
            CurrentPage++;
            await LoadWorkspaceAsync(resetPage: false);
        }

        private string MapSortOptionToSql() => SelectedSortOption switch
        {
            "Plus ancien retard" => "age_desc",
            "Plus petit solde" => "debt_asc",
            "Nom A→Z" => "name_asc",
            _ => "debt_desc"
        };

        public async Task LoadWorkspaceAsync(bool resetPage = false)
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;

            if (resetPage) CurrentPage = 1;

            var prevSelectedId = SelectedDebtor?.Id;
            IsLoading = true;
            ErrorMessage = string.Empty;

            try
            {
                var ws = await _debtService.GetDebtsWorkspaceAsync(
                    partyType: IsClientContext ? "customer" : "supplier",
                    filterMode: SelectedFilterMode,
                    search: SearchQuery,
                    sortBy: MapSortOptionToSql(),
                    minAgeDays: 0,
                    page: CurrentPage,
                    pageSize: PageSize,
                    cancellationToken: ct);

                if (ct.IsCancellationRequested) return;

                Summary = ws.Summary;
                TotalCount = ws.TotalCount;
                FilteredDebtSum = ws.FilteredDebtSum;
                _openRegisters = ws.OpenRegisters;

                Debtors = new ObservableCollection<DebtorWorkspaceItemDto>(ws.Items);
                SelectedDebtor = !string.IsNullOrEmpty(prevSelectedId)
                    ? Debtors.FirstOrDefault(d => d.Id == prevSelectedId) ?? Debtors.FirstOrDefault()
                    : Debtors.FirstOrDefault();

                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(PaginationSummary));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement : {ex.Message}";
            }
            finally
            {
                if (!ct.IsCancellationRequested)
                    IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenPaymentDialogAsync(DebtorWorkspaceItemDto? party)
        {
            if (!CanCollectOrPay)
            {
                ErrorMessage = IsClientContext
                    ? "Permission requise : encaissement des créances clients non autorisé."
                    : "Permission requise : règlement des dettes fournisseurs non autorisé.";
                return;
            }
            var target = party ?? SelectedDebtor;
            if (target == null)
            {
                MessageBox.Show("Veuillez sélectionner un tiers d'abord.", "Sélection requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var dlg = new DebtPaymentWindow(target, IsClientContext, _openRegisters, targetInvoice: null, allowDiscount: CanApplyDebtDiscount);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                dlg.Owner = Application.Current.MainWindow;

            if (dlg.ShowDialog() != true) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId))
                {
                    ErrorMessage = "Utilisateur non authentifié. Reconnectez-vous.";
                    return;
                }

                var allocRes = await _debtService.ProcessPaymentAllocationDetailedAsync(
                    target.Id,
                    IsClientContext ? "customer" : "supplier",
                    dlg.PaymentAmount,
                    dlg.PaymentMethod,
                    dlg.Notes,
                    userId,
                    dlg.SelectedRegisterId,
                    Guid.NewGuid().ToString("N"),
                    dlg.PaymentDiscount);

                if (!allocRes.Success)
                {
                    ErrorMessage = allocRes.Message;
                    return;
                }

                var settledDesc = dlg.PaymentDiscount > 0m
                    ? $"{dlg.PaymentAmount:N2} DA + remise {dlg.PaymentDiscount:N2} DA"
                    : $"{dlg.PaymentAmount:N2} DA";
                StatusMessage = IsClientContext
                    ? $"Encaissement ({settledDesc}) enregistré pour {target.Name} (Nouveau solde : {allocRes.NewDebt:N2} DA)."
                    : $"Règlement ({settledDesc}) enregistré pour {target.Name} (Nouveau solde : {allocRes.NewDebt:N2} DA).";

                if (dlg.PrintReceipt && !string.IsNullOrWhiteSpace(allocRes.TransactionId))
                {
                    var tx = await _transactionService.GetTransactionByIdAsync(allocRes.TransactionId);
                    if (tx != null)
                    {
                        await _pdfGenerationService.GenerateTransactionPdfAsync(tx, new List<TransactionItem>());
                    }
                }

                await LoadWorkspaceAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du règlement : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenExclusivePaymentForInvoiceAsync(OpenInvoiceItemDto? invoice)
        {
            if (!CanCollectOrPay)
            {
                ErrorMessage = IsClientContext
                    ? "Permission requise : encaissement des créances clients non autorisé."
                    : "Permission requise : règlement des dettes fournisseurs non autorisé.";
                return;
            }
            if (invoice == null || SelectedDebtor == null) return;

            var dlg = new DebtPaymentWindow(SelectedDebtor, IsClientContext, _openRegisters, targetInvoice: invoice);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                dlg.Owner = Application.Current.MainWindow;

            if (dlg.ShowDialog() != true) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId))
                {
                    ErrorMessage = "Utilisateur non authentifié.";
                    return;
                }

                var (success, message, paymentTxId) = IsClientContext
                    ? await _transactionService.ExecuteExclusivePaymentDetailedAsync(
                        invoice.Id.ToString(), dlg.PaymentAmount, dlg.PaymentMethod,
                        string.IsNullOrWhiteSpace(dlg.Notes) ? $"Paiement exclusif {invoice.DocRef}" : dlg.Notes,
                        userId, dlg.SelectedRegisterId)
                    : await _transactionService.ExecuteSupplierExclusivePaymentDetailedAsync(
                        invoice.Id.ToString(), dlg.PaymentAmount, dlg.PaymentMethod,
                        string.IsNullOrWhiteSpace(dlg.Notes) ? $"Paiement exclusif {invoice.DocRef}" : dlg.Notes,
                        userId, dlg.SelectedRegisterId);

                if (!success)
                {
                    ErrorMessage = message;
                    return;
                }

                StatusMessage = $"Paiement exclusif de {dlg.PaymentAmount:N2} DA appliqué sur {invoice.DocRef}.";

                if (dlg.PrintReceipt && !string.IsNullOrWhiteSpace(paymentTxId))
                {
                    var paymentTx = await _transactionService.GetTransactionByIdAsync(paymentTxId);
                    if (paymentTx != null)
                    {
                        await _pdfGenerationService.GenerateTransactionPdfAsync(paymentTx, new List<TransactionItem>());
                    }
                }

                await LoadWorkspaceAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du paiement exclusif : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenInvoiceDetailsAsync(OpenInvoiceItemDto? invoice)
        {
            if (invoice == null) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var fullTx = await _transactionService.GetTransactionByIdAsync(invoice.Id.ToString());
                if (fullTx == null)
                {
                    MessageBox.Show("Facture introuvable.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var win = new TransactionDetailsWindow { DataContext = detailsVm };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += async (_, _) => await LoadWorkspaceAsync(resetPage: false);

                if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                    win.Owner = Application.Current.MainWindow;

                win.ShowDialog();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'ouverture : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ExportPartyStatementPdfAsync()
        {
            if (SelectedDebtor == null) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var party = IsClientContext
                    ? await _customerService.GetCustomerByIdAsync(SelectedDebtor.Id)
                    : await _supplierService.GetSupplierByIdAsync(SelectedDebtor.Id);

                party ??= new Profile
                {
                    Id = SelectedDebtor.Id,
                    Name = SelectedDebtor.Name,
                    Phone = SelectedDebtor.Phone,
                    Address = SelectedDebtor.Address,
                    TotalDebt = SelectedDebtor.TotalDebt,
                    WilayaName = SelectedDebtor.WilayaName
                };

                var txResp = await _supabaseService.Client.From<TransactionWithParty>()
                    .Filter("party_id", Postgrest.Constants.Operator.Equals, SelectedDebtor.Id)
                    .Order(t => t.CreatedAt, Postgrest.Constants.Ordering.Descending)
                    .Get();
                var allPartyTx = txResp.Models ?? new List<TransactionWithParty>();
                var activeTx = allPartyTx.Where(t => !t.IsCancelled).ToList();
                var targetCat = IsClientContext ? TransactionCategory.Sale : TransactionCategory.Purchase;
                var activeInv = activeTx.Where(t => string.Equals(t.Category, targetCat, StringComparison.OrdinalIgnoreCase)).ToList();

                var path = IsClientContext
                    ? await _pdfGenerationService.GenerateCustomerStatementPdfAsync(party, activeTx, activeInv)
                    : await _pdfGenerationService.GenerateSupplierStatementPdfAsync(party, activeTx, activeInv);

                StatusMessage = $"Relevé PDF généré : {System.IO.Path.GetFileName(path)}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la génération du relevé : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            if (IsExporting) return;
            IsExporting = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            try
            {
                var exportWs = await _debtService.GetDebtsWorkspaceAsync(
                    partyType: IsClientContext ? "customer" : "supplier",
                    filterMode: SelectedFilterMode,
                    search: SearchQuery,
                    sortBy: MapSortOptionToSql(),
                    minAgeDays: 0,
                    page: 1,
                    pageSize: 5000);

                if (exportWs.Items.Count == 0)
                {
                    MessageBox.Show("Aucune donnée à exporter pour les filtres actuels.", "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var prefix = IsClientContext ? "Creances_Clients" : "Dettes_Fournisseurs";
                var dlg = new SaveFileDialog
                {
                    Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                    FileName = $"{prefix}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx"
                };

                if (dlg.ShowDialog() != true) return;

                await Task.Run(() =>
                {
                    DebtExcelExporter.BuildWorkbook(dlg.FileName, IsClientContext, exportWs.Items);
                });

                StatusMessage = $"Export Excel généré ({exportWs.Items.Count} comptes) : {System.IO.Path.GetFileName(dlg.FileName)}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export Excel : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        [RelayCommand]
        private async Task OpenCollectionRemindersAsync()
        {
            if (!IsAdmin || !IsClientContext) return;
            IsCollectionRemindersVisible = true;
            await CollectionRemindersVM.LoadDataAsync();
        }

        private async Task LoadPendingRemindersCountAsync()
        {
            if (!IsAdmin)
            {
                PendingRemindersCount = 0;
                return;
            }
            try
            {
                PendingRemindersCount = await _supabaseService.Client.From<CollectionReminder>()
                    .Filter("status", Postgrest.Constants.Operator.Equals, "pending")
                    .Count(Postgrest.Constants.CountType.Exact);
            }
            catch
            {
                PendingRemindersCount = 0;
            }
        }

        public void Dispose()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
        }
    }
}
