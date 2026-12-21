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
    public partial class DevisViewModel : ObservableObject, IDisposable
    {
        private readonly IPreOrderService _preOrderService;
        private readonly CreatePreOrderViewModel _createPreOrderVM;
        private readonly ICustomerService _customerService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly DevisDetailViewModel _devisDetailVM;
        private readonly PaymentListViewModel _paymentListVM;
        private readonly SupabaseService _supabaseService;
        private readonly ICatalogLookupCache _catalogCache;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanCreateDevis => _supabaseService.HasPermission(DriverPermissionKeys.SalesDevis);

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private bool _isSuppressingFilterReload;

        private List<Profile> _cachedCustomers = new();
        private List<Product> _cachedProducts = new();
        private List<ExpenseRegisterOptionDto> _cachedRegisters = new();

        public CreatePreOrderViewModel CreatePreOrderVM => _createPreOrderVM;
        public DevisDetailViewModel DevisDetailVM => _devisDetailVM;
        public PaymentListViewModel PaymentListVM => _paymentListVM;

        [ObservableProperty] private ObservableCollection<PreOrder> _devis = new();
        [ObservableProperty] private PreOrderWorkspaceSummaryDto _summary = new();
        [ObservableProperty] private PreOrder? _selectedDevis;
        [ObservableProperty] private int _totalCount;
        [ObservableProperty] private decimal _tabTotalAmount;

        // Filters
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private string _selectedStatusFilter = "Tous";
        [ObservableProperty] private string _activeDatePreset = "Tout";
        [ObservableProperty] private DateTime? _startDate;
        [ObservableProperty] private DateTime? _endDate;
        [ObservableProperty] private Profile? _selectedCustomerFilter;

        public ObservableCollection<Profile> CustomerFilterOptions { get; } = new();
        public ObservableCollection<string> StatusFilterOptions { get; } = new()
        {
            "Tous", "En attente", "Brouillon", "Envoyé", "Confirmé", "Converti", "Expirés", "Refusé", "Annulé"
        };

        // Pagination
        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 50;
        public int TotalPages => Math.Max(1, (int)Math.Ceiling((double)TotalCount / Math.Max(PageSize, 1)));
        public string PaginationSummary => TotalCount == 0
            ? "Aucune facture proforma trouvée"
            : $"{(CurrentPage - 1) * PageSize + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} • Total filtré : {TabTotalAmount:N2} DA";

        // UI State & Overlays
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _statusMessage = string.Empty;
        [ObservableProperty] private bool _isCreateOverlayVisible;
        [ObservableProperty] private bool _isDetailOverlayVisible;
        [ObservableProperty] private bool _isPaymentOverlayVisible;
        [ObservableProperty] private bool _driversCanViewAdminProformas;

        public string GlobalDriverVisibilityLabel => DriversCanViewAdminProformas
            ? "📱 Mobile : Admin partagé"
            : "🔒 Mobile : Admin privé";

        public string GlobalDriverVisibilityBg => DriversCanViewAdminProformas ? "#ECFDF5" : "#F8FAFC";
        public string GlobalDriverVisibilityFg => DriversCanViewAdminProformas ? "#047857" : "#475569";
        public string GlobalDriverVisibilityBorder => DriversCanViewAdminProformas ? "#A7F3D0" : "#CBD5E1";

        partial void OnDriversCanViewAdminProformasChanged(bool value)
        {
            OnPropertyChanged(nameof(GlobalDriverVisibilityLabel));
            OnPropertyChanged(nameof(GlobalDriverVisibilityBg));
            OnPropertyChanged(nameof(GlobalDriverVisibilityFg));
            OnPropertyChanged(nameof(GlobalDriverVisibilityBorder));
        }

        public DevisViewModel(
            IPreOrderService preOrderService,
            CreatePreOrderViewModel createPreOrderVM,
            ICustomerService customerService,
            IPdfGenerationService pdfGenerationService,
            DevisDetailViewModel devisDetailVM,
            PaymentListViewModel paymentListVM,
            SupabaseService supabaseService,
            ICatalogLookupCache catalogCache)
        {
            _preOrderService = preOrderService;
            _createPreOrderVM = createPreOrderVM;
            _customerService = customerService;
            _pdfGenerationService = pdfGenerationService;
            _devisDetailVM = devisDetailVM;
            _paymentListVM = paymentListVM;
            _supabaseService = supabaseService;
            _catalogCache = catalogCache;

            _createPreOrderVM.CloseRequested += (_, _) =>
            {
                IsCreateOverlayVisible = false;
            };
            _createPreOrderVM.SavedSuccessfully += async (_, res) =>
            {
                ShowTransientStatus($"Facture Proforma {res.DocRef} enregistrée ({res.TotalAmount:N2} DA).");
                await LoadDevisAsync();
            };

            _devisDetailVM.CloseRequested += (_, _) => IsDetailOverlayVisible = false;
            _devisDetailVM.ReloadRequested += async (_, _) => await LoadDevisAsync();
            _devisDetailVM.EditRequested += async (_, devis) =>
            {
                IsDetailOverlayVisible = false;
                var party = _cachedCustomers.FirstOrDefault(c => c.Id == devis.PartyId)
                            ?? new Profile { Id = devis.PartyId ?? "", Name = devis.PartyName ?? "Client", Role = "customer" };
                await _createPreOrderVM.InitializeForEditAsync(devis, party, _cachedCustomers, _cachedProducts);
                IsCreateOverlayVisible = true;
            };
            _devisDetailVM.OpenPaymentsRequested += async (_, transactionId) =>
            {
                await _paymentListVM.InitializeAsync(transactionId);
                IsPaymentOverlayVisible = true;
            };

            _paymentListVM.CloseRequested += (_, _) => IsPaymentOverlayVisible = false;
            _paymentListVM.PaymentsChanged += async (_, _) =>
            {
                await _devisDetailVM.RefreshAfterPaymentsChangedAsync();
                await LoadDevisAsync();
            };

            _ = LoadDevisAsync();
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
                        _ = LoadDevisAsync();
                    });
                }
            }, cts.Token);
        }

        partial void OnSelectedStatusFilterChanged(string value)
        {
            if (_isSuppressingFilterReload) return;
            CurrentPage = 1;
            _ = LoadDevisAsync();
        }

        partial void OnSelectedCustomerFilterChanged(Profile? value)
        {
            if (_isSuppressingFilterReload) return;
            CurrentPage = 1;
            _ = LoadDevisAsync();
        }

        partial void OnStartDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            CurrentPage = 1;
            _ = LoadDevisAsync();
        }

        partial void OnEndDateChanged(DateTime? value)
        {
            if (_isSuppressingFilterReload) return;
            ActiveDatePreset = "Personnalisé";
            CurrentPage = 1;
            _ = LoadDevisAsync();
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
            _ = LoadDevisAsync();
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
                SelectedCustomerFilter = CustomerFilterOptions.FirstOrDefault();
                ActiveDatePreset = "Tout";
                StartDate = null;
                EndDate = null;
                CurrentPage = 1;
            }
            finally { _isSuppressingFilterReload = false; }
            _ = LoadDevisAsync();
        }

        [RelayCommand]
        public async Task LoadDevisAsync()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            var cts = new CancellationTokenSource();
            _loadCts = cts;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                Guid? custGuid = SelectedCustomerFilter != null && Guid.TryParse(SelectedCustomerFilter.Id, out var cid)
                    ? cid
                    : null;

                bool needLookups = !_catalogCache.HasParties("customer") || !_catalogCache.HasProducts;
                var ws = await _preOrderService.GetPreOrdersWorkspaceAsync(
                    "devis",
                    SelectedStatusFilter,
                    StartDate,
                    EndDate,
                    SearchQuery,
                    custGuid,
                    CurrentPage,
                    PageSize,
                    needLookups,
                    cts.Token);

                if (cts.IsCancellationRequested) return;

                Devis = new ObservableCollection<PreOrder>(ws.Items);
                Summary = ws.Summary;
                TotalCount = ws.TotalCount;
                TabTotalAmount = ws.TabTotalAmount;
                DriversCanViewAdminProformas = ws.DriversCanViewAdminProformas;
                _cachedRegisters = ws.OpenRegisters;

                if (needLookups)
                {
                    _catalogCache.SeedParties("customer", ws.Parties);
                    _catalogCache.SeedProducts(ws.Products);
                    _cachedCustomers = ws.Parties;
                    _cachedProducts = ws.Products;
                }
                else
                {
                    _cachedCustomers = await _catalogCache.GetPartiesAsync("customer", deltaRefresh: false, cts.Token);
                    _cachedProducts = await _catalogCache.GetProductsAsync(deltaRefresh: false, cts.Token);
                }

                SyncPartyFilterOptions(_cachedCustomers);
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
            var prevId = SelectedCustomerFilter?.Id;
            _isSuppressingFilterReload = true;
            try
            {
                CustomerFilterOptions.Clear();
                CustomerFilterOptions.Add(new Profile { Id = string.Empty, Name = "Tous les clients" });
                foreach (var p in parties)
                    CustomerFilterOptions.Add(p);

                SelectedCustomerFilter = !string.IsNullOrEmpty(prevId)
                    ? CustomerFilterOptions.FirstOrDefault(p => p.Id == prevId) ?? CustomerFilterOptions[0]
                    : CustomerFilterOptions[0];
            }
            finally { _isSuppressingFilterReload = false; }
        }

        [RelayCommand]
        private void PreviousPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage--;
                _ = LoadDevisAsync();
            }
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage++;
                _ = LoadDevisAsync();
            }
        }

        [RelayCommand]
        private async Task OpenCreateDevisAsync()
        {
            if (!CanCreateDevis)
            {
                ErrorMessage = "Permission requise : création de factures proforma non autorisée.";
                return;
            }
            await _createPreOrderVM.InitializeAsync("devis", null, _cachedCustomers, _cachedProducts);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task OpenDetailAsync(PreOrder? devis)
        {
            if (devis == null) return;
            await _devisDetailVM.InitializeAsync(devis, _cachedProducts, _cachedRegisters);
            IsDetailOverlayVisible = true;
        }

        [RelayCommand]
        private async Task EditDevisAsync(PreOrder? devis)
        {
            if (devis == null || !devis.CanEdit)
            {
                if (devis != null)
                    ErrorMessage = "Action non autorisée : vous ne pouvez modifier que vos propres proformas non converties.";
                return;
            }
            var party = _cachedCustomers.FirstOrDefault(c => c.Id == devis.PartyId)
                        ?? new Profile { Id = devis.PartyId ?? "", Name = devis.PartyName ?? "Client", Role = "customer" };
            await _createPreOrderVM.InitializeForEditAsync(devis, party, _cachedCustomers, _cachedProducts);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task PrintDevisPdfAsync(PreOrder? devis)
        {
            if (devis == null) return;
            IsLoading = true;
            try
            {
                var items = devis.Items != null && devis.Items.Count > 0
                    ? devis.Items
                    : await _preOrderService.GetPreOrderItemsAsync(devis.Id!);
                var client = _cachedCustomers.FirstOrDefault(c => c.Id == devis.PartyId)
                             ?? (!string.IsNullOrEmpty(devis.PartyId) ? await _customerService.GetCustomerByIdAsync(devis.PartyId) : null)
                             ?? new Profile { Id = devis.PartyId ?? "", Name = devis.PartyName ?? "Client", Phone = devis.PartyPhone };

                await _pdfGenerationService.GenerateDevisPdfAsync(devis, items, client);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur génération PDF : {ex.Message}";
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task ConvertRowAsync(PreOrder? devis)
        {
            if (devis == null || !devis.CanConvert)
            {
                if (devis != null)
                    ErrorMessage = "Conversion non autorisée : vous ne pouvez convertir que vos propres proformas.";
                return;
            }
            var items = devis.Items != null && devis.Items.Count > 0
                ? devis.Items
                : await _preOrderService.GetPreOrderItemsAsync(devis.Id!);

            var dlgVm = new ConvertPreOrderViewModel(_preOrderService, devis, items, _cachedProducts, _cachedRegisters);
            var win = new ConvertPreOrderWindow(dlgVm);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                win.Owner = Application.Current.MainWindow;

            if (win.ShowDialog() == true && win.ConversionResult != null)
            {
                ShowTransientStatus($"Proforma {win.ConversionResult.DocRef} convertie en facture {win.ConversionResult.TxDocRef}.");
                await LoadDevisAsync();
            }
        }

        [RelayCommand]
        private async Task ToggleGlobalDriverVisibilityAsync()
        {
            if (!IsAdmin) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                bool nextState = !DriversCanViewAdminProformas;
                var applied = await _preOrderService.SetGlobalProformaDriverVisibilityAsync(nextState);
                DriversCanViewAdminProformas = applied;
                ShowTransientStatus(applied
                    ? "Visibilité Mobile activée : toutes les Factures Proforma Admin sont désormais visibles aux livreurs."
                    : "Visibilité Mobile restreinte : seuls les devis partagés individuellement ou créés par un livreur sont visibles sur Mobile.");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur de permission Mobile : {ex.Message}";
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task ToggleRowDriverVisibilityAsync(PreOrder? devis)
        {
            if (!IsAdmin || devis == null || !Guid.TryParse(devis.Id, out var docGuid)) return;
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                bool next = !devis.VisibleToDrivers;
                var applied = await _preOrderService.SetPreOrderDriverVisibilityAsync(docGuid, next);
                ShowTransientStatus(applied
                    ? $"{devis.ShortId} partagée aux livreurs (Mobile)."
                    : $"{devis.ShortId} masquée des livreurs (Admin seul).");
                await LoadDevisAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur visibilité livreur : {ex.Message}";
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task DeleteDevisAsync(PreOrder? devis)
        {
            if (devis == null || !devis.CanDelete)
            {
                if (devis != null)
                    ErrorMessage = "Suppression non autorisée : vous ne pouvez supprimer que vos propres proformas non converties.";
                return;
            }
            var res = MessageBox.Show($"Supprimer la facture proforma {devis.ShortId} ({devis.PartyName}) ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (res != MessageBoxResult.Yes) return;

            IsLoading = true;
            try
            {
                await _preOrderService.DeletePreOrderAsync(devis.Id!);
                ShowTransientStatus($"Facture proforma {devis.ShortId} supprimée.");
                await LoadDevisAsync();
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
                FileName = $"Factures_Proforma_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                Title = "Exporter les Factures Proforma (Excel)"
            };
            if (dlg.ShowDialog() != true) return;

            IsExporting = true;
            ErrorMessage = string.Empty;
            try
            {
                Guid? custGuid = SelectedCustomerFilter != null && Guid.TryParse(SelectedCustomerFilter.Id, out var cid) ? cid : null;
                var full = await _preOrderService.GetPreOrdersWorkspaceAsync(
                    "devis", SelectedStatusFilter, StartDate, EndDate, SearchQuery, custGuid, 1, 5000, includeLookups: false);

                await Task.Run(() => PreOrderExcelExporter.BuildWorkbook(
                    dlg.FileName, "Factures_Proforma", "Client", "proforma(s)", full.Items));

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
