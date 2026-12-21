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
    public partial class BonsDeCommandeViewModel : ObservableObject, IDisposable
    {
        private readonly IPreOrderService _preOrderService;
        private readonly CreatePreOrderViewModel _createPreOrderVM;
        private readonly ISupplierService _supplierService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly BonsDeCommandeDetailViewModel _bonsDeCommandeDetailVM;
        private readonly PaymentListViewModel _paymentListVM;
        private readonly ICatalogLookupCache _catalogCache;
        private readonly SupabaseService _supabaseService;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanCreateBonDeCommande => _supabaseService.HasPermission(DriverPermissionKeys.PurchasesBonCommande);

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private bool _isSuppressingFilterReload;

        private List<Profile> _cachedSuppliers = new();
        private List<Product> _cachedProducts = new();
        private List<ExpenseRegisterOptionDto> _cachedRegisters = new();

        public CreatePreOrderViewModel CreatePreOrderVM => _createPreOrderVM;
        public BonsDeCommandeDetailViewModel BonsDeCommandeDetailVM => _bonsDeCommandeDetailVM;
        public PaymentListViewModel PaymentListVM => _paymentListVM;

        [ObservableProperty] private ObservableCollection<PreOrder> _bonsDeCommande = new();
        [ObservableProperty] private PreOrderWorkspaceSummaryDto _summary = new();
        [ObservableProperty] private PreOrder? _selectedBon;
        [ObservableProperty] private int _totalCount;
        [ObservableProperty] private decimal _tabTotalAmount;

        // Filters
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private string _selectedStatusFilter = "Tous";
        [ObservableProperty] private string _activeDatePreset = "Tout";
        [ObservableProperty] private DateTime? _startDate;
        [ObservableProperty] private DateTime? _endDate;
        [ObservableProperty] private Profile? _selectedSupplierFilter;

        public ObservableCollection<Profile> SupplierFilterOptions { get; } = new();
        public ObservableCollection<string> StatusFilterOptions { get; } = new()
        {
            "Tous", "En attente", "Brouillon", "Envoyé", "Confirmé", "Converti", "Expirés", "Refusé", "Annulé"
        };

        // Pagination
        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 50;
        public int TotalPages => Math.Max(1, (int)Math.Ceiling((double)TotalCount / Math.Max(PageSize, 1)));
        public string PaginationSummary => TotalCount == 0
            ? "Aucun bon de commande trouvé"
            : $"{(CurrentPage - 1) * PageSize + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} • Total filtré : {TabTotalAmount:N2} DA";

        // UI State & Overlays
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _statusMessage = string.Empty;
        [ObservableProperty] private bool _isCreateOverlayVisible;
        [ObservableProperty] private bool _isDetailOverlayVisible;
        [ObservableProperty] private bool _isPaymentOverlayVisible;

        public BonsDeCommandeViewModel(
            IPreOrderService preOrderService,
            CreatePreOrderViewModel createPreOrderVM,
            ISupplierService supplierService,
            IPdfGenerationService pdfGenerationService,
            BonsDeCommandeDetailViewModel bonsDeCommandeDetailVM,
            PaymentListViewModel paymentListVM,
            ICatalogLookupCache catalogCache,
            SupabaseService supabaseService)
        {
            _preOrderService = preOrderService;
            _createPreOrderVM = createPreOrderVM;
            _supplierService = supplierService;
            _pdfGenerationService = pdfGenerationService;
            _bonsDeCommandeDetailVM = bonsDeCommandeDetailVM;
            _paymentListVM = paymentListVM;
            _catalogCache = catalogCache;
            _supabaseService = supabaseService;

            _createPreOrderVM.CloseRequested += (_, _) =>
            {
                IsCreateOverlayVisible = false;
            };
            _createPreOrderVM.SavedSuccessfully += async (_, res) =>
            {
                ShowTransientStatus($"Bon de Commande {res.DocRef} enregistré ({res.TotalAmount:N2} DA).");
                await LoadBonsDeCommandeAsync();
            };

            _bonsDeCommandeDetailVM.CloseRequested += (_, _) => IsDetailOverlayVisible = false;
            _bonsDeCommandeDetailVM.ReloadRequested += async (_, _) => await LoadBonsDeCommandeAsync();
            _bonsDeCommandeDetailVM.EditRequested += async (_, bon) =>
            {
                IsDetailOverlayVisible = false;
                var party = _cachedSuppliers.FirstOrDefault(s => s.Id == bon.PartyId)
                            ?? new Profile { Id = bon.PartyId ?? "", Name = bon.PartyName ?? "Fournisseur", Role = "supplier" };
                await _createPreOrderVM.InitializeForEditAsync(bon, party, _cachedSuppliers, _cachedProducts);
                IsCreateOverlayVisible = true;
            };
            _bonsDeCommandeDetailVM.OpenPaymentsRequested += async (_, transactionId) =>
            {
                await _paymentListVM.InitializeAsync(transactionId);
                IsPaymentOverlayVisible = true;
            };

            _paymentListVM.CloseRequested += (_, _) => IsPaymentOverlayVisible = false;
            _paymentListVM.PaymentsChanged += async (_, _) =>
            {
                await _bonsDeCommandeDetailVM.RefreshAfterPaymentsChangedAsync();
                await LoadBonsDeCommandeAsync();
            };

            _ = LoadBonsDeCommandeAsync();
        }

        partial void OnSearchQueryChanged(string value)
        {
            if (_isSuppressingFilterReload) return;
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            var cts = new CancellationTokenSource();
            _searchDebounceCts = cts;

            _ = Task.Run(async () =>
            {
                await Task.Delay(300, cts.Token);
                if (!cts.IsCancellationRequested)
                {
                    Application.Current?.Dispatcher.Invoke(() =>
                    {
                        CurrentPage = 1;
                        _ = LoadBonsDeCommandeAsync();
                    });
                }
            }, cts.Token);
        }

        partial void OnSelectedStatusFilterChanged(string value)
        {
            if (_isSuppressingFilterReload) return;
            CurrentPage = 1;
            _ = LoadBonsDeCommandeAsync();
        }

        partial void OnSelectedSupplierFilterChanged(Profile? value)
        {
            if (_isSuppressingFilterReload) return;
            CurrentPage = 1;
            _ = LoadBonsDeCommandeAsync();
        }

        partial void OnStartDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            CurrentPage = 1;
            _ = LoadBonsDeCommandeAsync();
        }

        partial void OnEndDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            CurrentPage = 1;
            _ = LoadBonsDeCommandeAsync();
        }

        [RelayCommand]
        private void SetDatePreset(string? preset)
        {
            if (string.IsNullOrWhiteSpace(preset)) return;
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
                        var prev = today.AddMonths(-1);
                        StartDate = new DateTime(prev.Year, prev.Month, 1);
                        EndDate = new DateTime(prev.Year, prev.Month, DateTime.DaysInMonth(prev.Year, prev.Month));
                        break;
                    default:
                        ActiveDatePreset = "Tout";
                        StartDate = null;
                        EndDate = null;
                        break;
                }
                CurrentPage = 1;
            }
            finally { _isSuppressingFilterReload = false; }
            _ = LoadBonsDeCommandeAsync();
        }

        [RelayCommand]
        private void FilterExpired()
        {
            SelectedStatusFilter = SelectedStatusFilter == "Expirés" ? "Tous" : "Expirés";
        }

        [RelayCommand]
        private void ResetFilters()
        {
            _isSuppressingFilterReload = true;
            try
            {
                SearchQuery = string.Empty;
                SelectedStatusFilter = "Tous";
                SelectedSupplierFilter = SupplierFilterOptions.FirstOrDefault();
                ActiveDatePreset = "Tout";
                StartDate = null;
                EndDate = null;
                CurrentPage = 1;
            }
            finally { _isSuppressingFilterReload = false; }
            _ = LoadBonsDeCommandeAsync();
        }

        [RelayCommand]
        public async Task LoadBonsDeCommandeAsync()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            var cts = new CancellationTokenSource();
            _loadCts = cts;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                Guid? supGuid = SelectedSupplierFilter != null && Guid.TryParse(SelectedSupplierFilter.Id, out var sid)
                    ? sid
                    : null;

                bool needLookups = !_catalogCache.HasParties("supplier") || !_catalogCache.HasProducts;
                var ws = await _preOrderService.GetPreOrdersWorkspaceAsync(
                    "bon_commande",
                    SelectedStatusFilter,
                    StartDate,
                    EndDate,
                    SearchQuery,
                    supGuid,
                    CurrentPage,
                    PageSize,
                    needLookups,
                    cts.Token);

                if (cts.IsCancellationRequested) return;

                BonsDeCommande = new ObservableCollection<PreOrder>(ws.Items);
                Summary = ws.Summary;
                TotalCount = ws.TotalCount;
                TabTotalAmount = ws.TabTotalAmount;
                _cachedRegisters = ws.OpenRegisters;

                if (needLookups)
                {
                    _catalogCache.SeedParties("supplier", ws.Parties);
                    _catalogCache.SeedProducts(ws.Products);
                    _cachedSuppliers = ws.Parties;
                    _cachedProducts = ws.Products;
                }
                else
                {
                    _cachedSuppliers = await _catalogCache.GetPartiesAsync("supplier", deltaRefresh: false, cts.Token);
                    _cachedProducts = await _catalogCache.GetProductsAsync(deltaRefresh: false, cts.Token);
                }

                SyncPartyFilterOptions(_cachedSuppliers);
                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(PaginationSummary));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                    ErrorMessage = $"Erreur de chargement : {ex.Message}";
            }
            finally
            {
                if (!cts.IsCancellationRequested)
                    IsLoading = false;
            }
        }

        private void SyncPartyFilterOptions(List<Profile> parties)
        {
            var prevId = SelectedSupplierFilter?.Id;
            _isSuppressingFilterReload = true;
            try
            {
                SupplierFilterOptions.Clear();
                SupplierFilterOptions.Add(new Profile { Id = string.Empty, Name = "Tous les fournisseurs" });
                foreach (var p in parties)
                    SupplierFilterOptions.Add(p);

                SelectedSupplierFilter = !string.IsNullOrEmpty(prevId)
                    ? SupplierFilterOptions.FirstOrDefault(p => p.Id == prevId) ?? SupplierFilterOptions[0]
                    : SupplierFilterOptions[0];
            }
            finally { _isSuppressingFilterReload = false; }
        }

        [RelayCommand]
        private void PreviousPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage--;
                _ = LoadBonsDeCommandeAsync();
            }
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage++;
                _ = LoadBonsDeCommandeAsync();
            }
        }

        [RelayCommand]
        private async Task OpenCreateBonDeCommandeAsync()
        {
            if (!CanCreateBonDeCommande)
            {
                ErrorMessage = "Permission requise : création de bons de commande non autorisée.";
                return;
            }
            await _createPreOrderVM.InitializeAsync("bon_commande", null, _cachedSuppliers, _cachedProducts);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task OpenDetailAsync(PreOrder? bon)
        {
            if (bon == null) return;
            await _bonsDeCommandeDetailVM.InitializeAsync(bon, _cachedProducts, _cachedRegisters);
            IsDetailOverlayVisible = true;
        }

        [RelayCommand]
        private async Task EditBonAsync(PreOrder? bon)
        {
            if (bon == null || !bon.CanEdit)
            {
                if (bon != null)
                    ErrorMessage = "Action non autorisée : vous ne pouvez modifier que vos propres bons de commande.";
                return;
            }
            var party = _cachedSuppliers.FirstOrDefault(s => s.Id == bon.PartyId)
                        ?? new Profile { Id = bon.PartyId ?? "", Name = bon.PartyName ?? "Fournisseur", Role = "supplier" };
            await _createPreOrderVM.InitializeForEditAsync(bon, party, _cachedSuppliers, _cachedProducts);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task PrintBonPdfAsync(PreOrder? bon)
        {
            if (bon == null) return;
            IsLoading = true;
            try
            {
                var items = bon.Items != null && bon.Items.Count > 0
                    ? bon.Items
                    : await _preOrderService.GetPreOrderItemsAsync(bon.Id!);
                var supplier = _cachedSuppliers.FirstOrDefault(s => s.Id == bon.PartyId)
                               ?? (!string.IsNullOrEmpty(bon.PartyId) ? await _supplierService.GetSupplierByIdAsync(bon.PartyId) : null)
                               ?? new Profile { Id = bon.PartyId ?? "", Name = bon.PartyName ?? "Fournisseur", Phone = bon.PartyPhone };

                await _pdfGenerationService.GenerateBonDeCommandePdfAsync(bon, items, supplier);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur génération PDF : {ex.Message}";
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task ConvertRowAsync(PreOrder? bon)
        {
            if (bon == null || !bon.CanConvert)
            {
                if (bon != null)
                    ErrorMessage = "Conversion non autorisée : vous ne pouvez convertir que vos propres bons de commande.";
                return;
            }
            var items = bon.Items != null && bon.Items.Count > 0
                ? bon.Items
                : await _preOrderService.GetPreOrderItemsAsync(bon.Id!);

            var dlgVm = new ConvertPreOrderViewModel(_preOrderService, bon, items, _cachedProducts, _cachedRegisters);
            var win = new ConvertPreOrderWindow(dlgVm);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                win.Owner = Application.Current.MainWindow;

            if (win.ShowDialog() == true && win.ConversionResult != null)
            {
                ShowTransientStatus($"Bon de Commande {win.ConversionResult.DocRef} converti en achat {win.ConversionResult.TxDocRef}.");
                await LoadBonsDeCommandeAsync();
            }
        }

        [RelayCommand]
        private async Task DeleteBonAsync(PreOrder? bon)
        {
            if (bon == null || !bon.CanDelete)
            {
                if (bon != null)
                    ErrorMessage = "Suppression non autorisée : vous ne pouvez supprimer que vos propres bons de commande non convertis.";
                return;
            }
            var res = MessageBox.Show($"Supprimer le bon de commande {bon.ShortId} ({bon.PartyName}) ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (res != MessageBoxResult.Yes) return;

            IsLoading = true;
            try
            {
                await _preOrderService.DeletePreOrderAsync(bon.Id!);
                ShowTransientStatus($"Bon de commande {bon.ShortId} supprimé.");
                await LoadBonsDeCommandeAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur suppression : {ex.Message}";
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            if (IsExporting) return;
            var dlg = new SaveFileDialog
            {
                Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                FileName = $"Bons_de_Commande_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                Title = "Exporter les Bons de Commande (Excel)"
            };
            if (dlg.ShowDialog() != true) return;

            IsExporting = true;
            ErrorMessage = string.Empty;
            try
            {
                Guid? supGuid = SelectedSupplierFilter != null && Guid.TryParse(SelectedSupplierFilter.Id, out var sid) ? sid : null;
                var full = await _preOrderService.GetPreOrdersWorkspaceAsync(
                    "bon_commande", SelectedStatusFilter, StartDate, EndDate, SearchQuery, supGuid, 1, 5000, includeLookups: false);

                await Task.Run(() => PreOrderExcelExporter.BuildWorkbook(
                    dlg.FileName, "Bons_de_Commande", "Fournisseur", "bon(s) de commande", full.Items));

                ShowTransientStatus($"Export Excel enregistré ({full.Items.Count} document(s)).");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur export Excel : {ex.Message}";
            }
            finally { IsExporting = false; }
        }

        private void ShowTransientStatus(string message) => _ = ShowTransientStatusAsync(message);

        private async Task ShowTransientStatusAsync(string message)
        {
            try
            {
                StatusMessage = message;
                await Task.Delay(4000);
                if (StatusMessage == message)
                    StatusMessage = string.Empty;
            }
            catch
            {
                // Ignore transient status timing errors.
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
