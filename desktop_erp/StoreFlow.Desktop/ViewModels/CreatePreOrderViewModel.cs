using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Data;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CreatePreOrderViewModel : ObservableObject
    {
        public event EventHandler CloseRequested;

        private bool _isEditMode;
        private PreOrder? _editingPreOrder;

        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;

        public QuickAddClientViewModel QuickAddClientVM { get; }
        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        [ObservableProperty]
        private string _preOrderType; // "devis" or "bon_commande"

        [ObservableProperty]
        private Profile _party; // The customer or supplier

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        public bool IsDevis => PreOrderType == "devis";

        // Customers Search
        [ObservableProperty]
        private ObservableCollection<Profile> _customers = new();

        [ObservableProperty]
        private System.ComponentModel.ICollectionView _customersView;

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
                        Party = null;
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

        partial void OnSelectedCustomerChanged(Profile value)
        {
            if (value != null)
            {
                CustomerSearchText = value.Name;
                IsCustomerDropdownOpen = false;
                Party = value;
            }
        }

        // Products Search
        [ObservableProperty]
        private ObservableCollection<Product> _products = new();

        [ObservableProperty]
        private System.ComponentModel.ICollectionView _productsView;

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
                    
                    if (!string.IsNullOrWhiteSpace(value) && SelectedProduct != null && value != SelectedProduct.PurchaseDisplayName)
                    {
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

        partial void OnSelectedProductChanged(Product value)
        {
            if (value != null)
            {
                ProductSearchText = value.PurchaseDisplayName;
                IsProductDropdownOpen = false;
                AddToCart();
                // Clear selection so user can search again
                SelectedProduct = null;
                ProductSearchText = string.Empty;
            }
        }

        [RelayCommand]
        private void AddProductFromSearch()
        {
            if (SelectedProduct != null)
            {
                return;
            }

            if (ProductsView != null)
            {
                var first = ProductsView.Cast<Product>().FirstOrDefault();
                if (first != null)
                {
                    SelectedProduct = first;
                }
            }
        }

        // Cart
        [ObservableProperty]
        private ObservableCollection<PreOrderCartItem> _cartItems = new();

        [ObservableProperty]
        private decimal _subtotalAmount;

        [ObservableProperty]
        private decimal _discountAmount;

        [ObservableProperty]
        private decimal _totalAmount;

        [ObservableProperty]
        private DateTime? _validUntil = DateTime.Today.AddDays(30);

        [ObservableProperty]
        private string _notes = string.Empty;

        public CreatePreOrderViewModel(
            IPreOrderService preOrderService, 
            SupabaseService supabaseService,
            QuickAddClientViewModel quickAddClientVM,
            QuickAddSupplierViewModel quickAddSupplierVM,
            QuickAddProductViewModel quickAddProductVM)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            
            QuickAddClientVM = quickAddClientVM;
            QuickAddClientVM.OnClientAdded = (newClient) =>
            {
                if (IsDevis)
                {
                    Customers.Add(newClient);
                    SelectedCustomer = newClient;
                    CustomerSearchText = newClient.Name;
                    IsCustomerDropdownOpen = false;
                }
            };

            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = (newSupplier) =>
            {
                if (!IsDevis)
                {
                    Customers.Add(newSupplier); // In this VM, 'Customers' list is actually used for both parties.
                    SelectedCustomer = newSupplier;
                    CustomerSearchText = newSupplier.Name;
                    IsCustomerDropdownOpen = false;
                }
            };

            QuickAddProductVM = quickAddProductVM;
            QuickAddProductVM.OnProductAdded = (newProduct) =>
            {
                Products.Add(newProduct);
                SelectedProduct = newProduct;
                ProductSearchText = newProduct.Name;
                IsProductDropdownOpen = false;
                // SelectedProduct setter calls AddToCart() automatically
            };
        }

        public async Task InitializeAsync(string type, Profile party)
        {
            _isEditMode = false;
            _editingPreOrder = null;
            
            PreOrderType = type;
            OnPropertyChanged(nameof(IsDevis));
            Party = party;
            if (IsDevis && party != null)
            {
                SelectedCustomer = party;
            }
            CartItems.Clear();
            DiscountAmount = 0;
            Notes = string.Empty;
            ValidUntil = DateTime.Today.AddDays(30);
            UpdateTotals();

            await LoadProductsAsync();
            await LoadPartiesAsync();
        }

        public async Task InitializeForEditAsync(PreOrder order, Profile party)
        {
            _isEditMode = true;
            _editingPreOrder = order;

            PreOrderType = order.Type ?? "devis";
            OnPropertyChanged(nameof(IsDevis));
            Party = party;
            if (IsDevis && party != null)
            {
                SelectedCustomer = party;
            }
            
            DiscountAmount = order.Discount;
            Notes = order.Notes ?? string.Empty;
            ValidUntil = order.ValidUntil;
            
            await LoadProductsAsync();
            await LoadPartiesAsync();

            // Load existing items
            var existingItems = await _preOrderService.GetPreOrderItemsAsync(order.Id!);
            CartItems.Clear();
            foreach(var item in existingItems)
            {
                var cartItem = new PreOrderCartItem(item);
                cartItem.PropertyChanged += (s, e) =>
                {
                    if (e.PropertyName == nameof(PreOrderCartItem.Quantity) || 
                        e.PropertyName == nameof(PreOrderCartItem.UnitPrice) ||
                        e.PropertyName == nameof(PreOrderCartItem.DiscountPercent))
                    {
                        UpdateTotals();
                    }
                };
                CartItems.Add(cartItem);
            }
            UpdateTotals();
        }

        private async Task LoadPartiesAsync()
        {
            try
            {
                var role = IsDevis ? "customer" : "supplier";
                var response = await _supabaseService.Client.From<Profile>().Where(p => p.Role == role).Get();
                Customers = new ObservableCollection<Profile>(response.Models);
                
                CustomersView = CollectionViewSource.GetDefaultView(Customers);
                CustomersView.Filter = FilterCustomers;
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des clients: {ex.Message}";
            }
        }

        private bool FilterCustomers(object obj)
        {
            if (obj is not Profile customer) return false;
            if (string.IsNullOrWhiteSpace(CustomerSearchText)) return true;

            var search = CustomerSearchText.ToLower();
            return (customer.Name?.ToLower().Contains(search) == true) ||
                   (customer.Phone?.ToLower().Contains(search) == true);
        }

        private async Task LoadProductsAsync()
        {
            try
            {
                var response = await _supabaseService.Client.From<Product>().Get();
                Products = new ObservableCollection<Product>(response.Models);
                
                ProductsView = CollectionViewSource.GetDefaultView(Products);
                ProductsView.Filter = FilterProducts;
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des produits: {ex.Message}";
            }
        }

        private bool FilterProducts(object obj)
        {
            if (obj is not Product product) return false;
            if (string.IsNullOrWhiteSpace(ProductSearchText)) return true;

            var search = ProductSearchText.ToLower();
            return (product.Name?.ToLower().Contains(search) == true) ||
                   (product.Reference?.ToLower().Contains(search) == true) ||
                   (product.Barcode?.ToLower().Contains(search) == true);
        }

        private void AddToCart()
        {
            if (SelectedProduct == null) return;

            var existingItem = CartItems.FirstOrDefault(i => i.ProductId == SelectedProduct.Id.ToString());

            if (existingItem != null)
            {
                existingItem.Quantity++;
            }
            else
            {
                var newItem = new PreOrderCartItem(SelectedProduct, PreOrderType);
                newItem.PropertyChanged += (s, e) =>
                {
                    if (e.PropertyName == nameof(PreOrderCartItem.Quantity) || 
                        e.PropertyName == nameof(PreOrderCartItem.UnitPrice) ||
                        e.PropertyName == nameof(PreOrderCartItem.DiscountPercent))
                    {
                        UpdateTotals();
                    }
                };
                CartItems.Add(newItem);
            }
            UpdateTotals();
        }

        [RelayCommand]
        private void RemoveItemFromCart(PreOrderCartItem item)
        {
            if (item != null && CartItems.Contains(item))
            {
                CartItems.Remove(item);
                UpdateTotals();
            }
        }

        partial void OnDiscountAmountChanged(decimal value)
        {
            UpdateTotals();
        }

        private void UpdateTotals()
        {
            SubtotalAmount = CartItems.Sum(i => i.TotalPrice);
            TotalAmount = Math.Max(0, SubtotalAmount - DiscountAmount);
        }

        [RelayCommand]
        private async Task SavePreOrderAsync()
        {
            if (Party == null)
            {
                ErrorMessage = "Veuillez sélectionner un client ou un fournisseur.";
                return;
            }

            if (!CartItems.Any())
            {
                ErrorMessage = "Veuillez ajouter au moins un produit.";
                return;
            }

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var items = CartItems.Select(ci => new PreOrderItem
                {
                    ProductId = ci.ProductId,
                    ProductName = ci.ProductName,
                    ProductBrand = ci.Brand,
                    ProductReference = ci.Reference,
                    Quantity = ci.Quantity,
                    UnitPrice = ci.UnitPrice,
                    DiscountPercent = ci.DiscountPercent,
                    TotalPrice = ci.TotalPrice
                }).ToList();

                if (_isEditMode && _editingPreOrder != null)
                {
                    _editingPreOrder.TotalAmount = TotalAmount;
                    _editingPreOrder.Discount = DiscountAmount;
                    _editingPreOrder.Notes = Notes;
                    _editingPreOrder.ValidUntil = ValidUntil;
                    
                    await _preOrderService.UpdatePreOrderAsync(_editingPreOrder, items);
                }
                else
                {
                    var preOrder = new PreOrder
                    {
                        Type = string.IsNullOrWhiteSpace(PreOrderType) ? "devis" : PreOrderType,
                        PartyId = Party.Id,
                        PartyType = (string.IsNullOrWhiteSpace(PreOrderType) ? "devis" : PreOrderType) == "devis" ? "customer" : "supplier",
                        Status = "Brouillon",
                        TotalAmount = TotalAmount,
                        Discount = DiscountAmount,
                        Notes = Notes,
                        ValidUntil = ValidUntil,
                        CreatedAt = DateTime.UtcNow,
                        CreatedBy = _supabaseService.Client.Auth.CurrentUser?.Id
                    };

                    await _preOrderService.CreatePreOrderAsync(preOrder, items);
                }

                CloseRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la sauvegarde: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void Cancel()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }
    }

    public partial class PreOrderCartItem : ObservableObject
    {
        public string ProductId { get; }
        public string ProductName { get; }
        public string Brand { get; }
        public string Reference { get; }

        [ObservableProperty]
        private decimal _quantity = 1;

        [ObservableProperty]
        private decimal _unitPrice;

        [ObservableProperty]
        private decimal _discountPercent;

        [ObservableProperty]
        private decimal _totalPrice;

        public PreOrderCartItem(Product product, string preOrderType)
        {
            ProductId = product.Id.ToString();
            ProductName = product.Name ?? string.Empty;
            Brand = product.Brand ?? string.Empty;
            Reference = product.Reference ?? string.Empty;
            
            if (preOrderType == "devis")
            {
                UnitPrice = product.PricePerUnit ?? 0;
            }
            else
            {
                UnitPrice = product.BuyingPrice ?? 0;
            }
            UpdateTotal();
        }

        public PreOrderCartItem(PreOrderItem existingItem)
        {
            ProductId = existingItem.ProductId ?? string.Empty;
            ProductName = existingItem.ProductName ?? string.Empty;
            Brand = existingItem.ProductBrand ?? string.Empty;
            Reference = existingItem.ProductReference ?? string.Empty;
            Quantity = existingItem.Quantity;
            UnitPrice = existingItem.UnitPrice;
            DiscountPercent = existingItem.DiscountPercent;
            UpdateTotal();
        }

        partial void OnQuantityChanged(decimal value) => UpdateTotal();
        partial void OnUnitPriceChanged(decimal value) => UpdateTotal();
        partial void OnDiscountPercentChanged(decimal value) => UpdateTotal();

        private void UpdateTotal()
        {
            var gross = Quantity * UnitPrice;
            TotalPrice = gross - (gross * (DiscountPercent / 100m));
        }
    }
}
