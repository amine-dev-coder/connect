using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class ProductsViewModel : ObservableObject
    {

        
        [ObservableProperty]
        private System.Collections.Generic.List<Category> _categories = new System.Collections.Generic.List<Category>();

        [ObservableProperty]
        private ObservableCollection<Product> _productsList = new ObservableCollection<Product>();

        [ObservableProperty]
        private Product _selectedProduct;



        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private bool _isBusy;

        [ObservableProperty]
        private string _errorMessage;

        public QuickAddProductViewModel QuickAddProductVM { get; }

        // Pagination Properties
        [ObservableProperty]
        private int _currentPage = 1;

        [ObservableProperty]
        private int _pageSize = 10000; // Load all products

        [ObservableProperty]
        private int _totalItems;

        public int TotalPages => (int)Math.Ceiling((double)TotalItems / PageSize);

        [ObservableProperty]
        private bool _isAllSelected;

        [ObservableProperty]
        private bool _hasSelectedProducts;

        private bool _isUpdatingAllSelected = false;

        partial void OnIsAllSelectedChanged(bool value)
        {
            if (_isUpdatingAllSelected) return;

            foreach (var p in ProductsList)
            {
                p.IsSelected = value;
            }
            
            // Force the DataGrid to refresh rows to update the visual state of the checkboxes
            var view = System.Windows.Data.CollectionViewSource.GetDefaultView(ProductsList);
            view?.Refresh();

            UpdateHasSelectedProducts();
        }

        [RelayCommand]
        private void UpdateHasSelectedProducts()
        {
            HasSelectedProducts = ProductsList.Any(p => p.IsSelected);
            
            _isUpdatingAllSelected = true;
            IsAllSelected = ProductsList.Count > 0 && ProductsList.All(p => p.IsSelected);
            _isUpdatingAllSelected = false;
        }

        // Debounce timer
        private System.Windows.Threading.DispatcherTimer _searchTimer;

        private readonly SupabaseService _supabaseService;

        public ProductsViewModel(SupabaseService supabaseService, QuickAddProductViewModel quickAddProductVM)
        {
            _supabaseService = supabaseService;
            QuickAddProductVM = quickAddProductVM;
            QuickAddProductVM.OnProductAdded = async (newProduct) =>
            {
                await LoadProductsAsync();
            };
            QuickAddProductVM.OnProductUpdated = async (updatedProduct) =>
            {
                await LoadProductsAsync();
            };

            _searchTimer = new System.Windows.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromMilliseconds(300)
            };
            _searchTimer.Tick += (s, e) =>
            {
                _searchTimer.Stop();
                CurrentPage = 1;
                FilterProducts();
            };

            LoadProductsCommand.Execute(null);
        }

        // State Persistence
        public Models.DataGridState GridState { get; set; } = new Models.DataGridState();

        // Smart Search Properties
        public System.Collections.Generic.List<string> SearchColumns { get; } = new System.Collections.Generic.List<string>
        {
            "Tous",
            "Nom du produit",
            "Catégorie",
            "Référence",
            "Marque",
            "Prix d'achat"
        };

        [ObservableProperty]
        private string _selectedSearchColumn = "Tous";

        partial void OnSelectedSearchColumnChanged(string value)
        {
            CurrentPage = 1;
            FilterProducts();
        }

        [ObservableProperty]
        private string _stockFilter = "Tous";

        partial void OnStockFilterChanged(string value)
        {
            CurrentPage = 1;
            FilterProducts();
        }

        public System.Collections.Generic.List<string> StockFilterOptions { get; } = new System.Collections.Generic.List<string>
        {
            "Tous",
            "En stock (> 0)",
            "Stock faible (< 10)",
            "Rupture de stock (0)"
        };

        [ObservableProperty]
        private string _selectedStatusFilter = "Produits actifs";

        partial void OnSelectedStatusFilterChanged(string value)
        {
            CurrentPage = 1;
            // Since this hits the database, we need to reload from DB
            LoadProductsCommand.Execute(null);
        }

        public System.Collections.Generic.List<string> StatusFilterOptions { get; } = new System.Collections.Generic.List<string>
        {
            "Produits actifs",
            "Produits inactifs",
            "Tous les produits"
        };

        private System.Collections.Generic.List<Product> _allProductsCache;

        [RelayCommand]
        private async Task LoadProductsAsync()
        {
            if (IsBusy) return;

            IsBusy = true;
            ErrorMessage = string.Empty;

            try
            {
                // Fetch categories
                try 
                {
                    Categories = await _supabaseService.GetCategoriesAsync();
                }
                catch 
                {
                    Categories = new System.Collections.Generic.List<Category>();
                }

                // Fetch ALL products based on status filter
                var (products, totalCount) = await _supabaseService.GetProductsAsync(1, 10000, "", "Tous", SelectedStatusFilter);
                
                // Enhance products with UI properties
                foreach (var p in products)
                {
                    EnhanceProduct(p);
                }

                _allProductsCache = products.OrderBy(p => p.Name).ToList();
                
                // Apply current filters
                FilterProductsCore();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des produits : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        private void EnhanceProduct(Product p)
        {
            // Set Category Name
            if (p.CategoryId.HasValue && Categories != null)
            {
                var cat = Categories.FirstOrDefault(c => c.Id == p.CategoryId.Value);
                p.CategoryName = cat?.Name ?? p.CategoryId.ToString();
            }
            else
            {
                p.CategoryName = "-";
            }

            // Calculate Retail Margin
            if (p.BuyingPrice.HasValue && p.PricePerUnit.HasValue)
            {
                p.RetailMarginValue = p.PricePerUnit.Value - p.BuyingPrice.Value;
                if (p.BuyingPrice.Value > 0)
                {
                    p.RetailMarginPercent = (p.RetailMarginValue.Value / p.BuyingPrice.Value) * 100;
                }
                else
                {
                    p.RetailMarginPercent = null;
                }
            }
            else
            {
                p.RetailMarginValue = null;
                p.RetailMarginPercent = null;
            }

            // Calculate Wholesale Margin
            if (p.BuyingPrice.HasValue && p.PricePerCarton.HasValue)
            {
                p.WholesaleMarginValue = p.PricePerCarton.Value - p.BuyingPrice.Value;
                if (p.BuyingPrice.Value > 0)
                {
                    p.WholesaleMarginPercent = (p.WholesaleMarginValue.Value / p.BuyingPrice.Value) * 100;
                }
                else
                {
                    p.WholesaleMarginPercent = null;
                }
            }
            else
            {
                p.WholesaleMarginValue = null;
                p.WholesaleMarginPercent = null;
            }

            // Calculate Stock Status
            int currentStock = p.StockActuel ?? 0;
            int minStock = p.StockMinimum ?? 10; // Default to 10 if null

            if (currentStock == 0)
            {
                p.StockStatusColor = "#EF4444"; // Red
                p.StockStatusText = "Rupture de stock";
            }
            else if (currentStock < minStock)
            {
                p.StockStatusColor = "#F59E0B"; // Yellow
                p.StockStatusText = "Stock faible";
            }
            else
            {
                p.StockStatusColor = "#10B981"; // Green
                p.StockStatusText = "En stock";
            }

            // Calculate IsActive Status
            if (p.IsActive ?? true)
            {
                p.IsActiveStatusIcon = "●";
                p.IsActiveStatusText = "Actif";
                p.IsActiveStatusColor = "#10B981"; // Green
            }
            else
            {
                p.IsActiveStatusIcon = "●";
                p.IsActiveStatusText = "Inactif";
                p.IsActiveStatusColor = "#6B7280"; // Gray/Red
            }

            // Calculate Wholesale Carton Total Price
            if (p.PricePerCarton.HasValue && p.PiecesPerCarton.HasValue && p.PiecesPerCarton.Value > 0)
            {
                p.WholesaleCartonTotalPrice = p.PricePerCarton.Value * p.PiecesPerCarton.Value;
            }
            else
            {
                p.WholesaleCartonTotalPrice = null;
            }
        }

        [RelayCommand]
        private void Search()
        {
            CurrentPage = 1;
            FilterProducts();
        }

        partial void OnSearchQueryChanged(string value)
        {
            _searchTimer.Stop();
            _searchTimer.Start();
        }

        private void FilterProducts()
        {
            if (_allProductsCache == null)
            {
                // If not loaded yet, wait for LoadProductsAsync
                return;
            }
            FilterProductsCore();
        }

        private void FilterProductsCore()
        {
            if (_allProductsCache == null) return;

            var filtered = _allProductsCache.AsEnumerable();

            // 1. Text Search
            if (!string.IsNullOrWhiteSpace(SearchQuery))
            {
                string searchLower = SearchQuery.ToLowerInvariant();
                filtered = filtered.Where(p =>
                {
                    if (SelectedSearchColumn == "Nom du produit")
                        return p.Name?.ToLowerInvariant().Contains(searchLower) == true;
                    if (SelectedSearchColumn == "Catégorie")
                        return p.CategoryName?.ToLowerInvariant().Contains(searchLower) == true;
                    if (SelectedSearchColumn == "Référence")
                        return p.Reference?.ToLowerInvariant().Contains(searchLower) == true;
                    if (SelectedSearchColumn == "Marque")
                        return p.Brand?.ToLowerInvariant().Contains(searchLower) == true;
                    if (SelectedSearchColumn == "Prix d'achat")
                        return p.BuyingPrice?.ToString().Contains(searchLower) == true;

                    // "Tous"
                    return (p.Name?.ToLowerInvariant().Contains(searchLower) == true) ||
                           (p.CategoryName?.ToLowerInvariant().Contains(searchLower) == true) ||
                           (p.Reference?.ToLowerInvariant().Contains(searchLower) == true) ||
                           (p.Brand?.ToLowerInvariant().Contains(searchLower) == true) ||
                           (p.BuyingPrice?.ToString().Contains(searchLower) == true);
                });
            }

            // 2. Stock Filter
            if (StockFilter == "Rupture de stock (0)")
                filtered = filtered.Where(p => (p.StockActuel ?? 0) == 0);
            else if (StockFilter == "Stock faible (< 10)")
                filtered = filtered.Where(p => (p.StockActuel ?? 0) > 0 && (p.StockActuel ?? 0) < 10);
            else if (StockFilter == "En stock (> 0)")
                filtered = filtered.Where(p => (p.StockActuel ?? 0) > 0);

            var resultList = filtered.ToList();
            ProductsList = new System.Collections.ObjectModel.ObservableCollection<Product>(resultList);
            TotalItems = resultList.Count;
            OnPropertyChanged(nameof(TotalPages));
            UpdateHasSelectedProducts();
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage++;
                FilterProducts();
            }
        }

        [RelayCommand]
        private void PreviousPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage--;
                FilterProducts();
            }
        }

        partial void OnPageSizeChanged(int value)
        {
            CurrentPage = 1;
            FilterProducts();
        }

        [RelayCommand]
        private void AddProduct()
        {
            QuickAddProductVM.Open();
        }

        [RelayCommand]
        private void EditProduct(Product product)
        {
            if (product != null)
            {
                QuickAddProductVM.OpenForEdit(product);
            }
        }

        [RelayCommand]
        private async Task DeleteProductAsync(Product product)
        {
            if (product == null) return;

            var result = MessageBox.Show($"Êtes-vous sûr de vouloir supprimer le produit '{product.Name}' ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (result == MessageBoxResult.Yes)
            {
                IsBusy = true;
                ErrorMessage = string.Empty;

                try
                {
                    await _supabaseService.DeleteProductAsync(product.Id);
                    
                    // Adjust current page if necessary
                    if (CurrentPage > TotalPages && CurrentPage > 1) 
                    {
                        CurrentPage--;
                    }
                    
                    FilterProducts();
                }
                catch (Exception ex)
                {
                    ErrorMessage = $"Erreur lors de la suppression : {ex.Message}";
                    MessageBox.Show(ErrorMessage, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                }
                finally
                {
                    IsBusy = false;
                }
            }
        }

        [RelayCommand]
        private async Task DeleteSelectedAsync()
        {
            var selectedProducts = ProductsList.Where(p => p.IsSelected).ToList();
            if (!selectedProducts.Any()) return;

            var result = MessageBox.Show($"Êtes-vous sûr de vouloir supprimer {selectedProducts.Count} produit(s) sélectionné(s) ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (result == MessageBoxResult.Yes)
            {
                IsBusy = true;
                ErrorMessage = string.Empty;

                try
                {
                    foreach (var product in selectedProducts)
                    {
                        await _supabaseService.DeleteProductAsync(product.Id);
                    }

                    IsAllSelected = false;
                    HasSelectedProducts = false;
                    
                    if (CurrentPage > TotalPages && CurrentPage > 1) 
                    {
                        CurrentPage--;
                    }
                    
                    FilterProducts();
                }
                catch (Exception ex)
                {
                    ErrorMessage = $"Erreur lors de la suppression groupée : {ex.Message}";
                    MessageBox.Show(ErrorMessage, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                }
                finally
                {
                    IsBusy = false;
                }
            }
        }
    }
}
