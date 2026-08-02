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
    public partial class SalesViewModel : ObservableObject
    {
        private readonly ISalesService _salesService;
        private readonly ICustomerService _customerService;
        private readonly SupabaseService _supabaseService;

        public QuickAddClientViewModel QuickAddClientVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        [ObservableProperty]
        private ObservableCollection<Profile> _customers = new();

        public System.ComponentModel.ICollectionView CustomersView { get; private set; }

        [ObservableProperty]
        private bool _isCustomerDropdownOpen;

        private string _customerSearchText = string.Empty;
        public string CustomerSearchText
        {
            get => _customerSearchText;
            set
            {
                if (SetProperty(ref _customerSearchText, value))
                {
                    CustomersView?.Refresh();
                    if (!string.IsNullOrWhiteSpace(value) && SelectedCustomer != null && value != SelectedCustomer.Name)
                    {
                        SelectedCustomer = null;
                        IsCustomerDropdownOpen = true;
                    }
                    else if (!string.IsNullOrWhiteSpace(value) && SelectedCustomer == null)
                    {
                        IsCustomerDropdownOpen = true;
                    }
                }
            }
        }

        [ObservableProperty]
        private Profile _selectedCustomer;

        [ObservableProperty]
        private decimal _customerCurrentDebt;

        [ObservableProperty]
        private decimal _expectedDebtAfterSale;

        partial void OnSelectedCustomerChanged(Profile value)
        {
            if (value != null)
            {
                CustomerCurrentDebt = value.TotalDebt ?? 0m;
            }
            else
            {
                CustomerCurrentDebt = 0m;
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

        // Represents the items in the current sale cart
        [ObservableProperty]
        private ObservableCollection<SaleCartItem> _cartItems = new();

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
        private string _saleNotes = string.Empty;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        private string _successMessage = string.Empty;

        public ObservableCollection<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement Bancaire"
        };

        public SalesViewModel(
            ISalesService salesService,
            ICustomerService customerService,
            SupabaseService supabaseService,
            QuickAddClientViewModel quickAddClientVM,
            QuickAddProductViewModel quickAddProductVM)
        {
            _salesService = salesService;
            _customerService = customerService;
            _supabaseService = supabaseService;
            
            QuickAddClientVM = quickAddClientVM;
            QuickAddClientVM.OnClientAdded = (newClient) =>
            {
                Customers.Add(newClient);
                SelectedCustomer = newClient;
                CustomerSearchText = newClient.Name;
                IsCustomerDropdownOpen = false;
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
                // Load Customers
                var customers = await _customerService.GetCustomersAsync("");
                Customers = new ObservableCollection<Profile>(customers);
                
                CustomersView = System.Windows.Data.CollectionViewSource.GetDefaultView(Customers);
                CustomersView.Filter = (obj) =>
                {
                    if (obj is Profile p)
                    {
                        if (string.IsNullOrWhiteSpace(CustomerSearchText)) return true;
                        return p.Name != null && p.Name.ToLower().Contains(CustomerSearchText.ToLower());
                    }
                    return false;
                };
                OnPropertyChanged(nameof(CustomersView));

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
                existingItem.Quantity++; // Triggers OnQuantityChanged and UpdateDynamicPricing inside SaleCartItem
                UpdateTotals();
                return;
            }

            var newItem = new SaleCartItem(SelectedProduct);
            newItem.PropertyChanged += (s, e) => 
            {
                if (e.PropertyName == nameof(SaleCartItem.Quantity) || 
                    e.PropertyName == nameof(SaleCartItem.UnitPrice) ||
                    e.PropertyName == nameof(SaleCartItem.DiscountPercent))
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
        private void RemoveItemFromCart(SaleCartItem item)
        {
            if (item != null && CartItems.Contains(item))
            {
                CartItems.Remove(item);
                UpdateTotals();
            }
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
            UpdateTotals();
        }

        private void UpdateTotals()
        {
            SubtotalAmount = CartItems.Sum(i => i.TotalPrice);
            TotalAmount = Math.Max(0, SubtotalAmount - DiscountAmount);
            RemainingDebt = CustomerCurrentDebt + TotalAmount;
            ExpectedDebtAfterSale = RemainingDebt - AmountPaid;
        }

        [RelayCommand]
        private async Task SaveSaleAsync()
        {
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            if (SelectedCustomer == null)
            {
                ErrorMessage = "Veuillez sélectionner un client.";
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
                ErrorMessage = "Le prix unitaire ne peut pas être négatif.";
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

                await _salesService.CreateSaleAsync(
                    SelectedCustomer,
                    TotalAmount,
                    AmountPaid,
                    PaymentMethod,
                    transactionItems,
                    SaleNotes,
                    DiscountAmount
                );

                SuccessMessage = "La vente a été enregistrée avec succès et le stock a été mis à jour.";
                ResetCart();
                _ = LoadDataAsync(); // Refresh the internal products list for the next sale
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement de la vente: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void ResetCart()
        {
            SelectedCustomer = null;
            CustomerSearchText = string.Empty;
            CartItems.Clear();
            AmountPaid = 0;
            DiscountAmount = 0;
            SaleNotes = string.Empty;
            PaymentMethod = "Espèces";
            UpdateTotals();
        }
    }

    // Helper class for UI binding in the DataGrid with Dual Pricing Logic
    public partial class SaleCartItem : ObservableObject
    {
        public Guid ProductId { get; set; }
        public string ProductName { get; set; }
        public string Brand { get; set; }
        public string Reference { get; set; }
        public string PurchaseDisplayName { get; set; }

        // Pricing Rules
        public int PiecesPerCarton { get; set; }
        public decimal PricePerCarton { get; set; } // Wholesale price
        public decimal PricePerUnit { get; set; }   // Retail price

        [ObservableProperty]
        private int _quantity = 1;

        [ObservableProperty]
        private decimal _unitPrice;

        [ObservableProperty]
        private decimal _discountPercent;

        public decimal TotalPrice => Quantity * UnitPrice * (1 - (DiscountPercent / 100m));

        public SaleCartItem(Product product)
        {
            ProductId = product.Id;
            ProductName = product.Name;
            Brand = product.Brand;
            Reference = product.Reference;
            PurchaseDisplayName = product.PurchaseDisplayName;
            
            // Capture pricing rules from the product
            PiecesPerCarton = product.PiecesPerCarton ?? 0;
            PricePerCarton = product.PricePerCarton ?? 0m;
            PricePerUnit = product.PricePerUnit ?? 0m;

            // Trigger initial pricing calculation
            UpdateDynamicPricing();
        }

        partial void OnQuantityChanged(int value)
        {
            // Re-evaluate pricing logic whenever quantity changes
            UpdateDynamicPricing();
            OnPropertyChanged(nameof(TotalPrice));
        }

        partial void OnUnitPriceChanged(decimal value)
        {
            OnPropertyChanged(nameof(TotalPrice));
        }

        partial void OnDiscountPercentChanged(decimal value)
        {
            // Clamp between 0 and 100
            if (value < 0) { DiscountPercent = 0; return; }
            if (value > 100) { DiscountPercent = 100; return; }
            OnPropertyChanged(nameof(TotalPrice));
        }

        /// <summary>
        /// Applies the exact Flutter dual pricing logic:
        /// If quantity is greater than or equal to PiecesPerCarton, apply Wholesale price (PricePerCarton).
        /// Otherwise, apply Retail price (PricePerUnit).
        /// </summary>
        private void UpdateDynamicPricing()
        {
            if (PiecesPerCarton > 0 && Quantity >= PiecesPerCarton)
            {
                UnitPrice = PricePerCarton;
            }
            else
            {
                UnitPrice = PricePerUnit;
            }
        }
    }
}
