using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class PurchasesViewModel : ObservableObject
    {
        private readonly IPurchaseService _purchaseService;
        private readonly ISupplierService _supplierService;
        private readonly SupabaseService _supabaseService;

        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        [ObservableProperty]
        private ObservableCollection<Profile> _suppliers = new();

        public System.ComponentModel.ICollectionView SuppliersView { get; private set; }

        [ObservableProperty]
        private bool _isSupplierDropdownOpen;

        private string _supplierSearchText = string.Empty;
        public string SupplierSearchText
        {
            get => _supplierSearchText;
            set
            {
                if (SetProperty(ref _supplierSearchText, value))
                {
                    SuppliersView?.Refresh();
                    if (!string.IsNullOrWhiteSpace(value) && SelectedSupplier != null && value != SelectedSupplier.Name)
                    {
                        SelectedSupplier = null;
                        IsSupplierDropdownOpen = true;
                    }
                    else if (!string.IsNullOrWhiteSpace(value) && SelectedSupplier == null)
                    {
                        IsSupplierDropdownOpen = true;
                    }
                }
            }
        }

        [ObservableProperty]
        private Profile _selectedSupplier;

        [ObservableProperty]
        private decimal _supplierCurrentDebt;

        [ObservableProperty]
        private decimal _expectedDebtAfterPurchase;

        partial void OnSelectedSupplierChanged(Profile value)
        {
            if (value != null)
            {
                SupplierCurrentDebt = value.TotalDebt ?? 0m;
            }
            else
            {
                SupplierCurrentDebt = 0m;
            }
            UpdateTotals();
        }

        [ObservableProperty]
        private ObservableCollection<Product> _products = new();

        public System.ComponentModel.ICollectionView ProductsView { get; private set; }

        [ObservableProperty]
        private bool _isProductDropdownOpen;

        private string _productSearchText = string.Empty;
        public string ProductSearchText
        {
            get => _productSearchText;
            set
            {
                if (SetProperty(ref _productSearchText, value))
                {
                    ProductsView?.Refresh();
                    
                    // Auto-open dropdown if typing and we have a search string that isn't from a selected item
                    if (!string.IsNullOrWhiteSpace(value) && SelectedProduct != null && value != SelectedProduct.PurchaseDisplayName)
                    {
                        // Text changed manually (not by selection)
                        SelectedProduct = null;
                        IsProductDropdownOpen = true;
                    }
                    else if (!string.IsNullOrWhiteSpace(value) && SelectedProduct == null)
                    {
                        IsProductDropdownOpen = true;
                    }
                }
            }
        }

        [ObservableProperty]
        private Product _selectedProduct;

        // Represents the items in the current purchase cart
        [ObservableProperty]
        private ObservableCollection<PurchaseCartItem> _cartItems = new();

        [ObservableProperty]
        private decimal _subtotalAmount;

        [ObservableProperty]
        private decimal _discountAmount;

        [ObservableProperty]
        private decimal _totalAmount;

        [ObservableProperty]
        private decimal _amountPaid;

        [ObservableProperty]
        private decimal _remainingDebt;

        [ObservableProperty]
        private string _paymentMethod = "Espèces";

        [ObservableProperty]
        private string _purchaseNotes;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage;

        [ObservableProperty]
        private string _successMessage;

        // --- Price Edit Overlay Properties ---
        [ObservableProperty]
        private bool _isPriceEditOverlayVisible;

        [ObservableProperty]
        private PurchaseCartItem _selectedEditItem;

        // Temporary properties for editing
        [ObservableProperty]
        private decimal _editPurchasePrice;

        [ObservableProperty]
        private decimal _editRetailPrice;

        [ObservableProperty]
        private decimal _editRetailMargin;

        [ObservableProperty]
        private decimal _editWholesalePrice;

        [ObservableProperty]
        private decimal _editWholesaleMargin;

        private bool _isRecalculatingEdit;

        public ObservableCollection<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement Bancaire"
        };

        public PurchasesViewModel(
            IPurchaseService purchaseService,
            ISupplierService supplierService,
            SupabaseService supabaseService,
            QuickAddSupplierViewModel quickAddSupplierVM,
            QuickAddProductViewModel quickAddProductVM)
        {
            _purchaseService = purchaseService;
            _supplierService = supplierService;
            _supabaseService = supabaseService;
            
            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = (newSupplier) =>
            {
                Suppliers.Add(newSupplier);
                SelectedSupplier = newSupplier;
                SupplierSearchText = newSupplier.Name;
                IsSupplierDropdownOpen = false;
            };

            QuickAddProductVM = quickAddProductVM;
            QuickAddProductVM.OnProductAdded = (newProduct) =>
            {
                Products.Add(newProduct);
                SelectedProduct = newProduct;
                ProductSearchText = newProduct.Name;
                IsProductDropdownOpen = false;
                AddProductToCart(); // Automatically add to cart!
            };
        }

        [RelayCommand]
        public async Task LoadDataAsync()
        {
            if (IsLoading) return;
            IsLoading = true;
            ErrorMessage = string.Empty;

            try
            {
                // Load Suppliers
                var suppliers = await _supplierService.GetSuppliersAsync("");
                Suppliers = new ObservableCollection<Profile>(suppliers);
                
                SuppliersView = System.Windows.Data.CollectionViewSource.GetDefaultView(Suppliers);
                SuppliersView.Filter = (obj) =>
                {
                    if (obj is Profile p)
                    {
                        if (string.IsNullOrWhiteSpace(SupplierSearchText)) return true;
                        return p.Name != null && p.Name.ToLower().Contains(SupplierSearchText.ToLower());
                    }
                    return false;
                };
                OnPropertyChanged(nameof(SuppliersView));

                // Load Products
                var response = await _supabaseService.Client.From<Product>().Get();
                Products = new ObservableCollection<Product>(response.Models.Where(p => p.IsActive != false).OrderBy(p => p.Name));
                
                ProductsView = System.Windows.Data.CollectionViewSource.GetDefaultView(Products);
                ProductsView.Filter = (obj) =>
                {
                    if (obj is Product p)
                    {
                        if (string.IsNullOrWhiteSpace(ProductSearchText))
                            return true;

                        var search = ProductSearchText.ToLower();
                        return (p.SearchString != null && p.SearchString.Contains(search));
                    }
                    return false;
                };
                OnPropertyChanged(nameof(ProductsView));
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des données: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void AddProductToCart()
        {
            if (SelectedProduct == null) return;

            var existingItem = CartItems.FirstOrDefault(i => i.ProductId == SelectedProduct.Id);
            if (existingItem != null)
            {
                existingItem.Quantity++;
                UpdateTotals();
                return;
            }

            var newItem = new PurchaseCartItem(SelectedProduct);
            newItem.PropertyChanged += (s, e) => 
            {
                if (e.PropertyName == nameof(PurchaseCartItem.Quantity) || 
                    e.PropertyName == nameof(PurchaseCartItem.UnitPrice) ||
                    e.PropertyName == nameof(PurchaseCartItem.DiscountPercent))
                {
                    UpdateTotals();
                }
            };
            
            CartItems.Add(newItem);
            UpdateTotals();
            
            // Clear selection so user can pick another
            SelectedProduct = null;
            ProductSearchText = string.Empty;
        }

        [RelayCommand]
        private void RemoveItemFromCart(PurchaseCartItem item)
        {
            if (item != null && CartItems.Contains(item))
            {
                CartItems.Remove(item);
                UpdateTotals();
            }
        }

        // --- Price Edit Commands & Logic ---
        [RelayCommand]
        private void OpenPriceEdit(PurchaseCartItem item)
        {
            if (item == null) return;
            SelectedEditItem = item;
            
            _isRecalculatingEdit = true;
            EditPurchasePrice = item.UnitPrice;
            EditRetailPrice = item.RetailPrice;
            EditRetailMargin = item.RetailMarginPercent;
            EditWholesalePrice = item.WholesalePrice;
            EditWholesaleMargin = item.WholesaleMarginPercent;
            _isRecalculatingEdit = false;

            IsPriceEditOverlayVisible = true;
        }

        [RelayCommand]
        private void CancelPriceEdit()
        {
            SelectedEditItem = null;
            IsPriceEditOverlayVisible = false;
        }

        [RelayCommand]
        private void SavePriceEdit()
        {
            if (SelectedEditItem != null)
            {
                SelectedEditItem.UpdateSellingPrices(EditRetailPrice, EditRetailMargin, EditWholesalePrice, EditWholesaleMargin);
            }
            SelectedEditItem = null;
            IsPriceEditOverlayVisible = false;
        }

        partial void OnEditRetailPriceChanged(decimal value)
        {
            if (_isRecalculatingEdit || EditPurchasePrice <= 0) return;
            _isRecalculatingEdit = true;
            EditRetailMargin = Math.Round(((value - EditPurchasePrice) / EditPurchasePrice) * 100m, 2);
            _isRecalculatingEdit = false;
        }

        partial void OnEditRetailMarginChanged(decimal value)
        {
            if (_isRecalculatingEdit || EditPurchasePrice <= 0) return;
            _isRecalculatingEdit = true;
            EditRetailPrice = Math.Round(EditPurchasePrice * (1 + (value / 100m)), 2);
            _isRecalculatingEdit = false;
        }

        partial void OnEditWholesalePriceChanged(decimal value)
        {
            if (_isRecalculatingEdit || EditPurchasePrice <= 0) return;
            _isRecalculatingEdit = true;
            EditWholesaleMargin = Math.Round(((value - EditPurchasePrice) / EditPurchasePrice) * 100m, 2);
            _isRecalculatingEdit = false;
        }

        partial void OnEditWholesaleMarginChanged(decimal value)
        {
            if (_isRecalculatingEdit || EditPurchasePrice <= 0) return;
            _isRecalculatingEdit = true;
            EditWholesalePrice = Math.Round(EditPurchasePrice * (1 + (value / 100m)), 2);
            _isRecalculatingEdit = false;
        }

        partial void OnAmountPaidChanged(decimal value)
        {
            UpdateTotals();
        }

        partial void OnDiscountAmountChanged(decimal value)
        {
            if (value < 0) 
            { 
                DiscountAmount = 0; 
                return; 
            }
            // We can't easily clamp to SubtotalAmount here because SubtotalAmount might change 
            // after items are added. The Math.Max(0, Subtotal - Discount) in UpdateTotals handles it safely.
            UpdateTotals();
        }

        private void UpdateTotals()
        {
            SubtotalAmount = CartItems.Sum(i => i.TotalPrice);
            TotalAmount = Math.Max(0, SubtotalAmount - DiscountAmount);
            RemainingDebt = SupplierCurrentDebt + TotalAmount;
            ExpectedDebtAfterPurchase = RemainingDebt - AmountPaid;
        }

        [RelayCommand]
        private async Task SavePurchase()
        {
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            if (SelectedSupplier == null)
            {
                ErrorMessage = "Veuillez sélectionner un fournisseur.";
                return;
            }

            if (!CartItems.Any())
            {
                ErrorMessage = "Le panier est vide. Veuillez ajouter des produits.";
                return;
            }

            if (CartItems.Any(i => i.Quantity <= 0))
            {
                ErrorMessage = "La quantité de chaque produit doit être supérieure à 0.";
                return;
            }

            if (CartItems.Any(i => i.UnitPrice < 0))
            {
                ErrorMessage = "Le prix d'achat ne peut pas être négatif.";
                return;
            }

            if (AmountPaid > RemainingDebt)
            {
                ErrorMessage = "Le montant payé ne peut pas dépasser la dette totale restante.";
                return;
            }

            try
            {
                IsLoading = true;

                var transactionItems = CartItems.Select(ci => new TransactionItem
                {
                    ProductId = ci.ProductId.ToString(),
                    ProductName = ci.ProductName,
                    Quantity = ci.Quantity,
                    UnitPrice = ci.UnitPrice,
                    DiscountPercent = ci.DiscountPercent,
                    TotalPrice = ci.TotalPrice,
                    ProductBrand = ci.Brand,
                    ProductReference = ci.Reference
                }).ToList();

                var priceUpdates = CartItems.Select(ci => new ProductPriceUpdate
                {
                    ProductId = ci.ProductId,
                    PurchasePrice = ci.UnitPrice,
                    RetailPrice = ci.RetailPrice,
                    WholesalePrice = ci.WholesalePrice
                }).ToList();

                await _purchaseService.CreatePurchaseAsync(
                    SelectedSupplier,
                    TotalAmount,
                    AmountPaid,
                    PaymentMethod,
                    transactionItems,
                    PurchaseNotes,
                    DiscountAmount,
                    priceUpdates
                );

                SuccessMessage = "L'achat a été enregistré avec succès et le stock a été mis à jour.";
                ResetCart();
                _ = LoadDataAsync(); // Refresh the internal products list for the next purchase
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement de l'achat: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void ResetCart()
        {
            SelectedSupplier = null;
            SupplierSearchText = string.Empty;
            CartItems.Clear();
            AmountPaid = 0;
            DiscountAmount = 0;
            PurchaseNotes = string.Empty;
            PaymentMethod = "Espèces";
            UpdateTotals();
        }
    }

    // Helper class for UI binding in the DataGrid
    public partial class PurchaseCartItem : ObservableObject
    {
        public Guid ProductId { get; set; }
        public string ProductName { get; set; }
        public string Brand { get; set; }
        public string Reference { get; set; }
        public string PurchaseDisplayName { get; set; }

        [ObservableProperty]
        private int _quantity = 1;

        [ObservableProperty]
        private decimal _unitPrice;

        [ObservableProperty]
        private decimal _discountPercent;

        [ObservableProperty]
        private decimal _retailPrice;

        [ObservableProperty]
        private decimal _retailMarginPercent;

        [ObservableProperty]
        private decimal _wholesalePrice;

        [ObservableProperty]
        private decimal _wholesaleMarginPercent;

        public string FormattedRetailPrice => $"{RetailPrice:F2} ({RetailMarginPercent:F0}%)";
        public string FormattedWholesalePrice => $"{WholesalePrice:F2} ({WholesaleMarginPercent:F0}%)";

        public decimal TotalPrice => Quantity * UnitPrice * (1 - (DiscountPercent / 100m));

        private bool _isInternalUpdate;

        public PurchaseCartItem(Product product)
        {
            ProductId = product.Id;
            ProductName = product.Name;
            Brand = product.Brand;
            Reference = product.Reference;
            PurchaseDisplayName = product.PurchaseDisplayName;
            
            _isInternalUpdate = true;
            UnitPrice = product.BuyingPrice ?? 0;
            RetailPrice = product.PricePerUnit ?? 0;
            WholesalePrice = product.PricePerCarton ?? 0;
            
            CalculateMarginsFromPrices();
            _isInternalUpdate = false;
        }

        public void UpdateSellingPrices(decimal retailPrice, decimal retailMargin, decimal wholesalePrice, decimal wholesaleMargin)
        {
            _isInternalUpdate = true;
            RetailPrice = retailPrice;
            RetailMarginPercent = retailMargin;
            WholesalePrice = wholesalePrice;
            WholesaleMarginPercent = wholesaleMargin;
            
            OnPropertyChanged(nameof(FormattedRetailPrice));
            OnPropertyChanged(nameof(FormattedWholesalePrice));
            _isInternalUpdate = false;
        }

        partial void OnQuantityChanged(int value)
        {
            OnPropertyChanged(nameof(TotalPrice));
        }

        partial void OnUnitPriceChanged(decimal value)
        {
            OnPropertyChanged(nameof(TotalPrice));
            
            if (!_isInternalUpdate && value > 0)
            {
                // When purchase price changes, keep margins constant and recalculate selling prices
                _isInternalUpdate = true;
                RetailPrice = Math.Round(value * (1 + (RetailMarginPercent / 100m)), 2);
                WholesalePrice = Math.Round(value * (1 + (WholesaleMarginPercent / 100m)), 2);
                
                OnPropertyChanged(nameof(RetailPrice));
                OnPropertyChanged(nameof(WholesalePrice));
                OnPropertyChanged(nameof(FormattedRetailPrice));
                OnPropertyChanged(nameof(FormattedWholesalePrice));
                _isInternalUpdate = false;
            }
        }

        private void CalculateMarginsFromPrices()
        {
            if (UnitPrice > 0)
            {
                RetailMarginPercent = Math.Round(((RetailPrice - UnitPrice) / UnitPrice) * 100m, 2);
                WholesaleMarginPercent = Math.Round(((WholesalePrice - UnitPrice) / UnitPrice) * 100m, 2);
            }
            else
            {
                RetailMarginPercent = 0;
                WholesaleMarginPercent = 0;
            }
        }

        partial void OnDiscountPercentChanged(decimal value)
        {
            // Optional: Clamp between 0 and 100
            if (value < 0) { DiscountPercent = 0; return; }
            if (value > 100) { DiscountPercent = 100; return; }
            OnPropertyChanged(nameof(TotalPrice));
        }
    }
}
