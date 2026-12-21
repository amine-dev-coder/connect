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
    public partial class AvoirsViewModel : ObservableObject, IDisposable
    {
        private readonly IPreOrderService _preOrderService;
        private readonly ITransactionService _transactionService;
        private readonly SupabaseService _supabaseService;
        private readonly CreateAvoirViewModel _createAvoirVM;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ICustomerService _customerService;
        private readonly ISupplierService _supplierService;
        private readonly ICatalogLookupCache _catalogCache;

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private bool _isSuppressingFilterReload;

        private List<Profile> _cachedParties = new();
        private List<ExpenseRegisterOptionDto> _cachedRegisters = new();

        public CreateAvoirViewModel CreateAvoirVM => _createAvoirVM;
        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanManageAvoir => IsClientContext
            ? _supabaseService.HasPermission(DriverPermissionKeys.ReturnsClientAvoir)
            : _supabaseService.HasPermission(DriverPermissionKeys.ReturnsSupplierAvoir);

        [ObservableProperty] private bool _isCreateOverlayVisible;
        [ObservableProperty] private bool _isClientContext = true; // True = Avoir Client (#AVR-), False = Avoir Fournisseur (#AVF-)

        [ObservableProperty] private ObservableCollection<PreOrder> _avoirs = new();
        [ObservableProperty] private AvoirWorkspaceSummaryDto _summary = new();
        [ObservableProperty] private PreOrder? _selectedAvoir;
        [ObservableProperty] private int _totalCount;
        [ObservableProperty] private decimal _tabTotalAmount;

        // Filters
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private string _selectedStatusFilter = "Tous";
        [ObservableProperty] private string _activeDatePreset = "Tout";
        [ObservableProperty] private DateTime? _startDate;
        [ObservableProperty] private DateTime? _endDate;
        [ObservableProperty] private Profile? _selectedPartyFilter;

        public ObservableCollection<Profile> PartyFilterOptions { get; } = new();
        public ObservableCollection<string> StatusFilterOptions { get; } = new()
        {
            "Tous", "Brouillon", "Validé", "Annulé"
        };

        // Pagination
        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 50;
        public int TotalPages => Math.Max(1, (int)Math.Ceiling((double)TotalCount / Math.Max(PageSize, 1)));
        public string PaginationSummary => TotalCount == 0
            ? "Aucun avoir trouvé"
            : $"{(CurrentPage - 1) * PageSize + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} • Total filtré : {TabTotalAmount:N2} DA";

        // UI State
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _statusMessage = string.Empty;

        // Context-aware UI labels (strict isolation Client vs Fournisseur)
        public string PageTitle => IsClientContext
            ? "Gestion des Avoirs (Clients)"
            : "Gestion des Avoirs (Fournisseurs)";

        public string PageSubtitle => IsClientContext
            ? "Retours clients (#AVR-), réintégration FIFO, imputation créances / remboursement et exports"
            : "Retours fournisseurs (#AVF-), sorties FIFO, écarts coût retour, imputation dettes et exports";

        public string PartyColumnHeader => IsClientContext ? "Client" : "Fournisseur";
        public string AllPartiesLabel => IsClientContext ? "Tous les clients" : "Tous les fournisseurs";
        public string NewButtonLabel => IsClientContext ? "+ Nouvel Avoir Client" : "+ Nouvel Avoir Fournisseur";
        public string SearchPlaceholder => IsClientContext
            ? "Rechercher par #AVR-, client, #FAC- origine, article ou motif..."
            : "Rechercher par #AVF-, fournisseur, #ACH- origine, article ou motif...";

        public string DebtBreakdownLabel => IsClientContext ? "Sur créance :" : "Sur dette fourn. :";
        public string CashBreakdownLabel => IsClientContext ? "Remboursés espèces :" : "Encaissés espèces :";

        partial void OnIsClientContextChanged(bool value)
        {
            OnPropertyChanged(nameof(PageTitle));
            OnPropertyChanged(nameof(PageSubtitle));
            OnPropertyChanged(nameof(PartyColumnHeader));
            OnPropertyChanged(nameof(AllPartiesLabel));
            OnPropertyChanged(nameof(NewButtonLabel));
            OnPropertyChanged(nameof(SearchPlaceholder));
            OnPropertyChanged(nameof(DebtBreakdownLabel));
            OnPropertyChanged(nameof(CashBreakdownLabel));
            OnPropertyChanged(nameof(CanManageAvoir));
        }

        public AvoirsViewModel(
            IPreOrderService preOrderService,
            ITransactionService transactionService,
            SupabaseService supabaseService,
            CreateAvoirViewModel createAvoirVM,
            IPdfGenerationService pdfGenerationService,
            ICustomerService customerService,
            ISupplierService supplierService,
            ICatalogLookupCache catalogCache)
        {
            _preOrderService = preOrderService;
            _transactionService = transactionService;
            _supabaseService = supabaseService;
            _createAvoirVM = createAvoirVM;
            _pdfGenerationService = pdfGenerationService;
            _customerService = customerService;
            _supplierService = supplierService;
            _catalogCache = catalogCache;

            _createAvoirVM.CloseRequested += (_, _) =>
            {
                IsCreateOverlayVisible = false;
            };

            _createAvoirVM.ReloadRequested += (_, _) =>
            {
                _ = LoadAvoirsAsync(resetPage: false);
            };
        }

        public async Task LoadDataAsync()
        {
            await LoadAvoirsAsync(resetPage: true);
        }

        partial void OnSelectedStatusFilterChanged(string value)
        {
            if (_isSuppressingFilterReload) return;
            _ = LoadAvoirsAsync(resetPage: true);
        }

        partial void OnStartDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            _ = LoadAvoirsAsync(resetPage: true);
        }

        partial void OnEndDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            _ = LoadAvoirsAsync(resetPage: true);
        }

        partial void OnSelectedPartyFilterChanged(Profile? value)
        {
            if (_isSuppressingFilterReload) return;
            _ = LoadAvoirsAsync(resetPage: true);
        }

        partial void OnSearchQueryChanged(string value)
        {
            if (_isSuppressingFilterReload) return;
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
                        _ = LoadAvoirsAsync(resetPage: true);
                    });
                }
                catch (OperationCanceledException) { }
            }, token);
        }

        [RelayCommand]
        private async Task SetDatePresetAsync(string preset)
        {
            _isSuppressingFilterReload = true;
            try
            {
                ActiveDatePreset = preset;
                var today = DateTime.Today;
                switch (preset)
                {
                    case "Aujourd'hui":
                        StartDate = today;
                        EndDate = today;
                        break;
                    case "7J":
                        StartDate = today.AddDays(-6);
                        EndDate = today;
                        break;
                    case "Ce Mois":
                        StartDate = new DateTime(today.Year, today.Month, 1);
                        EndDate = today;
                        break;
                    case "Mois Dernier":
                        var firstLastMonth = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
                        StartDate = firstLastMonth;
                        EndDate = firstLastMonth.AddMonths(1).AddDays(-1);
                        break;
                    default:
                        StartDate = null;
                        EndDate = null;
                        ActiveDatePreset = "Tout";
                        break;
                }
            }
            finally
            {
                _isSuppressingFilterReload = false;
            }

            await LoadAvoirsAsync(resetPage: true);
        }

        [RelayCommand]
        private async Task ResetFiltersAsync()
        {
            _isSuppressingFilterReload = true;
            try
            {
                SearchQuery = string.Empty;
                SelectedStatusFilter = "Tous";
                ActiveDatePreset = "Tout";
                StartDate = null;
                EndDate = null;
                SelectedPartyFilter = PartyFilterOptions.FirstOrDefault();
            }
            finally
            {
                _isSuppressingFilterReload = false;
            }

            await LoadAvoirsAsync(resetPage: true);
        }

        [RelayCommand]
        private async Task FilterByStatusCardAsync(string status)
        {
            if (string.IsNullOrWhiteSpace(status)) return;
            SelectedStatusFilter = string.Equals(SelectedStatusFilter, status, StringComparison.OrdinalIgnoreCase)
                ? "Tous"
                : status;
        }

        [RelayCommand]
        private async Task LoadAvoirsCommandAction() => await LoadAvoirsAsync(resetPage: false);

        [RelayCommand]
        private async Task PreviousPageAsync()
        {
            if (CurrentPage <= 1) return;
            CurrentPage--;
            await LoadAvoirsAsync(resetPage: false);
        }

        [RelayCommand]
        private async Task NextPageAsync()
        {
            if (CurrentPage >= TotalPages) return;
            CurrentPage++;
            await LoadAvoirsAsync(resetPage: false);
        }

        public async Task LoadAvoirsAsync(bool resetPage = false)
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;

            if (resetPage) CurrentPage = 1;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                string type = IsClientContext ? "avoir_client" : "avoir_fournisseur";
                string partyRole = IsClientContext ? "customer" : "supplier";
                Guid? partyFilterGuid = SelectedPartyFilter != null && Guid.TryParse(SelectedPartyFilter.Id, out var pg)
                    ? pg
                    : null;

                bool needLookups = !_catalogCache.HasParties(partyRole);
                var ws = await _preOrderService.GetAvoirsWorkspaceAsync(
                    type: type,
                    status: SelectedStatusFilter,
                    startDate: StartDate,
                    endDate: EndDate,
                    search: SearchQuery,
                    partyId: partyFilterGuid,
                    page: CurrentPage,
                    pageSize: PageSize,
                    includeLookups: needLookups,
                    cancellationToken: ct);

                if (ct.IsCancellationRequested) return;

                Summary = ws.Summary;
                TotalCount = ws.TotalCount;
                TabTotalAmount = ws.TabTotalAmount;
                _cachedRegisters = ws.OpenRegisters;

                if (needLookups)
                {
                    _catalogCache.SeedParties(partyRole, ws.Parties);
                    _cachedParties = ws.Parties;
                }
                else
                {
                    _cachedParties = await _catalogCache.GetPartiesAsync(partyRole, deltaRefresh: false, ct);
                }

                _isSuppressingFilterReload = true;
                try
                {
                    var prevSelectedId = SelectedPartyFilter?.Id;
                    PartyFilterOptions.Clear();
                    PartyFilterOptions.Add(new Profile { Id = string.Empty, Name = AllPartiesLabel });
                    foreach (var p in _cachedParties)
                    {
                        PartyFilterOptions.Add(p);
                    }
                    SelectedPartyFilter = !string.IsNullOrEmpty(prevSelectedId)
                        ? PartyFilterOptions.FirstOrDefault(x => x.Id == prevSelectedId) ?? PartyFilterOptions[0]
                        : PartyFilterOptions[0];
                }
                finally
                {
                    _isSuppressingFilterReload = false;
                }

                Avoirs = new ObservableCollection<PreOrder>(ws.Items);
                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(PaginationSummary));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des avoirs : {ex.Message}";
            }
            finally
            {
                if (!ct.IsCancellationRequested)
                    IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task CreateNewAvoirAsync()
        {
            if (!CanManageAvoir)
            {
                ErrorMessage = "Permission requise : vous n'avez pas le droit de créer des avoirs.";
                return;
            }
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            await _createAvoirVM.InitializeAsync(IsClientContext, _cachedParties, _cachedRegisters);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task EditAvoirAsync(PreOrder? avoir)
        {
            if (avoir == null) return;
            if (!avoir.IsDraftAvoir || !avoir.CanEdit)
            {
                MessageBox.Show("Action non autorisée : vous ne pouvez modifier que vos propres brouillons d'avoir.", "Action non autorisée", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var fullAvoir = await _preOrderService.GetPreOrderByIdAsync(avoir.Id ?? string.Empty);
                if (fullAvoir == null)
                {
                    ErrorMessage = "Avoir introuvable.";
                    return;
                }

                await _createAvoirVM.InitializeForEditAsync(fullAvoir, IsClientContext, _cachedParties, _cachedRegisters);
                IsCreateOverlayVisible = true;
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'ouverture du brouillon : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ValidateAvoirAsync(PreOrder? avoir)
        {
            if (!CanManageAvoir)
            {
                ErrorMessage = "Permission requise : validation d'avoir non autorisée.";
                return;
            }
            if (avoir == null || string.IsNullOrEmpty(avoir.Id)) return;
            if (!avoir.IsDraftAvoir || !avoir.CanEdit)
            {
                MessageBox.Show("Cet avoir est déjà validé/annulé ou vous n'avez pas l'autorisation de le valider.", "Information", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            var dlg = new AvoirValidateDialog(avoir, IsClientContext, _cachedRegisters);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                dlg.Owner = Application.Current.MainWindow;

            if (dlg.ShowDialog() != true) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            try
            {
                var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id ?? string.Empty;
                var result = await _preOrderService.ConvertAvoirToTransactionAsync(
                    avoir.Id,
                    currentUserId,
                    dlg.SelectedRegisterId,
                    dlg.ApplyToDebt,
                    dlg.Notes);

                if (result.Success)
                {
                    StatusMessage = $"Avoir {avoir.ShortId} validé avec succès ! Stock FIFO et comptabilité mis à jour.";
                    await LoadAvoirsAsync(resetPage: false);
                }
                else
                {
                    ErrorMessage = result.Message;
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la validation : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task CancelAvoirAsync(PreOrder? avoir)
        {
            if (!IsAdmin || avoir == null || string.IsNullOrEmpty(avoir.Id)) return;
            if (!avoir.IsValidatedAvoir)
            {
                MessageBox.Show("Seuls les avoirs validés peuvent être annulés via contre-passation.", "Information", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            var confirm = MessageBox.Show(
                $"Voulez-vous vraiment annuler l'avoir validé {avoir.ShortId} ({avoir.TotalAmount:N2} DA) ?\n\n" +
                "Cette action effectuera une contre-passation complète (annulation des mouvements de stock FIFO, restauration des quantités retournables, ajustement caisse/dette et facture d'origine).",
                "Confirmation d'annulation comptable",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);

            if (confirm != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;
            try
            {
                var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id ?? string.Empty;
                var res = await _preOrderService.CancelValidatedAvoirAsync(avoir.Id, currentUserId);
                if (res.Success)
                {
                    StatusMessage = $"Avoir {avoir.ShortId} annulé et contre-passé avec succès.";
                    await LoadAvoirsAsync(resetPage: false);
                }
                else
                {
                    ErrorMessage = res.Message;
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'annulation : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task DeleteAvoirAsync(PreOrder? avoir)
        {
            if (avoir == null || string.IsNullOrEmpty(avoir.Id)) return;
            if (!avoir.IsDraftAvoir || !avoir.CanDelete)
            {
                MessageBox.Show("Suppression refusée : vous ne pouvez supprimer que vos propres brouillons non validés.", "Suppression refusée", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            var confirm = MessageBox.Show(
                $"Supprimer définitivement le brouillon d'avoir {avoir.ShortId} ({avoir.TotalAmount:N2} DA) ?",
                "Supprimer le brouillon",
                MessageBoxButton.YesNo,
                MessageBoxImage.Question);

            if (confirm != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                await _preOrderService.DeletePreOrderAsync(avoir.Id);
                StatusMessage = $"Brouillon {avoir.ShortId} supprimé.";
                await LoadAvoirsAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la suppression : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task PrintAvoirAsync(PreOrder? avoir)
        {
            if (avoir == null || string.IsNullOrEmpty(avoir.Id)) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var items = avoir.Items != null && avoir.Items.Count > 0
                    ? avoir.Items
                    : await _preOrderService.GetPreOrderItemsAsync(avoir.Id);

                Profile? party = _cachedParties.FirstOrDefault(p => p.Id == avoir.PartyId);
                if (party == null && !string.IsNullOrEmpty(avoir.PartyId))
                {
                    party = IsClientContext
                        ? await _customerService.GetCustomerByIdAsync(avoir.PartyId)
                        : await _supplierService.GetSupplierByIdAsync(avoir.PartyId);
                }

                party ??= new Profile
                {
                    Name = avoir.PartyName ?? "Inconnu",
                    Phone = avoir.PartyPhone,
                    Address = avoir.PartyWilaya
                };

                await _pdfGenerationService.GenerateAvoirPdfAsync(avoir, items, party);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la génération PDF : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenLinkedTransactionAsync(PreOrder? avoir)
        {
            if (avoir == null || string.IsNullOrWhiteSpace(avoir.ConvertedTransactionId)) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var fullTx = await _transactionService.GetTransactionByIdAsync(avoir.ConvertedTransactionId);
                if (fullTx == null)
                {
                    MessageBox.Show("Pièce comptable introuvable.", "Pièce Introuvable", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var win = new TransactionDetailsWindow { DataContext = detailsVm };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += async (_, _) => await LoadAvoirsAsync(resetPage: false);

                if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                    win.Owner = Application.Current.MainWindow;

                win.ShowDialog();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'ouverture de la pièce : {ex.Message}";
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
                string type = IsClientContext ? "avoir_client" : "avoir_fournisseur";
                Guid? partyFilterGuid = SelectedPartyFilter != null && Guid.TryParse(SelectedPartyFilter.Id, out var pg)
                    ? pg
                    : null;

                var exportWs = await _preOrderService.GetAvoirsWorkspaceAsync(
                    type: type,
                    status: SelectedStatusFilter,
                    startDate: StartDate,
                    endDate: EndDate,
                    search: SearchQuery,
                    partyId: partyFilterGuid,
                    page: 1,
                    pageSize: 5000,
                    includeLookups: false);

                if (exportWs.Items.Count == 0)
                {
                    MessageBox.Show("Aucun avoir à exporter pour les filtres actuels.", "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var filePrefix = IsClientContext ? "Avoirs_Clients" : "Avoirs_Fournisseurs";
                var dlg = new SaveFileDialog
                {
                    Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                    FileName = $"{filePrefix}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx"
                };

                if (dlg.ShowDialog() != true) return;

                await Task.Run(() =>
                {
                    PreOrderExcelExporter.BuildAvoirsWorkbook(
                        dlg.FileName,
                        IsClientContext ? "Avoirs_Clients" : "Avoirs_Fournisseurs",
                        PartyColumnHeader,
                        IsClientContext ? "avoirs clients" : "avoirs fournisseurs",
                        exportWs.Items);
                });

                StatusMessage = $"Export Excel généré ({exportWs.Items.Count} avoirs) : {System.IO.Path.GetFileName(dlg.FileName)}";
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

        public void Dispose()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
        }
    }
}
