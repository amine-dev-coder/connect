using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using ClosedXML.Excel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class ProductsViewModel : ObservableObject, IDisposable
    {
        private readonly IProductService _productService;
        private readonly IInventoryService _inventoryService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ITransactionService _transactionService;
        private readonly IAnalyticsService _analyticsService;
        private readonly SupabaseService _supabaseService;
        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private int _disposed;
        private bool _suppressFilter;
        private readonly HashSet<Guid> _selectedProductIds = new();
        private bool _lookupsLoaded;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool IsDriver => !_supabaseService.IsAdmin;
        public bool CanViewBuyingPrice => _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

        public QuickAddProductViewModel QuickAddProductVM { get; }

        public ProductsViewModel(
            IProductService productService,
            IInventoryService inventoryService,
            IPdfGenerationService pdfGenerationService,
            ITransactionService transactionService,
            IAnalyticsService analyticsService,
            SupabaseService supabaseService,
            QuickAddProductViewModel quickAddProductVM)
        {
            _productService = productService;
            _inventoryService = inventoryService;
            _pdfGenerationService = pdfGenerationService;
            _transactionService = transactionService;
            _analyticsService = analyticsService;
            _supabaseService = supabaseService;
            QuickAddProductVM = quickAddProductVM;

            if (!CanViewBuyingPrice)
            {
                SearchColumns.Remove("Prix d'achat");
            }

            QuickAddProductVM.OnProductAdded = async (_) => await LoadAsync();
            QuickAddProductVM.OnProductUpdated = async (_) => await LoadAsync();

            CategoryOptions.Add(new Category { Id = 0, Name = "Toutes les catégories" });
            _selectedCategory = CategoryOptions[0];

            BrandOptions.Add("Toutes les marques");
            BrandOptions.Add("Sans marque");
            _selectedBrand = "Toutes les marques";

            _ = LoadAsync();
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            DisposeHelper.CancelAndDispose(ref _loadCts);
            DisposeHelper.CancelAndDispose(ref _searchDebounceCts);
        }

        // ============================================================
        // Collections & Persistent Bulk Selection
        // ============================================================

        [ObservableProperty]
        private ObservableCollection<Product> _productsList = new();

        [ObservableProperty]
        private Product? _selectedProduct;

        [ObservableProperty]
        private bool _isAllSelected;

        [ObservableProperty]
        private bool _hasSelectedProducts;

        [ObservableProperty]
        private int _selectedCount;

        private bool _isUpdatingAllSelected;

        partial void OnIsAllSelectedChanged(bool value)
        {
            if (_isUpdatingAllSelected) return;

            foreach (var p in ProductsList)
            {
                p.IsSelected = value;
                if (value) _selectedProductIds.Add(p.Id);
                else _selectedProductIds.Remove(p.Id);
            }
            UpdateHasSelectedProducts();
        }

        [RelayCommand]
        private void UpdateHasSelectedProducts()
        {
            foreach (var p in ProductsList)
            {
                if (p.IsSelected) _selectedProductIds.Add(p.Id);
                else _selectedProductIds.Remove(p.Id);
            }

            SelectedCount = _selectedProductIds.Count;
            HasSelectedProducts = SelectedCount > 0;

            _isUpdatingAllSelected = true;
            IsAllSelected = ProductsList.Count > 0 && ProductsList.All(p => p.IsSelected);
            _isUpdatingAllSelected = false;
        }

        [RelayCommand]
        private void ClearSelection()
        {
            _isUpdatingAllSelected = true;
            _selectedProductIds.Clear();
            foreach (var p in ProductsList) p.IsSelected = false;
            IsAllSelected = false;
            _isUpdatingAllSelected = false;
            SelectedCount = 0;
            HasSelectedProducts = false;
        }

        // ============================================================
        // Loading & Error / Status Banners
        // ============================================================

        [ObservableProperty]
        private bool _isBusy;

        [ObservableProperty]
        private string? _errorMessage;

        [ObservableProperty]
        private string? _infoMessage;

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);
        public bool HasInfo => !string.IsNullOrWhiteSpace(InfoMessage);
        public bool IsEmptyState => !IsBusy && ProductsList.Count == 0;

        partial void OnErrorMessageChanged(string? value) => OnPropertyChanged(nameof(HasError));
        partial void OnInfoMessageChanged(string? value) => OnPropertyChanged(nameof(HasInfo));
        partial void OnIsBusyChanged(bool value) => OnPropertyChanged(nameof(IsEmptyState));

        [RelayCommand]
        private void ClearInfo() => InfoMessage = null;

        // ============================================================
        // 4 Executive KPI Cards & Summary
        // ============================================================

        [ObservableProperty]
        private int _kpiTotalProducts;

        [ObservableProperty]
        private int _kpiActiveCount;

        [ObservableProperty]
        private int _kpiInactiveCount;

        [ObservableProperty]
        private decimal _kpiFifoStockValue;

        [ObservableProperty]
        private int _kpiTotalUnits;

        [ObservableProperty]
        private int _kpiLowStockCount;

        [ObservableProperty]
        private int _kpiOutOrNegativeCount;

        [ObservableProperty]
        private int _kpiNegativeStockCount;

        [ObservableProperty]
        private int _kpiInStockCount;

        [ObservableProperty]
        private int _kpiNormalStockCount;

        [ObservableProperty]
        private decimal _filteredFifoValue;

        [ObservableProperty]
        private int _totalItems;

        [ObservableProperty]
        private int _currentPage = 1;

        [ObservableProperty]
        private int _pageSize = 50;

        public int TotalPages => Math.Max(1, (int)Math.Ceiling(TotalItems / (double)Math.Max(PageSize, 1)));
        public bool HasPagination => TotalPages > 1;
        public bool CanGoPrevPage => !IsBusy && CurrentPage > 1;
        public bool CanGoNextPage => !IsBusy && CurrentPage < TotalPages;
        public string PageSummaryText => TotalItems == 0
            ? "Page 0 / 0"
            : $"Page {CurrentPage} / {TotalPages}";

        public string FilteredCountText =>
            TotalItems == 0
                ? "0 produit affiché"
                : (TotalItems == KpiTotalProducts || KpiTotalProducts == 0
                    ? $"{ProductsList.Count} affiché(s) • {TotalItems} produit(s)"
                    : $"{ProductsList.Count} affiché(s) • {TotalItems} sur {KpiTotalProducts}");

        public string KpiActiveSubtitle => $"{KpiTotalProducts} au total  •  {KpiInactiveCount} archivé(s)";
        public string KpiFifoSubtitle => $"{KpiTotalUnits:N0} unité(s) positive(s) en stock";
        public string KpiInStockSubtitle => $"{KpiNormalStockCount} normal (> min)  •  Cliquer pour filtrer";
        public string KpiLowStockSubtitle => "Stock > 0 et ≤ seuil minimum";
        public string KpiOutSubtitle => KpiNegativeStockCount > 0
            ? $"{KpiNegativeStockCount} en stock négatif (< 0)"
            : "Produits indisponibles à la vente";

        public bool ShowDeficitAlertBanner => IsAdmin && KpiNegativeStockCount > 0;
        public string DeficitAlertBannerText => KpiNegativeStockCount == 1
            ? "1 produit est en stock négatif (déficit FIFO sans facture d'achat complète)."
            : $"{KpiNegativeStockCount} produits sont en stock négatif (déficits FIFO en attente de facture d'achat).";

        [RelayCommand]
        private async Task OpenDeficitProductsAsync()
        {
            if (!IsAdmin) return;
            var win = new DeficitProductsWindow(_analyticsService, () => StockFilter = "Déficits FIFO (< 0)");
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
            {
                win.Owner = Application.Current.MainWindow;
            }
            win.ShowDialog();
            await LoadAsync();
        }

        // ============================================================
        // Multi-Criteria Instant Local Filters
        // ============================================================

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private string _selectedStatusFilter = "Produits actifs";

        [ObservableProperty]
        private Category? _selectedCategory;

        [ObservableProperty]
        private string _selectedBrand = "Toutes les marques";

        [ObservableProperty]
        private string _stockFilter = "Tous";

        [ObservableProperty]
        private string _selectedSearchColumn = "Tous";

        public ObservableCollection<Category> CategoryOptions { get; } = new();
        public ObservableCollection<string> BrandOptions { get; } = new();

        public List<string> StatusFilterOptions { get; } = new()
        {
            "Produits actifs",
            "Produits inactifs",
            "Tous les produits"
        };

        public List<string> StockFilterOptions { get; } = new()
        {
            "Tous",
            "En stock (> 0)",
            "En stock (normal > min)",
            "Stock faible (<= min)",
            "Ruptures & Négatifs (<= 0)",
            "Déficits FIFO (< 0)",
            "Dormants (> 90j)"
        };

        public List<string> SearchColumns { get; } = new()
        {
            "Tous",
            "Nom du produit",
            "Référence",
            "Code-barres",
            "Catégorie",
            "Marque",
            "Prix d'achat"
        };

        partial void OnSearchQueryChanged(string value)
        {
            if (_suppressFilter) return;
            var cts = DisposeHelper.ReplaceCts(ref _searchDebounceCts);
            _ = DebounceReloadAsync(cts.Token);
        }

        private async Task DebounceReloadAsync(CancellationToken token)
        {
            try
            {
                await Task.Delay(250, token);
                if (!token.IsCancellationRequested)
                {
                    CurrentPage = 1;
                    await LoadAsync();
                }
            }
            catch (OperationCanceledException) { }
        }

        partial void OnSelectedStatusFilterChanged(string value)
        {
            if (!_suppressFilter)
            {
                CurrentPage = 1;
                _ = LoadAsync();
            }
        }

        partial void OnSelectedCategoryChanged(Category? value)
        {
            if (!_suppressFilter)
            {
                CurrentPage = 1;
                _ = LoadAsync();
            }
        }

        partial void OnSelectedBrandChanged(string value)
        {
            if (!_suppressFilter)
            {
                CurrentPage = 1;
                _ = LoadAsync();
            }
        }

        partial void OnStockFilterChanged(string value)
        {
            if (!_suppressFilter)
            {
                CurrentPage = 1;
                _ = LoadAsync();
            }
        }

        partial void OnSelectedSearchColumnChanged(string value)
        {
            if (!_suppressFilter && !string.IsNullOrWhiteSpace(SearchQuery))
            {
                CurrentPage = 1;
                _ = LoadAsync();
            }
        }

        [RelayCommand]
        private void ClearSearch() => SearchQuery = string.Empty;

        [RelayCommand]
        private void ResetFilters()
        {
            _suppressFilter = true;
            try
            {
                SearchQuery = string.Empty;
                SelectedStatusFilter = "Produits actifs";
                SelectedCategory = CategoryOptions.FirstOrDefault();
                SelectedBrand = "Toutes les marques";
                StockFilter = "Tous";
                SelectedSearchColumn = "Tous";
                CurrentPage = 1;
            }
            finally
            {
                _suppressFilter = false;
            }
            _ = LoadAsync();
        }

        [RelayCommand]
        private void QuickFilterInStock()
        {
            _suppressFilter = true;
            try
            {
                SelectedStatusFilter = "Produits actifs";
                StockFilter = "En stock (> 0)";
                CurrentPage = 1;
            }
            finally
            {
                _suppressFilter = false;
            }
            _ = LoadAsync();
        }

        [RelayCommand]
        private void QuickFilterLowStock()
        {
            _suppressFilter = true;
            try
            {
                SelectedStatusFilter = "Produits actifs";
                StockFilter = "Stock faible (<= min)";
                CurrentPage = 1;
            }
            finally
            {
                _suppressFilter = false;
            }
            _ = LoadAsync();
        }

        [RelayCommand]
        private void QuickFilterOutOfStock()
        {
            _suppressFilter = true;
            try
            {
                SelectedStatusFilter = "Produits actifs";
                StockFilter = "Ruptures & Négatifs (<= 0)";
                CurrentPage = 1;
            }
            finally
            {
                _suppressFilter = false;
            }
            _ = LoadAsync();
        }

        [RelayCommand(CanExecute = nameof(CanGoPrevPage))]
        private async Task PrevPageAsync()
        {
            if (CurrentPage <= 1) return;
            CurrentPage--;
            await LoadAsync();
        }

        [RelayCommand(CanExecute = nameof(CanGoNextPage))]
        private async Task NextPageAsync()
        {
            if (CurrentPage >= TotalPages) return;
            CurrentPage++;
            await LoadAsync();
        }

        public void ApplyInitialStockFilter(string stockFilter)
        {
            _suppressFilter = true;
            try
            {
                SelectedStatusFilter = "Produits actifs";
                if (CategoryOptions.Count > 0) SelectedCategory = CategoryOptions[0];
                SelectedBrand = "Toutes les marques";
                SearchQuery = string.Empty;
                SelectedSearchColumn = "Tous";
                StockFilter = string.IsNullOrWhiteSpace(stockFilter) ? "Tous" : stockFilter;
                CurrentPage = 1;
            }
            finally
            {
                _suppressFilter = false;
            }
            _ = LoadAsync();
        }

        [RelayCommand]
        private Task LoadProductsAsync() => LoadAsync();

        // ============================================================
        // Server-Paginated Workspace Load via get_products_workspace
        // ============================================================

        private int? GetFilterCategoryId() =>
            SelectedCategory != null && SelectedCategory.Id > 0 ? SelectedCategory.Id : null;

        private string GetFilterBrand() =>
            string.IsNullOrWhiteSpace(SelectedBrand) || SelectedBrand == "Toutes les marques"
                ? "Tous"
                : SelectedBrand;

        public async Task LoadAsync()
        {
            var cts = DisposeHelper.ReplaceCts(ref _loadCts);
            var token = cts.Token;

            IsBusy = true;
            PrevPageCommand.NotifyCanExecuteChanged();
            NextPageCommand.NotifyCanExecuteChanged();
            ErrorMessage = null;

            try
            {
                var pageResult = await _productService.GetProductsWorkspaceAsync(
                    statusFilter: SelectedStatusFilter,
                    categoryId: GetFilterCategoryId(),
                    brand: GetFilterBrand(),
                    stockFilter: StockFilter,
                    search: SearchQuery,
                    searchColumn: SelectedSearchColumn,
                    page: CurrentPage,
                    pageSize: PageSize,
                    cancellationToken: token);

                if (token.IsCancellationRequested) return;

                foreach (var p in pageResult.Items)
                {
                    if (_selectedProductIds.Contains(p.Id))
                        p.IsSelected = true;
                }

                ProductsList = new ObservableCollection<Product>(pageResult.Items);
                TotalItems = pageResult.TotalCount;
                FilteredFifoValue = Math.Round(pageResult.FilteredFifoValue, 2);

                int computedPages = Math.Max(1, (int)Math.Ceiling(TotalItems / (double)Math.Max(PageSize, 1)));
                if (CurrentPage > computedPages)
                {
                    CurrentPage = computedPages;
                }

                if (!_lookupsLoaded || CategoryOptions.Count <= 1)
                {
                    _suppressFilter = true;
                    try
                    {
                        int prevCatId = SelectedCategory?.Id ?? 0;
                        CategoryOptions.Clear();
                        CategoryOptions.Add(new Category { Id = 0, Name = "Toutes les catégories" });
                        foreach (var c in pageResult.Categories) CategoryOptions.Add(c);
                        SelectedCategory = CategoryOptions.FirstOrDefault(c => c.Id == prevCatId) ?? CategoryOptions[0];

                        string prevBrand = SelectedBrand ?? "Toutes les marques";
                        BrandOptions.Clear();
                        BrandOptions.Add("Toutes les marques");
                        BrandOptions.Add("Sans marque");
                        foreach (var b in pageResult.Brands) BrandOptions.Add(b);
                        SelectedBrand = BrandOptions.FirstOrDefault(b => string.Equals(b, prevBrand, StringComparison.OrdinalIgnoreCase))
                            ?? "Toutes les marques";
                        _lookupsLoaded = true;
                    }
                    finally
                    {
                        _suppressFilter = false;
                    }
                }

                KpiTotalProducts = pageResult.Summary.TotalProducts;
                KpiActiveCount = pageResult.Summary.ActiveCount;
                KpiInactiveCount = pageResult.Summary.InactiveCount;
                KpiInStockCount = pageResult.Summary.InStockCount;
                KpiNormalStockCount = pageResult.Summary.NormalStockCount;
                KpiFifoStockValue = pageResult.Summary.FifoStockValue;
                KpiTotalUnits = pageResult.Summary.TotalUnitsInStock;
                KpiLowStockCount = pageResult.Summary.LowStockCount;
                KpiOutOrNegativeCount = pageResult.Summary.OutOrNegativeCount;
                KpiNegativeStockCount = pageResult.Summary.NegativeStockCount;

                OnPropertyChanged(nameof(KpiActiveSubtitle));
                OnPropertyChanged(nameof(KpiFifoSubtitle));
                OnPropertyChanged(nameof(KpiInStockSubtitle));
                OnPropertyChanged(nameof(KpiLowStockSubtitle));
                OnPropertyChanged(nameof(KpiOutSubtitle));
                OnPropertyChanged(nameof(ShowDeficitAlertBanner));
                OnPropertyChanged(nameof(DeficitAlertBannerText));
                OnPropertyChanged(nameof(FilteredCountText));
                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(HasPagination));
                OnPropertyChanged(nameof(CanGoPrevPage));
                OnPropertyChanged(nameof(CanGoNextPage));
                OnPropertyChanged(nameof(PageSummaryText));
                UpdateHasSelectedProducts();
            }
            catch (OperationCanceledException)
            {
                // Superseded by newer load
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des produits : {ex.Message}";
            }
            finally
            {
                if (!token.IsCancellationRequested)
                {
                    IsBusy = false;
                    PrevPageCommand.NotifyCanExecuteChanged();
                    NextPageCommand.NotifyCanExecuteChanged();
                    OnPropertyChanged(nameof(IsEmptyState));
                }
            }
        }

        private async Task<List<Product>> ResolveTargetProductsAsync(bool useAllFilteredWhenNoneSelected)
        {
            if (_selectedProductIds.Count > 0)
            {
                var visibleMatches = ProductsList.Where(p => _selectedProductIds.Contains(p.Id)).ToList();
                if (visibleMatches.Count == _selectedProductIds.Count)
                    return visibleMatches;

                var allWs = await _productService.GetProductsWorkspaceAsync(
                    statusFilter: "Tous les produits",
                    categoryId: null,
                    brand: "Tous",
                    stockFilter: "Tous",
                    search: null,
                    searchColumn: "Tous",
                    page: 1,
                    pageSize: 5000);
                return allWs.Items.Where(p => _selectedProductIds.Contains(p.Id)).ToList();
            }

            if (!useAllFilteredWhenNoneSelected || TotalItems <= ProductsList.Count)
                return ProductsList.ToList();

            var filteredWs = await _productService.GetProductsWorkspaceAsync(
                statusFilter: SelectedStatusFilter,
                categoryId: GetFilterCategoryId(),
                brand: GetFilterBrand(),
                stockFilter: StockFilter,
                search: SearchQuery,
                searchColumn: SelectedSearchColumn,
                page: 1,
                pageSize: 5000);
            return filteredWs.Items;
        }

        // ============================================================
        // CRUD, Stock Adjustment & Lifecycle Actions
        // ============================================================

        [RelayCommand]
        private void AddProduct()
        {
            if (!IsAdmin) return;
            QuickAddProductVM.Open();
        }

        [RelayCommand]
        private void EditProduct(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target != null)
            {
                QuickAddProductVM.OpenForEdit(target);
            }
        }

        [RelayCommand]
        private async Task OpenStockCardAsync(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target == null) return;

            var vm = new ProductStockCardViewModel(
                target.Id,
                target,
                _productService,
                _inventoryService,
                _transactionService,
                _pdfGenerationService);

            var window = new ProductStockCardWindow(vm);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
            {
                window.Owner = Application.Current.MainWindow;
            }

            window.ShowDialog();
            if (vm.HasStockChanged)
            {
                await LoadAsync();
            }
        }

        [RelayCommand]
        private async Task AdjustStockAsync(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target == null) return;

            var breakdown = new InventoryValueBreakdown
            {
                ProductId = target.Id,
                ProductName = target.Name ?? "Produit",
                Brand = target.Brand ?? "",
                Reference = target.Reference ?? "",
                Quantity = target.StockActuel ?? 0,
                AverageCost = target.FifoAvgCost > 0 ? target.FifoAvgCost : (target.BuyingPrice ?? 0m),
                TotalValue = target.FifoValue
            };

            var window = new StockAdjustmentWindow(breakdown, _inventoryService);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
            {
                window.Owner = Application.Current.MainWindow;
            }

            if (window.ShowDialog() == true)
            {
                InfoMessage = $"Stock ajusté pour « {target.Name} ».";
                await LoadAsync();
            }
        }

        [RelayCommand]
        private async Task ArchiveOrDeleteProductAsync(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target == null) return;

            bool hardDelete = false;
            string prompt = target.CanHardDelete
                ? $"Voulez-vous archiver le produit « {target.Name} » ?\n\n• Oui = Archiver (masquer du catalogue actif)\n• Non = Annuler"
                : $"Le produit « {target.Name} » est lié à {target.TxItemsCount} ligne(s) de transaction.\n\nVoulez-vous l'archiver (le masquer du catalogue actif sans altérer l'historique) ?";

            if (!(target.IsActive ?? true))
            {
                if (!target.CanHardDelete)
                {
                    MessageBox.Show(
                        $"« {target.Name} » est déjà archivé et possède {target.TxItemsCount} ligne(s) historique(s). Il ne peut pas être supprimé définitivement.",
                        "Archivage", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                hardDelete = true;
                prompt = $"Supprimer définitivement « {target.Name} » de la base de données ?\n\nCette action est irréversible.";
            }

            var confirm = MessageBox.Show(prompt, "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (confirm != MessageBoxResult.Yes) return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                var res = await _productService.SafeDeleteOrArchiveProductAsync(target.Id, hardDelete);
                if (!res.Success)
                {
                    ErrorMessage = res.Message;
                    return;
                }

                InfoMessage = res.Message;
                await LoadAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task HardDeleteProductAsync(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target == null) return;

            if (!target.CanHardDelete)
            {
                MessageBox.Show(
                    $"Suppression définitive impossible : « {target.Name} » est référencé dans {target.TxItemsCount} ligne(s) de transaction.\nUtilisez « Archiver » à la place.",
                    "Suppression bloquée", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var confirm = MessageBox.Show(
                $"Supprimer définitivement le produit « {target.Name} » ?\n\nCette action est irréversible.",
                "Suppression définitive", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (confirm != MessageBoxResult.Yes) return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                var res = await _productService.SafeDeleteOrArchiveProductAsync(target.Id, hardDelete: true);
                if (!res.Success)
                {
                    ErrorMessage = res.Message;
                    return;
                }

                InfoMessage = res.Message;
                await LoadAsync();
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task ReactivateProductAsync(Product? product)
        {
            if (!IsAdmin) return;
            var target = product ?? SelectedProduct;
            if (target == null) return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                var res = await _productService.ReactivateProductAsync(target.Id);
                if (!res.Success)
                {
                    ErrorMessage = res.Message;
                    return;
                }

                InfoMessage = $"Produit « {target.Name} » réactivé.";
                await LoadAsync();
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task DeleteSelectedAsync()
        {
            if (!IsAdmin) return;
            var selected = await ResolveTargetProductsAsync(useAllFilteredWhenNoneSelected: false);
            if (_selectedProductIds.Count == 0 || selected.Count == 0) return;

            int usedCount = selected.Count(p => !p.CanHardDelete);

            string msg = usedCount > 0
                ? $"Archiver {selected.Count} produit(s) sélectionné(s) ?\n({usedCount} produit(s) ont des transactions et seront archivés.)"
                : $"Archiver {selected.Count} produit(s) sélectionné(s) ?\n(Vous pourrez les réactiver à tout moment depuis le filtre « Produits inactifs ».)";

            if (MessageBox.Show(msg, "Archivage groupé", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
                return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                int done = 0;
                foreach (var p in selected)
                {
                    var res = await _productService.SafeDeleteOrArchiveProductAsync(p.Id, hardDelete: false);
                    if (res.Success) done++;
                }

                ClearSelection();
                InfoMessage = $"{done} produit(s) archivé(s).";
                await LoadAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'archivage groupé : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task ReactivateSelectedAsync()
        {
            if (!IsAdmin) return;
            var selected = await ResolveTargetProductsAsync(useAllFilteredWhenNoneSelected: false);
            if (_selectedProductIds.Count == 0 || selected.Count == 0) return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                int done = 0;
                foreach (var p in selected)
                {
                    var res = await _productService.ReactivateProductAsync(p.Id);
                    if (res.Success) done++;
                }

                ClearSelection();
                InfoMessage = $"{done} produit(s) réactivé(s).";
                await LoadAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la réactivation groupée : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        // ============================================================
        // Barcode Label Printing (QuestPDF Étiquettes)
        // ============================================================

        [RelayCommand]
        private async Task PrintLabelsAsync()
        {
            try
            {
                ErrorMessage = null;
                IsBusy = true;
                var targets = await ResolveTargetProductsAsync(useAllFilteredWhenNoneSelected: true);

                if (targets.Count == 0)
                {
                    MessageBox.Show("Aucun produit à imprimer.", "Étiquettes", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                if (targets.Count > 60)
                {
                    var confirm = MessageBox.Show(
                        $"Vous allez générer {targets.Count} étiquettes code-barres ({Math.Ceiling(targets.Count / 21.0)} page(s) A4).\n\nContinuer ?",
                        "Impression d'étiquettes", MessageBoxButton.YesNo, MessageBoxImage.Question);
                    if (confirm != MessageBoxResult.Yes) return;
                }

                var path = await _pdfGenerationService.GenerateProductLabelsPdfAsync(targets);
                InfoMessage = $"Planche d'étiquettes générée ({targets.Count} produit(s)) : {Path.GetFileName(path)}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la génération des étiquettes : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task PrintSingleLabelAsync(Product? product)
        {
            var target = product ?? SelectedProduct;
            if (target == null) return;

            try
            {
                IsBusy = true;
                var path = await _pdfGenerationService.GenerateProductLabelsPdfAsync(new List<Product> { target });
                InfoMessage = $"Étiquette générée : {Path.GetFileName(path)}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'impression de l'étiquette : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        // ============================================================
        // Excel Export (.xlsx via ClosedXML)
        // ============================================================

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            try
            {
                ErrorMessage = null;
                IsBusy = true;
                var rowsToExport = await ResolveTargetProductsAsync(useAllFilteredWhenNoneSelected: true);

                if (rowsToExport.Count == 0)
                {
                    MessageBox.Show("Aucun produit à exporter.", "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var dialog = new SaveFileDialog
                {
                    Title = "Exporter le catalogue produits en Excel",
                    Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                    FileName = $"Catalogue_Produits_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                    DefaultExt = ".xlsx"
                };
                if (dialog.ShowDialog() != true) return;

                bool includeCostColumns = IsAdmin;
                await Task.Run(() => BuildProductsExcelWorkbook(dialog.FileName, rowsToExport, includeCostColumns));
                InfoMessage = $"Export Excel réussi ({rowsToExport.Count} produit(s)).";
                MessageBox.Show($"Catalogue exporté avec succès ({rowsToExport.Count} produit(s)).\n{dialog.FileName}",
                    "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export Excel : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        public static void BuildProductsExcelWorkbook(string filePath, List<Product> products, bool includeCostColumns = true)
        {
            using var workbook = new XLWorkbook();
            var ws = workbook.Worksheets.Add("Catalogue_Produits");

            string[] headers = includeCostColumns
                ? new[]
                {
                    "Statut", "Nom du produit", "Référence", "Code-barres", "Catégorie", "Marque",
                    "Pièces / Carton", "Prix d'Achat (DA)", "Prix de Détail (DA)", "Marge Détail (DA)", "Marge Détail (%)",
                    "Prix de Gros (DA)", "Marge Gros (DA)", "Stock Actuel", "Stock Minimum", "Stock FIFO", "Valorisation FIFO (DA)"
                }
                : new[]
                {
                    "Statut", "Nom du produit", "Référence", "Code-barres", "Catégorie", "Marque",
                    "Pièces / Carton", "Prix de Détail (DA)", "Prix de Gros (DA)", "Stock Actuel", "Stock Minimum"
                };

            VentesHistoriqueViewModel.StyleHeaderRow(ws, headers);

            int r = 2;
            int sumStock = 0;
            decimal sumFifoQty = 0m;
            decimal sumFifoVal = 0m;

            foreach (var p in products)
            {
                ws.Cell(r, 1).Value = p.IsActiveStatusText ?? ((p.IsActive ?? true) ? "Actif" : "Inactif");
                ws.Cell(r, 2).Value = p.Name ?? string.Empty;
                ws.Cell(r, 3).Style.NumberFormat.Format = "@";
                ws.Cell(r, 3).Value = p.Reference ?? "";
                ws.Cell(r, 4).Style.NumberFormat.Format = "@";
                ws.Cell(r, 4).Value = p.Barcode ?? "";
                ws.Cell(r, 5).Value = p.DisplayCategory;
                ws.Cell(r, 6).Value = string.IsNullOrWhiteSpace(p.Brand) ? "—" : p.Brand;
                ws.Cell(r, 7).Value = p.PiecesPerCarton ?? 1;

                if (includeCostColumns)
                {
                    ws.Cell(r, 8).Value = p.BuyingPrice ?? 0m;
                    ws.Cell(r, 9).Value = p.PricePerUnit ?? 0m;
                    ws.Cell(r, 10).Value = p.RetailMarginValue ?? 0m;
                    ws.Cell(r, 11).Value = p.RetailMarginPercent ?? 0m;
                    ws.Cell(r, 12).Value = p.PricePerCarton ?? 0m;
                    ws.Cell(r, 13).Value = p.WholesaleMarginValue ?? 0m;
                    ws.Cell(r, 14).Value = p.StockActuel ?? 0;
                    ws.Cell(r, 15).Value = p.StockMinimum ?? 10;
                    ws.Cell(r, 16).Value = p.FifoQty;
                    ws.Cell(r, 17).Value = p.FifoValue;

                    ws.Range(r, 8, r, 13).Style.NumberFormat.Format = "#,##0.00";
                    ws.Cell(r, 11).Style.NumberFormat.Format = "0.0";
                    ws.Range(r, 14, r, 15).Style.NumberFormat.Format = "#,##0";
                    ws.Cell(r, 16).Style.NumberFormat.Format = "#,##0.##";
                    ws.Cell(r, 17).Style.NumberFormat.Format = "#,##0.00";

                    if ((p.StockActuel ?? 0) <= 0)
                        ws.Cell(r, 14).Style.Font.FontColor = XLColor.FromHtml("#DC2626");
                }
                else
                {
                    ws.Cell(r, 8).Value = p.PricePerUnit ?? 0m;
                    ws.Cell(r, 9).Value = p.PricePerCarton ?? 0m;
                    ws.Cell(r, 10).Value = p.StockActuel ?? 0;
                    ws.Cell(r, 11).Value = p.StockMinimum ?? 10;

                    ws.Range(r, 8, r, 9).Style.NumberFormat.Format = "#,##0.00";
                    ws.Range(r, 10, r, 11).Style.NumberFormat.Format = "#,##0";

                    if ((p.StockActuel ?? 0) <= 0)
                        ws.Cell(r, 10).Style.Font.FontColor = XLColor.FromHtml("#DC2626");
                }

                if (!(p.IsActive ?? true))
                {
                    ws.Row(r).Style.Font.FontColor = XLColor.FromHtml("#94A3B8");
                }
                else
                {
                    sumStock += (p.StockActuel ?? 0);
                    sumFifoQty += p.FifoQty;
                    sumFifoVal += p.FifoValue;
                }
                r++;
            }

            // Active totals footer
            ws.Cell(r, 1).Value = "TOTAL ACTIF";
            ws.Row(r).Style.Font.Bold = true;
            ws.Range(r, 1, r, headers.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            int stockCol = includeCostColumns ? 14 : 10;
            ws.Cell(r, stockCol).Value = sumStock;
            ws.Cell(r, stockCol).Style.NumberFormat.Format = "#,##0";
            if (includeCostColumns)
            {
                ws.Cell(r, 16).Value = sumFifoQty;
                ws.Cell(r, 16).Style.NumberFormat.Format = "#,##0.##";
                ws.Cell(r, 17).Value = sumFifoVal;
                ws.Cell(r, 17).Style.NumberFormat.Format = "#,##0.00";
            }

            ws.SheetView.FreezeRows(1);
            if (r > 2) ws.Range(1, 1, r - 1, headers.Length).SetAutoFilter();
            try { ws.Columns(1, headers.Length).AdjustToContents(1, 50); } catch { }

            workbook.SaveAs(filePath);
        }

        // ============================================================
        // Bulk Excel / CSV Import Wizard Overlay
        // ============================================================

        [ObservableProperty]
        private bool _isImportOverlayOpen;

        [ObservableProperty]
        private bool _isImporting;

        [ObservableProperty]
        private string _importFilePath = string.Empty;

        [ObservableProperty]
        private string _importPreviewSummary = string.Empty;

        [ObservableProperty]
        private string _importStatusMessage = string.Empty;

        private List<List<string>>? _pendingImportRows;

        public bool CanExecuteImport => !IsImporting && _pendingImportRows != null && _pendingImportRows.Count > 1;

        [RelayCommand]
        private void OpenImportModal()
        {
            if (!IsAdmin) return;
            ImportFilePath = string.Empty;
            ImportPreviewSummary = "Téléchargez le modèle Excel ou sélectionnez un fichier .xlsx / .csv contenant vos produits.";
            ImportStatusMessage = string.Empty;
            _pendingImportRows = null;
            OnPropertyChanged(nameof(CanExecuteImport));
            IsImportOverlayOpen = true;
        }

        [RelayCommand]
        private void CloseImportModal()
        {
            IsImportOverlayOpen = false;
        }

        [RelayCommand]
        private void DownloadImportTemplate()
        {
            var dialog = new SaveFileDialog
            {
                Title = "Enregistrer le modèle d'import produits",
                Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                FileName = "Modele_Import_Produits.xlsx",
                DefaultExt = ".xlsx"
            };
            if (dialog.ShowDialog() != true) return;

            BuildImportTemplateWorkbook(dialog.FileName);
            MessageBox.Show($"Modèle enregistré :\n{dialog.FileName}", "Modèle Excel", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        public static void BuildImportTemplateWorkbook(string filePath)
        {
            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add("Modele_Produits");
            string[] headers =
            {
                "Nom du produit", "Référence", "Code-barres", "Marque", "Catégorie",
                "Pièces / Carton", "Prix d'Achat", "Prix de Détail", "Prix de Gros", "Stock Minimum", "Statut"
            };
            VentesHistoriqueViewModel.StyleHeaderRow(ws, headers);

            ws.Cell(2, 1).Value = "SPOT LED 12W ENCASTRABLE";
            ws.Cell(2, 2).Value = "SP-12W";
            ws.Cell(2, 3).Style.NumberFormat.Format = "@";
            ws.Cell(2, 3).Value = "2001234567893";
            ws.Cell(2, 4).Value = "NOURLUX";
            ws.Cell(2, 5).Value = "SPOTE";
            ws.Cell(2, 6).Value = 20;
            ws.Cell(2, 7).Value = 280.00m;
            ws.Cell(2, 8).Value = 400.00m;
            ws.Cell(2, 9).Value = 340.00m;
            ws.Cell(2, 10).Value = 10;
            ws.Cell(2, 11).Value = "Actif";

            ws.SheetView.FreezeRows(1);
            try { ws.Columns(1, headers.Length).AdjustToContents(1, 45); } catch { }
            wb.SaveAs(filePath);
        }

        [RelayCommand]
        private void ChooseImportFile()
        {
            var dialog = new OpenFileDialog
            {
                Title = "Choisir un fichier produits (.xlsx ou .csv)",
                Filter = "Fichiers Excel & CSV (*.xlsx;*.csv)|*.xlsx;*.csv|Classeur Excel (*.xlsx)|*.xlsx|CSV (*.csv)|*.csv"
            };
            if (dialog.ShowDialog() != true) return;

            try
            {
                var rows = TabularImportHelper.ReadTabularRows(dialog.FileName);
                _pendingImportRows = rows;
                ImportFilePath = dialog.FileName;
                ImportStatusMessage = string.Empty;

                if (rows.Count < 2)
                {
                    ImportPreviewSummary = "Le fichier sélectionné ne contient aucune ligne de données exploitable.";
                }
                else
                {
                    ImportPreviewSummary = $"{rows.Count - 1} ligne(s) produit détectée(s). Colonnes : {string.Join(", ", rows[0].Take(8))}" +
                                           (rows[0].Count > 8 ? "..." : "");
                }
                OnPropertyChanged(nameof(CanExecuteImport));
            }
            catch (Exception ex)
            {
                _pendingImportRows = null;
                ImportStatusMessage = $"Impossible de lire le fichier : {ex.Message}";
                OnPropertyChanged(nameof(CanExecuteImport));
            }
        }

        [RelayCommand(CanExecute = nameof(CanExecuteImport))]
        private async Task ExecuteImportAsync()
        {
            if (_pendingImportRows == null || _pendingImportRows.Count < 2) return;

            IsImporting = true;
            ImportStatusMessage = "Importation en cours...";
            OnPropertyChanged(nameof(CanExecuteImport));

            try
            {
                var res = await _productService.ImportProductsFromRowsAsync(_pendingImportRows);
                ImportStatusMessage = res.Message + (res.Errors.Count > 0
                    ? "\n\nPremières alertes :\n• " + string.Join("\n• ", res.Errors.Take(5))
                    : "");

                if (res.Success)
                {
                    InfoMessage = res.Message;
                    await LoadAsync();
                }
            }
            catch (Exception ex)
            {
                ImportStatusMessage = $"Erreur lors de l'import : {ex.Message}";
            }
            finally
            {
                IsImporting = false;
                OnPropertyChanged(nameof(CanExecuteImport));
            }
        }
    }
}
