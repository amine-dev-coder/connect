using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class SalesViewModel : ObservableObject, IDisposable
    {
        private readonly ISalesService _salesService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly SupabaseService _supabaseService;
        private readonly ICatalogLookupCache _catalogCache;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanCreateCustomer => _supabaseService.HasPermission(DriverPermissionKeys.CustomersManage);
        public bool CanEditCustomDiscountOrPrice => _supabaseService.HasPermission(DriverPermissionKeys.SalesCustomDiscount);
        public bool CanViewBuyingPrice => _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

        private CancellationTokenSource? _loadCts;
        private int _disposed;
        private bool _isInitialized;
        private bool _suppressTierRecalc;
        private bool _suppressCustomerTextChange;
        private bool _suppressProductTextChange;

        private List<Profile> _allCustomers = new();
        private List<Product> _allProducts = new();

        public QuickAddClientViewModel QuickAddClientVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        public SalesViewModel(
            ISalesService salesService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService,
            SupabaseService supabaseService,
            ICatalogLookupCache catalogCache,
            QuickAddClientViewModel quickAddClientVM,
            QuickAddProductViewModel quickAddProductVM)
        {
            _salesService = salesService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;
            _supabaseService = supabaseService;
            _catalogCache = catalogCache;

            QuickAddClientVM = quickAddClientVM;
            QuickAddClientVM.OnClientAdded = (newClient) =>
            {
                _allCustomers.Insert(0, newClient);
                _catalogCache.UpsertParty(newClient);
                SelectCustomer(newClient);
            };

            QuickAddProductVM = quickAddProductVM;
            QuickAddProductVM.OnProductAdded = (newProduct) =>
            {
                ProductService.ApplyComputedUiFields(newProduct);
                _allProducts.Insert(0, newProduct);
                _catalogCache.UpsertProduct(newProduct);
                AddProductInstanceToCart(newProduct);
            };
        }

        [ObservableProperty] private ObservableCollection<Profile> _filteredCustomers = new();
        [ObservableProperty] private ObservableCollection<Product> _filteredProducts = new();
        public ObservableCollection<ExpenseRegisterOptionDto> OpenRegisters { get; } = new();
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedRegister;

        public ObservableCollection<string> PricingModes { get; } = new()
        {
            "Auto (Colisage)",
            "Tarif Détail",
            "Tarif Gros"
        };

        [ObservableProperty] private string _selectedPricingMode = "Auto (Colisage)";

        public ObservableCollection<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement Bancaire"
        };

        [ObservableProperty] private string _paymentMethod = "Espèces";

        [ObservableProperty] private bool _isCustomerDropdownOpen;
        [ObservableProperty] private string _customerSearchText = string.Empty;
        [ObservableProperty] private Profile? _selectedCustomer;
        [ObservableProperty] private decimal _customerCurrentDebt;

        [ObservableProperty] private string _barcodeScanText = string.Empty;

        [ObservableProperty] private bool _isProductDropdownOpen;
        [ObservableProperty] private string _productSearchText = string.Empty;
        [ObservableProperty] private Product? _selectedProduct;
        [ObservableProperty] private ObservableCollection<SaleCartItem> _cartItems = new();

        // Financial summary
        [ObservableProperty] private decimal _subtotalAmount;
        [ObservableProperty] private decimal _discountAmount;
        [ObservableProperty] private string _discountText = "0";
        [ObservableProperty] private decimal _totalAmount;
        [ObservableProperty] private decimal _amountPaid;
        [ObservableProperty] private string _amountPaidText = "0";
        [ObservableProperty] private decimal _invoiceRemainingAmount;
        [ObservableProperty] private decimal _expectedDebtAfterSale;
        [ObservableProperty] private decimal _estimatedFifoCost;
        [ObservableProperty] private decimal _estimatedMargin;
        [ObservableProperty] private decimal _estimatedMarginPercent;

        [ObservableProperty] private string _saleNotes = string.Empty;
        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(CustomerEmptyMessage))]
        [NotifyPropertyChangedFor(nameof(ProductEmptyMessage))]
        private bool _isLoading;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _successMessage = string.Empty;
        [ObservableProperty] private string _scanFeedback = string.Empty;

        // Post-sale actions
        [ObservableProperty] private PosSaleResult? _lastSavedSale;
        [ObservableProperty] private string _lastSavedCustomerName = string.Empty;

        public bool HasSelectedCustomer => SelectedCustomer != null;
        public bool HasCustomerSearchText => !string.IsNullOrWhiteSpace(CustomerSearchText);
        public bool HasProductSearchText => !string.IsNullOrWhiteSpace(ProductSearchText);
        public bool HasNoMatchingCustomers => FilteredCustomers.Count == 0;
        public bool HasNoMatchingProducts => FilteredProducts.Count == 0;
        public string CustomerEmptyMessage => IsLoading
            ? "Chargement des clients..."
            : (_allCustomers.Count == 0 ? "Aucun client chargé." : "Aucun client correspondant.");
        public string ProductEmptyMessage => IsLoading
            ? "Chargement des produits..."
            : (_allProducts.Count == 0 ? "Aucun produit chargé." : "Aucun produit correspondant.");
        public bool IsCartEmpty => CartItems.Count == 0;
        public bool HasCartStockWarnings => CartItems.Any(i => i.IsStockInsufficient);
        public bool HasNegativeMarginWarning => TotalAmount > 0 && EstimatedMargin < 0;
        public bool IsCashRegisterRequired => string.Equals(PaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);
        public bool HasOpenRegister => OpenRegisters.Count > 0;
        public bool HasLastSavedSale => LastSavedSale != null && LastSavedSale.TransactionId != Guid.Empty;
        public int CartLinesCount => CartItems.Count;
        public int CartUnitsCount => CartItems.Sum(i => i.Quantity);

        public string CartSummaryBadgeText => $"{CartLinesCount} article(s) • {CartUnitsCount} unité(s)";

        public string CustomerMetaLine => SelectedCustomer == null
            ? "Sélectionnez un client pour démarrer la vente"
            : string.Join("  •  ", new[]
            {
                string.IsNullOrWhiteSpace(SelectedCustomer.Phone) ? null : $"Tél: {SelectedCustomer.Phone}",
                string.IsNullOrWhiteSpace(SelectedCustomer.WilayaName) ? null : SelectedCustomer.WilayaName,
                string.IsNullOrWhiteSpace(SelectedCustomer.Address) ? null : SelectedCustomer.Address
            }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public string MarginColor => HasNegativeMarginWarning ? "#DC2626" : "#059669";
        public string MarginBannerText => $"Coût FIFO est. : {EstimatedFifoCost:N2} DA  •  Marge nette est. : {(EstimatedMargin >= 0 ? "+" : "")}{EstimatedMargin:N2} DA ({EstimatedMarginPercent:N1} %)";

        public async Task InitializeAsync()
        {
            if (_isInitialized && (_allCustomers.Count > 0 || _allProducts.Count > 0)) return;
            _isInitialized = true;
            await LoadDataAsync();
        }

        partial void OnCustomerSearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasCustomerSearchText));
            if (_suppressCustomerTextChange) return;

            if (SelectedCustomer != null && !string.Equals(value, SelectedCustomer.Name, StringComparison.Ordinal))
            {
                SelectedCustomer = null;
            }

            RefreshFilteredCustomers();
            IsCustomerDropdownOpen = true;
        }

        partial void OnProductSearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasProductSearchText));
            if (_suppressProductTextChange) return;

            RefreshFilteredProducts();
            IsProductDropdownOpen = true;
        }

        partial void OnSelectedCustomerChanged(Profile? value)
        {
            CustomerCurrentDebt = value?.TotalDebt ?? 0m;
            OnPropertyChanged(nameof(HasSelectedCustomer));
            OnPropertyChanged(nameof(CustomerMetaLine));
            UpdateTotals();
        }

        partial void OnPaymentMethodChanged(string value)
        {
            OnPropertyChanged(nameof(IsCashRegisterRequired));
        }

        partial void OnSelectedPricingModeChanged(string value)
        {
            if (_suppressTierRecalc) return;
            foreach (var item in CartItems)
            {
                item.ApplyPricingMode(value, forceOverrideCustom: false);
            }
            UpdateTotals();
        }

        partial void OnDiscountTextChanged(string value)
        {
            if (!CanEditCustomDiscountOrPrice)
            {
                if (DiscountAmount != 0m || value != "0")
                {
                    DiscountAmount = 0m;
                    DiscountText = "0";
                }
                UpdateTotals();
                return;
            }

            if (TryParseDecimal(value, out var parsed))
            {
                if (parsed < 0) parsed = 0m;
                if (SubtotalAmount > 0 && parsed > SubtotalAmount) parsed = SubtotalAmount;
                DiscountAmount = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                DiscountAmount = 0m;
            }
            UpdateTotals();
        }

        partial void OnAmountPaidTextChanged(string value)
        {
            if (TryParseDecimal(value, out var parsed))
            {
                if (parsed < 0) parsed = 0m;
                AmountPaid = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                AmountPaid = 0m;
            }
            UpdateTotals();
        }

        private void RefreshFilteredCustomers()
        {
            var q = CustomerSearchText?.Trim();
            IEnumerable<Profile> query = _allCustomers;

            if (!string.IsNullOrWhiteSpace(q))
            {
                var terms = q.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                query = query.Where(p => terms.All(t =>
                    (p.Name != null && p.Name.Contains(t, StringComparison.OrdinalIgnoreCase)) ||
                    (p.Phone != null && p.Phone.Contains(t, StringComparison.OrdinalIgnoreCase)) ||
                    (p.WilayaName != null && p.WilayaName.Contains(t, StringComparison.OrdinalIgnoreCase))));
            }

            FilteredCustomers = new ObservableCollection<Profile>(query.Take(40));
            OnPropertyChanged(nameof(HasNoMatchingCustomers));
            OnPropertyChanged(nameof(CustomerEmptyMessage));
        }

        private void RefreshFilteredProducts()
        {
            var q = ProductSearchText?.Trim().ToLowerInvariant();
            IEnumerable<Product> query = _allProducts;

            if (!string.IsNullOrWhiteSpace(q))
            {
                var terms = q.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                query = query.Where(p => p.SearchString != null && terms.All(t => p.SearchString.Contains(t)));
            }

            FilteredProducts = new ObservableCollection<Product>(query.Take(40));
            OnPropertyChanged(nameof(HasNoMatchingProducts));
            OnPropertyChanged(nameof(ProductEmptyMessage));
        }

        [RelayCommand]
        private void ToggleCustomerDropdown()
        {
            RefreshFilteredCustomers();
            IsCustomerDropdownOpen = !IsCustomerDropdownOpen;
        }

        [RelayCommand]
        private void ClearCustomerSelection()
        {
            _suppressCustomerTextChange = true;
            try
            {
                SelectedCustomer = null;
                CustomerSearchText = string.Empty;
            }
            finally
            {
                _suppressCustomerTextChange = false;
            }
            RefreshFilteredCustomers();
            IsCustomerDropdownOpen = false;
        }

        public void SelectCustomer(Profile? customer)
        {
            if (customer == null) return;
            _suppressCustomerTextChange = true;
            try
            {
                SelectedCustomer = customer;
                CustomerSearchText = customer.Name ?? string.Empty;
                IsCustomerDropdownOpen = false;
            }
            finally
            {
                _suppressCustomerTextChange = false;
            }
        }

        public void SelectFirstMatchingCustomer()
        {
            if (SelectedCustomer != null)
            {
                IsCustomerDropdownOpen = false;
                return;
            }

            RefreshFilteredCustomers();
            var first = FilteredCustomers.FirstOrDefault();
            if (first != null)
                SelectCustomer(first);
        }

        [RelayCommand]
        private void ToggleProductDropdown()
        {
            RefreshFilteredProducts();
            IsProductDropdownOpen = !IsProductDropdownOpen;
        }

        [RelayCommand]
        private void ClearProductSearch()
        {
            _suppressProductTextChange = true;
            try
            {
                SelectedProduct = null;
                ProductSearchText = string.Empty;
            }
            finally
            {
                _suppressProductTextChange = false;
            }
            RefreshFilteredProducts();
            IsProductDropdownOpen = false;
        }

        [RelayCommand]
        public async Task LoadDataAsync()
        {
            var cts = DisposeHelper.ReplaceCts(ref _loadCts);

            IsLoading = true;
            ErrorMessage = string.Empty;

            try
            {
                var prevCustId = SelectedCustomer?.Id;
                var prevRegId = SelectedRegister?.Id;

                List<Profile> customers;
                List<Product> products;
                List<ExpenseRegisterOptionDto> registers;

                if (!_catalogCache.HasParties("customer") || !_catalogCache.HasProducts)
                {
                    var bootstrap = await _salesService.GetPosBootstrapAsync(cts.Token);
                    if (cts.IsCancellationRequested) return;

                    customers = bootstrap.Customers;
                    products = bootstrap.Products;
                    registers = bootstrap.OpenRegisters;
                    _catalogCache.SeedParties("customer", customers);
                    _catalogCache.SeedProducts(products);
                }
                else
                {
                    var custTask = _catalogCache.GetPartiesAsync("customer", deltaRefresh: true, cts.Token);
                    var prodTask = _catalogCache.GetProductsAsync(deltaRefresh: true, cts.Token);
                    var regTask = _catalogCache.GetOpenRegistersAsync(cts.Token);
                    await Task.WhenAll(custTask, prodTask, regTask);
                    if (cts.IsCancellationRequested) return;

                    customers = custTask.Result;
                    products = prodTask.Result;
                    registers = regTask.Result;
                }

                _allCustomers = customers;
                RefreshFilteredCustomers();

                if (!string.IsNullOrWhiteSpace(prevCustId))
                {
                    var refreshedCust = _allCustomers.FirstOrDefault(c => c.Id == prevCustId);
                    if (refreshedCust != null)
                        SelectCustomer(refreshedCust);
                }

                _allProducts = products;
                RefreshFilteredProducts();

                ApplyOpenRegisters(registers, prevRegId);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                    ErrorMessage = $"Erreur lors du chargement du POS : {ex.Message}";
            }
            finally
            {
                if (!cts.IsCancellationRequested)
                    IsLoading = false;
            }
        }

        private void ApplyOpenRegisters(List<ExpenseRegisterOptionDto> registers, Guid? prevRegId)
        {
            OpenRegisters.Clear();
            foreach (var r in registers)
                OpenRegisters.Add(r);

            SelectedRegister = (prevRegId.HasValue ? OpenRegisters.FirstOrDefault(r => r.Id == prevRegId) : null)
                               ?? OpenRegisters.FirstOrDefault(r => string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase))
                               ?? OpenRegisters.FirstOrDefault();

            OnPropertyChanged(nameof(HasOpenRegister));
        }

        [RelayCommand]
        private void ProcessBarcodeScan()
        {
            var code = BarcodeScanText?.Trim();
            if (string.IsNullOrWhiteSpace(code)) return;

            ScanFeedback = string.Empty;

            var exact = _allProducts.FirstOrDefault(p =>
                            !string.IsNullOrWhiteSpace(p.Barcode) &&
                            string.Equals(p.Barcode.Trim(), code, StringComparison.OrdinalIgnoreCase))
                        ?? _allProducts.FirstOrDefault(p =>
                            !string.IsNullOrWhiteSpace(p.Reference) &&
                            string.Equals(p.Reference.Trim(), code, StringComparison.OrdinalIgnoreCase));

            if (exact != null)
            {
                AddProductInstanceToCart(exact);
                BarcodeScanText = string.Empty;
                ScanFeedback = $"✓ Ajouté par scan : {exact.Name}";
                return;
            }

            var partial = _allProducts
                .Where(p => p.SearchString != null && p.SearchString.Contains(code.ToLowerInvariant()))
                .Take(40)
                .ToList();

            if (partial.Count == 1)
            {
                AddProductInstanceToCart(partial[0]);
                BarcodeScanText = string.Empty;
                ScanFeedback = $"✓ Ajouté : {partial[0].Name}";
            }
            else
            {
                ProductSearchText = code;
                RefreshFilteredProducts();
                IsProductDropdownOpen = true;
                ScanFeedback = partial.Count == 0
                    ? $"Aucun produit trouvé pour « {code} »."
                    : $"{partial.Count} correspondance(s) affichée(s).";
            }
        }

        [RelayCommand]
        private void AddProductToCart()
        {
            if (SelectedProduct != null)
            {
                AddProductInstanceToCart(SelectedProduct);
                return;
            }

            var query = ProductSearchText?.Trim();
            if (!string.IsNullOrWhiteSpace(query))
            {
                var exact = _allProducts.FirstOrDefault(p =>
                    (!string.IsNullOrWhiteSpace(p.Barcode) && string.Equals(p.Barcode.Trim(), query, StringComparison.OrdinalIgnoreCase)) ||
                    (!string.IsNullOrWhiteSpace(p.Reference) && string.Equals(p.Reference.Trim(), query, StringComparison.OrdinalIgnoreCase)));

                if (exact != null)
                {
                    AddProductInstanceToCart(exact);
                    return;
                }

                RefreshFilteredProducts();
                var first = FilteredProducts.FirstOrDefault();
                if (first != null)
                {
                    AddProductInstanceToCart(first);
                }
            }
        }

        public void AddProductInstanceToCart(Product product)
        {
            var existing = CartItems.FirstOrDefault(i => i.ProductId == product.Id);
            if (existing != null)
            {
                existing.Quantity++;
                UpdateTotals();
            }
            else
            {
                var newItem = new SaleCartItem(product, SelectedPricingMode);
                newItem.PropertyChanged += OnCartItemPropertyChanged;
                CartItems.Insert(0, newItem);
                UpdateTotals();
            }

            _suppressProductTextChange = true;
            try
            {
                SelectedProduct = null;
                ProductSearchText = string.Empty;
                IsProductDropdownOpen = false;
            }
            finally
            {
                _suppressProductTextChange = false;
            }

            RefreshFilteredProducts();
            OnPropertyChanged(nameof(HasProductSearchText));
            OnPropertyChanged(nameof(IsCartEmpty));
            OnPropertyChanged(nameof(CartLinesCount));
            OnPropertyChanged(nameof(CartUnitsCount));
            OnPropertyChanged(nameof(CartSummaryBadgeText));
            OnPropertyChanged(nameof(HasCartStockWarnings));
        }

        private void OnCartItemPropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName is nameof(SaleCartItem.Quantity)
                or nameof(SaleCartItem.UnitPrice)
                or nameof(SaleCartItem.DiscountPercent)
                or nameof(SaleCartItem.TotalPrice)
                or nameof(SaleCartItem.IsStockInsufficient))
            {
                UpdateTotals();
                OnPropertyChanged(nameof(CartUnitsCount));
                OnPropertyChanged(nameof(CartSummaryBadgeText));
                OnPropertyChanged(nameof(HasCartStockWarnings));
            }
        }

        [RelayCommand]
        private void IncrementQty(SaleCartItem? item)
        {
            if (item == null) return;
            item.Quantity++;
        }

        [RelayCommand]
        private void DecrementQty(SaleCartItem? item)
        {
            if (item == null) return;
            if (item.Quantity > 1)
                item.Quantity--;
            else
                RemoveItemFromCart(item);
        }

        [RelayCommand]
        private void ApplyPricingModeToAll(string? mode)
        {
            var targetMode = string.IsNullOrWhiteSpace(mode) ? SelectedPricingMode : mode;
            _suppressTierRecalc = true;
            SelectedPricingMode = targetMode;
            _suppressTierRecalc = false;

            foreach (var item in CartItems)
                item.ApplyPricingMode(targetMode, forceOverrideCustom: true);

            UpdateTotals();
        }

        [RelayCommand]
        private void RemoveItemFromCart(SaleCartItem? item)
        {
            if (item == null || !CartItems.Contains(item)) return;
            item.PropertyChanged -= OnCartItemPropertyChanged;
            CartItems.Remove(item);
            UpdateTotals();
            OnPropertyChanged(nameof(IsCartEmpty));
            OnPropertyChanged(nameof(CartLinesCount));
            OnPropertyChanged(nameof(CartUnitsCount));
            OnPropertyChanged(nameof(CartSummaryBadgeText));
            OnPropertyChanged(nameof(HasCartStockWarnings));
        }

        [RelayCommand]
        private void PayFullInvoice()
        {
            AmountPaidText = TotalAmount.ToString("0.##", CultureInfo.CurrentCulture);
        }

        [RelayCommand]
        private void SetZeroPayment()
        {
            AmountPaidText = "0";
        }

        private void UpdateTotals()
        {
            SubtotalAmount = Math.Round(CartItems.Sum(i => i.TotalPrice), 2);

            if (DiscountAmount > SubtotalAmount)
            {
                DiscountAmount = SubtotalAmount;
                DiscountText = DiscountAmount.ToString("0.##", CultureInfo.CurrentCulture);
            }

            TotalAmount = Math.Round(Math.Max(0m, SubtotalAmount - DiscountAmount), 2);
            InvoiceRemainingAmount = Math.Round(Math.Max(0m, TotalAmount - AmountPaid), 2);
            ExpectedDebtAfterSale = Math.Round(CustomerCurrentDebt + (TotalAmount - AmountPaid), 2);

            EstimatedFifoCost = Math.Round(CartItems.Sum(i => i.LineFifoCost), 2);
            EstimatedMargin = Math.Round(TotalAmount - EstimatedFifoCost, 2);
            EstimatedMarginPercent = TotalAmount > 0m
                ? Math.Round((EstimatedMargin / TotalAmount) * 100m, 1)
                : 0m;

            OnPropertyChanged(nameof(HasNegativeMarginWarning));
            OnPropertyChanged(nameof(MarginColor));
            OnPropertyChanged(nameof(MarginBannerText));
        }

        [RelayCommand]
        private Task SaveSaleAsync() => SaveSaleInternalAsync(printPdfAfter: false, printThermalAfter: false);

        [RelayCommand]
        private Task SaveAndPrintPdfAsync() => SaveSaleInternalAsync(printPdfAfter: true, printThermalAfter: false);

        [RelayCommand]
        private Task SaveAndPrintThermal80mmAsync() => SaveSaleInternalAsync(printPdfAfter: false, printThermalAfter: true);

        private string? _pendingSaleRequestId;

        private async Task SaveSaleInternalAsync(bool printPdfAfter, bool printThermalAfter = false)
        {
            if (IsLoading) return;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            if (!_supabaseService.HasPermission(DriverPermissionKeys.SalesPos))
            {
                ErrorMessage = "Permission requise : vous n'avez pas l'autorisation d'enregistrer des ventes POS.";
                return;
            }

            if (!CanEditCustomDiscountOrPrice && (DiscountAmount > 0m || CartItems.Any(i => i.DiscountPercent > 0m || i.IsCustomPrice)))
            {
                ErrorMessage = "Permission requise : vous n'avez pas le droit d'appliquer des remises ou des prix personnalisés.";
                return;
            }

            if (SelectedCustomer == null || !Guid.TryParse(SelectedCustomer.Id, out var customerId))
            {
                ErrorMessage = "Veuillez sélectionner un client.";
                return;
            }

            if (!CartItems.Any())
            {
                ErrorMessage = "Le panier est vide. Veuillez ajouter au moins un produit.";
                return;
            }

            if (CartItems.Any(i => i.Quantity <= 0))
            {
                ErrorMessage = "La quantité de chaque produit doit être supérieure à 0.";
                return;
            }

            if (CartItems.Any(i => i.UnitPrice < 0 || i.DiscountPercent < 0 || i.DiscountPercent > 100))
            {
                ErrorMessage = "Vérifiez les prix unitaires et remises (%) dans le panier.";
                return;
            }

            if (AmountPaid < 0)
            {
                ErrorMessage = "Le montant payé ne peut pas être négatif.";
                return;
            }

            decimal totalPossibleDue = Math.Round(CustomerCurrentDebt + TotalAmount, 2);
            if (AmountPaid > totalPossibleDue)
            {
                ErrorMessage = $"Le montant payé ({AmountPaid:N2} DA) dépasse le total dû ({totalPossibleDue:N2} DA).";
                return;
            }

            if (IsCashRegisterRequired && AmountPaid > 0 && (SelectedRegister == null || !SelectedRegister.Id.HasValue))
            {
                ErrorMessage = IsAdmin
                    ? "Aucune caisse ouverte disponible pour encaisser les espèces."
                    : "Aucune caisse ouverte à votre nom. Ouvrez votre caisse depuis « Mon Espace » ou « Ma Caisse » avant d'encaisser en espèces.";
                return;
            }

            var overSold = CartItems.Where(i => i.IsStockInsufficient).ToList();
            if (overSold.Count > 0)
            {
                var lines = string.Join("\n", overSold.Take(6).Select(i =>
                    $"• {i.ProductName} : demandé {i.Quantity} u > stock disponible {i.AvailableStock} u"));
                if (overSold.Count > 6)
                    lines += $"\n... et {overSold.Count - 6} autre(s) article(s)";

                var confirm = MessageBox.Show(
                    $"Stock physique insuffisant pour les articles suivants :\n\n{lines}\n\n" +
                    "Voulez-vous poursuivre la vente quand même (cela créera un déficit FIFO) ?",
                    "Avertissement Stock Insuffisant",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);

                if (confirm != MessageBoxResult.Yes)
                    return;
            }

            IsLoading = true;
            try
            {
                var reqItems = CartItems.Select(ci => new PosSaleLineRequest
                {
                    ProductId = ci.ProductId,
                    Quantity = ci.Quantity,
                    UnitPrice = ci.UnitPrice,
                    DiscountPercent = ci.DiscountPercent
                }).ToList();

                Guid? regId = (IsCashRegisterRequired && AmountPaid > 0) ? SelectedRegister?.Id : null;
                string custName = SelectedCustomer.Name ?? "Client";
                _pendingSaleRequestId ??= Guid.NewGuid().ToString("N");

                var saleRes = await _salesService.ProcessSaleAsync(
                    customerId,
                    reqItems,
                    DiscountAmount,
                    AmountPaid,
                    PaymentMethod,
                    SaleNotes,
                    regId,
                    clientRequestId: _pendingSaleRequestId);

                _pendingSaleRequestId = null;
                LastSavedSale = saleRes;
                LastSavedCustomerName = custName;
                OnPropertyChanged(nameof(HasLastSavedSale));

                string fifoNote = saleRes.ExcessFifoPaid > 0m
                    ? $" (Facture : {saleRes.InvoiceAmountPaid:N2} DA + Excédent FIFO : {saleRes.ExcessFifoPaid:N2} DA)"
                    : string.Empty;

                SuccessMessage = IsAdmin
                    ? $"Vente {saleRes.DocRef} enregistrée pour « {custName} » — Net : {saleRes.TotalAmount:N2} DA | Payé : {saleRes.AmountPaid:N2} DA{fifoNote} | Marge : {saleRes.EstimatedMargin:N2} DA."
                    : $"Vente {saleRes.DocRef} enregistrée pour « {custName} » — Net : {saleRes.TotalAmount:N2} DA | Payé : {saleRes.AmountPaid:N2} DA{fifoNote}.";

                _catalogCache.ApplySalePatch(
                    customerId,
                    saleRes.DebtAfter,
                    reqItems.Select(i => (i.ProductId, i.Quantity)));

                ResetCartCore(clearLastSaved: false);

                // Patch local lookups cleanly & refresh only open register balances (~467B vs 268KB bootstrap)
                _allCustomers = await _catalogCache.GetPartiesAsync("customer", deltaRefresh: false);
                _allProducts = await _catalogCache.GetProductsAsync(deltaRefresh: false);
                RefreshFilteredCustomers();
                RefreshFilteredProducts();
                var freshRegs = await _catalogCache.GetOpenRegistersAsync();
                ApplyOpenRegisters(freshRegs, SelectedRegister?.Id);

                if (printPdfAfter)
                {
                    await PrintLastSalePdfAsync();
                }
                else if (printThermalAfter)
                {
                    await PrintLastSaleThermal80mmAsync();
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement de la vente : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private Task PrintLastSalePdfAsync() => PrintLastSaleCoreAsync(thermal80mm: false);

        [RelayCommand]
        private Task PrintLastSaleThermal80mmAsync() => PrintLastSaleCoreAsync(thermal80mm: true);

        private async Task PrintLastSaleCoreAsync(bool thermal80mm)
        {
            if (LastSavedSale == null || LastSavedSale.TransactionId == Guid.Empty) return;

            try
            {
                IsLoading = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(LastSavedSale.TransactionId.ToString());
                if (fullTx == null)
                {
                    ErrorMessage = "Impossible de récupérer les détails de la facture pour l'impression.";
                    return;
                }

                var items = fullTx.Items ?? new List<TransactionItem>();
                if (thermal80mm)
                    await _pdfGenerationService.GenerateThermalTicket80mmPdfAsync(fullTx, items);
                else
                    await _pdfGenerationService.GenerateTransactionPdfAsync(fullTx, items);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur génération PDF : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenLastSaleDetailsAsync()
        {
            if (LastSavedSale == null || LastSavedSale.TransactionId == Guid.Empty) return;

            try
            {
                IsLoading = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(LastSavedSale.TransactionId.ToString());
                if (fullTx == null) return;

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var win = new TransactionDetailsWindow { DataContext = detailsVm };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += async (_, _) => await LoadDataAsync();

                if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                    win.Owner = Application.Current.MainWindow;

                win.ShowDialog();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur ouverture pièce : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void ResetCart()
        {
            ResetCartCore(clearLastSaved: false);
            SuccessMessage = string.Empty;
            ErrorMessage = string.Empty;
        }

        private void ResetCartCore(bool clearLastSaved)
        {
            foreach (var item in CartItems)
                item.PropertyChanged -= OnCartItemPropertyChanged;

            CartItems.Clear();

            _suppressCustomerTextChange = true;
            _suppressProductTextChange = true;
            try
            {
                SelectedCustomer = null;
                CustomerSearchText = string.Empty;
                IsCustomerDropdownOpen = false;
                SelectedProduct = null;
                ProductSearchText = string.Empty;
                IsProductDropdownOpen = false;
            }
            finally
            {
                _suppressCustomerTextChange = false;
                _suppressProductTextChange = false;
            }

            BarcodeScanText = string.Empty;
            ScanFeedback = string.Empty;
            DiscountAmount = 0m;
            DiscountText = "0";
            AmountPaid = 0m;
            AmountPaidText = "0";
            SaleNotes = string.Empty;
            PaymentMethod = "Espèces";
            _pendingSaleRequestId = null;

            if (clearLastSaved)
            {
                LastSavedSale = null;
                LastSavedCustomerName = string.Empty;
                OnPropertyChanged(nameof(HasLastSavedSale));
            }

            RefreshFilteredCustomers();
            RefreshFilteredProducts();
            UpdateTotals();
            OnPropertyChanged(nameof(HasCustomerSearchText));
            OnPropertyChanged(nameof(HasProductSearchText));
            OnPropertyChanged(nameof(IsCartEmpty));
            OnPropertyChanged(nameof(CartLinesCount));
            OnPropertyChanged(nameof(CartUnitsCount));
            OnPropertyChanged(nameof(CartSummaryBadgeText));
            OnPropertyChanged(nameof(HasCartStockWarnings));
        }

        private static bool TryParseDecimal(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;

            var cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                             .Replace(" ", "")
                             .Replace("\u00A0", "")
                             .Replace(",", ".")
                             .Trim();

            return decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out value);
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            DisposeHelper.CancelAndDispose(ref _loadCts);
            foreach (var item in CartItems)
                item.PropertyChanged -= OnCartItemPropertyChanged;
        }
    }

    public partial class SaleCartItem : ObservableObject
    {
        public Guid ProductId { get; }
        public string ProductName { get; }
        public string? Brand { get; }
        public string? Reference { get; }
        public string? Barcode { get; }
        public string CategoryName { get; }
        public string PurchaseDisplayName { get; }

        public int PiecesPerCarton { get; }
        public decimal PricePerCarton { get; }
        public decimal PricePerUnit { get; }
        public decimal FifoAvgCost { get; }
        public int AvailableStock { get; }

        private string _activePricingMode;

        [ObservableProperty] private int _quantity = 1;
        [ObservableProperty] private decimal _unitPrice;
        [ObservableProperty] private string _unitPriceText = "0";
        [ObservableProperty] private decimal _discountPercent;
        [ObservableProperty] private string _discountPercentText = "0";
        [ObservableProperty] private bool _isCustomPrice;

        private bool _suppressTextSync;

        public decimal TotalPrice => Math.Round(Quantity * UnitPrice * (1m - (Math.Clamp(DiscountPercent, 0m, 100m) / 100m)), 2);
        public decimal LineFifoCost => Math.Round(Quantity * FifoAvgCost, 2);
        public decimal LineMargin => Math.Round(TotalPrice - LineFifoCost, 2);
        public bool IsBelowCost => UnitPrice > 0 && TotalPrice < LineFifoCost;
        public bool IsStockInsufficient => Quantity > AvailableStock;

        public string DisplayMeta => string.Join(" • ", new[]
        {
            string.IsNullOrWhiteSpace(Reference) ? null : $"Réf: {Reference}",
            string.IsNullOrWhiteSpace(Brand) ? null : Brand,
            PiecesPerCarton > 1 ? $"{PiecesPerCarton} p/colis" : null
        }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public string StockBadgeText => IsStockInsufficient
            ? $"{AvailableStock} u (Manque {Quantity - AvailableStock})"
            : $"{AvailableStock} u dispo";

        public string StockBadgeBg => IsStockInsufficient ? "#FEE2E2" : AvailableStock <= 0 ? "#FEF2F2" : "#ECFDF5";
        public string StockBadgeFg => IsStockInsufficient || AvailableStock <= 0 ? "#DC2626" : "#047857";

        public string PricingTierBadge => IsCustomPrice
            ? "Manuel"
            : _activePricingMode == "Tarif Gros" || (PiecesPerCarton > 0 && Quantity >= PiecesPerCarton && PricePerCarton > 0 && _activePricingMode == "Auto (Colisage)")
                ? "Gros"
                : "Détail";

        public string TierBadgeBg => IsCustomPrice ? "#FEF3C7" : PricingTierBadge == "Gros" ? "#EEF2FF" : "#F1F5F9";
        public string TierBadgeFg => IsCustomPrice ? "#B45309" : PricingTierBadge == "Gros" ? "#3730A3" : "#475569";

        public string DisplayMargin => $"{(LineMargin >= 0 ? "+" : "")}{LineMargin:N2} DA";
        public string MarginColor => IsBelowCost ? "#DC2626" : "#059669";

        public SaleCartItem(Product product, string pricingMode)
        {
            ProductId = product.Id;
            ProductName = product.Name ?? "Produit";
            Brand = product.Brand;
            Reference = product.Reference;
            Barcode = product.Barcode;
            CategoryName = product.CategoryName ?? "-";
            PurchaseDisplayName = product.PurchaseDisplayName;

            PiecesPerCarton = product.PiecesPerCarton ?? 1;
            PricePerCarton = product.PricePerCarton ?? 0m;
            PricePerUnit = product.PricePerUnit ?? 0m;
            FifoAvgCost = product.FifoAvgCost > 0m ? product.FifoAvgCost : (product.BuyingPrice ?? 0m);
            AvailableStock = product.StockActuel ?? 0;

            _activePricingMode = string.IsNullOrWhiteSpace(pricingMode) ? "Auto (Colisage)" : pricingMode;
            ApplyPricingMode(_activePricingMode, forceOverrideCustom: true);
        }

        public void ApplyPricingMode(string pricingMode, bool forceOverrideCustom)
        {
            _activePricingMode = string.IsNullOrWhiteSpace(pricingMode) ? "Auto (Colisage)" : pricingMode;

            if (IsCustomPrice && !forceOverrideCustom)
                return;

            if (forceOverrideCustom)
                IsCustomPrice = false;

            decimal computed = _activePricingMode switch
            {
                "Tarif Gros" => PricePerCarton > 0m ? PricePerCarton : PricePerUnit,
                "Tarif Détail" => PricePerUnit,
                _ => (PiecesPerCarton > 0 && Quantity >= PiecesPerCarton && PricePerCarton > 0m)
                        ? PricePerCarton
                        : PricePerUnit
            };

            _suppressTextSync = true;
            try
            {
                UnitPrice = Math.Round(computed, 2);
                UnitPriceText = UnitPrice.ToString("0.##", CultureInfo.CurrentCulture);
            }
            finally
            {
                _suppressTextSync = false;
            }

            NotifyComputedChanged();
        }

        partial void OnQuantityChanged(int value)
        {
            if (value < 1)
            {
                Quantity = 1;
                return;
            }

            if (!IsCustomPrice && _activePricingMode == "Auto (Colisage)")
            {
                ApplyPricingMode(_activePricingMode, forceOverrideCustom: false);
            }
            else
            {
                NotifyComputedChanged();
            }
        }

        partial void OnUnitPriceTextChanged(string value)
        {
            if (_suppressTextSync) return;

            if (TryParseNumber(value, out decimal parsed))
            {
                if (parsed < 0) parsed = 0m;
                parsed = Math.Round(parsed, 2);
                if (parsed != UnitPrice)
                {
                    UnitPrice = parsed;
                    IsCustomPrice = true;
                }
            }
            NotifyComputedChanged();
        }

        partial void OnUnitPriceChanged(decimal value)
        {
            if (!_suppressTextSync)
                NotifyComputedChanged();
        }

        partial void OnDiscountPercentTextChanged(string value)
        {
            if (_suppressTextSync) return;

            if (TryParseNumber(value, out decimal parsed))
            {
                parsed = Math.Round(Math.Clamp(parsed, 0m, 100m), 2);
                DiscountPercent = parsed;
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                DiscountPercent = 0m;
            }
            NotifyComputedChanged();
        }

        partial void OnDiscountPercentChanged(decimal value)
        {
            if (value < 0) { DiscountPercent = 0; return; }
            if (value > 100) { DiscountPercent = 100; return; }
            NotifyComputedChanged();
        }

        private void NotifyComputedChanged()
        {
            OnPropertyChanged(nameof(TotalPrice));
            OnPropertyChanged(nameof(LineFifoCost));
            OnPropertyChanged(nameof(LineMargin));
            OnPropertyChanged(nameof(IsBelowCost));
            OnPropertyChanged(nameof(IsStockInsufficient));
            OnPropertyChanged(nameof(StockBadgeText));
            OnPropertyChanged(nameof(StockBadgeBg));
            OnPropertyChanged(nameof(StockBadgeFg));
            OnPropertyChanged(nameof(PricingTierBadge));
            OnPropertyChanged(nameof(TierBadgeBg));
            OnPropertyChanged(nameof(TierBadgeFg));
            OnPropertyChanged(nameof(DisplayMargin));
            OnPropertyChanged(nameof(MarginColor));
        }

        private static bool TryParseNumber(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            var cleaned = raw.Replace(" ", "").Replace("\u00A0", "").Replace(",", ".").Trim();
            return decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out value);
        }
    }
}
