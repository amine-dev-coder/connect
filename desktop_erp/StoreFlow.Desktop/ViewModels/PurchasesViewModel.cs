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
    public partial class PurchasesViewModel : ObservableObject, IDisposable
    {
        private readonly IPurchaseService _purchaseService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly SupabaseService _supabaseService;
        private readonly ICatalogLookupCache _catalogCache;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanCreateSupplier => _supabaseService.HasPermission(DriverPermissionKeys.SuppliersManage);
        public bool CanViewBuyingPrice => _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

        private CancellationTokenSource? _loadCts;
        private int _disposed;
        private bool _isInitialized;
        private bool _suppressSupplierTextChange;
        private bool _suppressProductTextChange;

        private List<Profile> _allSuppliers = new();
        private List<Product> _allProducts = new();

        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        public PurchasesViewModel(
            IPurchaseService purchaseService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService,
            SupabaseService supabaseService,
            ICatalogLookupCache catalogCache,
            QuickAddSupplierViewModel quickAddSupplierVM,
            QuickAddProductViewModel quickAddProductVM)
        {
            _purchaseService = purchaseService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;
            _supabaseService = supabaseService;
            _catalogCache = catalogCache;

            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = (newSupplier) =>
            {
                if (string.IsNullOrWhiteSpace(newSupplier.WilayaName) && QuickAddSupplierVM.SelectedWilaya != null)
                {
                    newSupplier.WilayaName = QuickAddSupplierVM.SelectedWilaya.WilayaNameLatin;
                }
                _allSuppliers.Insert(0, newSupplier);
                _catalogCache.UpsertParty(newSupplier);
                SelectSupplier(newSupplier);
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

        [ObservableProperty] private ObservableCollection<Profile> _filteredSuppliers = new();
        [ObservableProperty] private ObservableCollection<Product> _filteredProducts = new();
        public ObservableCollection<ExpenseRegisterOptionDto> OpenRegisters { get; } = new();
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedRegister;

        public ObservableCollection<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement Bancaire"
        };

        [ObservableProperty] private string _paymentMethod = "Espèces";

        [ObservableProperty] private bool _isSupplierDropdownOpen;
        [ObservableProperty] private string _supplierSearchText = string.Empty;
        [ObservableProperty] private Profile? _selectedSupplier;
        [ObservableProperty] private decimal _supplierCurrentDebt;

        [ObservableProperty] private string _barcodeScanText = string.Empty;

        [ObservableProperty] private bool _isProductDropdownOpen;
        [ObservableProperty] private string _productSearchText = string.Empty;
        [ObservableProperty] private Product? _selectedProduct;
        [ObservableProperty] private ObservableCollection<PurchaseCartItem> _cartItems = new();

        // Financial Summary
        [ObservableProperty] private decimal _subtotalAmount;
        [ObservableProperty] private decimal _discountAmount;
        [ObservableProperty] private string _discountText = "0";
        [ObservableProperty] private decimal _totalAmount;
        [ObservableProperty] private decimal _amountPaid;
        [ObservableProperty] private string _amountPaidText = "0";
        [ObservableProperty] private decimal _invoiceRemainingAmount;
        [ObservableProperty] private decimal _expectedDebtAfterPurchase;

        [ObservableProperty] private string _purchaseNotes = string.Empty;
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _successMessage = string.Empty;
        [ObservableProperty] private string _scanFeedback = string.Empty;

        // Post-purchase Actions
        [ObservableProperty] private PurchaseTransactionResult? _lastSavedPurchase;
        [ObservableProperty] private string _lastSavedSupplierName = string.Empty;

        // Optional Price & Margin Assistant Modal (for calculating Selling Prices from Net Cost)
        [ObservableProperty] private bool _isPriceEditOpen;
        [ObservableProperty] private PurchaseCartItem? _editingCartItem;
        [ObservableProperty] private decimal _editNetPurchaseCost;
        [ObservableProperty] private string _editRetailPriceText = "0";
        [ObservableProperty] private string _editRetailMarginText = "0";
        [ObservableProperty] private string _editWholesalePriceText = "0";
        [ObservableProperty] private string _editWholesaleMarginText = "0";
        private bool _isUpdatingModalFields;

        public bool HasSelectedSupplier => SelectedSupplier != null;
        public bool HasSupplierSearchText => !string.IsNullOrWhiteSpace(SupplierSearchText);
        public bool HasProductSearchText => !string.IsNullOrWhiteSpace(ProductSearchText);
        public bool IsCartEmpty => CartItems.Count == 0;
        public bool HasZeroCostWarnings => CartItems.Any(i => i.IsZeroCost);
        public bool HasBelowCostWarnings => CartItems.Any(i => i.IsBelowNetCost);
        public bool HasCartWarnings => HasZeroCostWarnings || HasBelowCostWarnings;
        public bool IsCashRegisterRequired => string.Equals(PaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);
        public bool HasOpenRegister => OpenRegisters.Count > 0;
        public bool HasInsufficientCashBalance => IsCashRegisterRequired && AmountPaid > 0 && SelectedRegister != null && AmountPaid > SelectedRegister.CurrentBalance;
        public bool HasLastSavedPurchase => LastSavedPurchase != null && LastSavedPurchase.TransactionId != Guid.Empty;
        public int CartLinesCount => CartItems.Count;
        public int CartUnitsCount => CartItems.Sum(i => i.Quantity);
        public int ModifiedSellingPricesCount => CartItems.Count(i => i.HasSellingPriceChange);

        public string CartSummaryBadgeText => $"{CartLinesCount} article(s) • {CartUnitsCount} unité(s)";

        public string CartWarningBannerText
        {
            get
            {
                int zeroCount = CartItems.Count(i => i.IsZeroCost);
                int belowCount = CartItems.Count(i => i.IsBelowNetCost);
                if (zeroCount > 0 && belowCount > 0)
                    return $"⚠ {zeroCount} prix achat nul (0 DA) • {belowCount} prix vente < coût net";
                if (zeroCount > 0)
                    return $"⚠ {zeroCount} ligne(s) à coût d'achat 0 DA (gratuité / confirmation requise)";
                if (belowCount > 0)
                    return $"⚠ {belowCount} ligne(s) avec prix de vente inférieur au coût net (confirmation requise)";
                return string.Empty;
            }
        }

        public string SupplierMetaLine => SelectedSupplier == null
            ? "Sélectionnez un fournisseur pour démarrer l'achat"
            : string.Join("  •  ", new[]
            {
                string.IsNullOrWhiteSpace(SelectedSupplier.Phone) ? null : $"Tél: {SelectedSupplier.Phone}",
                string.IsNullOrWhiteSpace(SelectedSupplier.WilayaName) ? null : SelectedSupplier.WilayaName,
                string.IsNullOrWhiteSpace(SelectedSupplier.RC) ? null : $"RC: {SelectedSupplier.RC}",
                string.IsNullOrWhiteSpace(SelectedSupplier.NIF) ? null : $"NIF: {SelectedSupplier.NIF}"
            }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public string CashRegisterBalanceHint => SelectedRegister == null
            ? "Aucune caisse ouverte disponible."
            : HasInsufficientCashBalance
                ? $"⚠ Solde insuffisant ({SelectedRegister.CurrentBalance:N2} DA disponibles pour {AmountPaid:N2} DA demandés)."
                : $"Solde disponible : {SelectedRegister.CurrentBalance:N2} DA";

        public async Task InitializeAsync()
        {
            if (_isInitialized) return;
            _isInitialized = true;
            await LoadDataAsync();
        }

        partial void OnSupplierSearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasSupplierSearchText));
            if (_suppressSupplierTextChange) return;

            if (SelectedSupplier != null && !string.Equals(value, SelectedSupplier.Name, StringComparison.Ordinal))
            {
                SelectedSupplier = null;
            }

            RefreshFilteredSuppliers();
            IsSupplierDropdownOpen = true;
        }

        partial void OnProductSearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasProductSearchText));
            if (_suppressProductTextChange) return;

            RefreshFilteredProducts();
            IsProductDropdownOpen = !string.IsNullOrWhiteSpace(value) || IsProductDropdownOpen;
        }

        partial void OnSelectedSupplierChanged(Profile? value)
        {
            SupplierCurrentDebt = value?.TotalDebt ?? 0m;
            OnPropertyChanged(nameof(HasSelectedSupplier));
            OnPropertyChanged(nameof(SupplierMetaLine));
            UpdateTotals();
        }

        partial void OnPaymentMethodChanged(string value)
        {
            OnPropertyChanged(nameof(IsCashRegisterRequired));
            OnPropertyChanged(nameof(HasInsufficientCashBalance));
            OnPropertyChanged(nameof(CashRegisterBalanceHint));
        }

        partial void OnSelectedRegisterChanged(ExpenseRegisterOptionDto? value)
        {
            OnPropertyChanged(nameof(HasInsufficientCashBalance));
            OnPropertyChanged(nameof(CashRegisterBalanceHint));
        }

        partial void OnDiscountTextChanged(string value)
        {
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

        private void RefreshFilteredSuppliers()
        {
            var q = SupplierSearchText?.Trim();
            IEnumerable<Profile> query = _allSuppliers;

            if (!string.IsNullOrWhiteSpace(q))
            {
                query = query.Where(p =>
                    (p.Name != null && p.Name.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.Phone != null && p.Phone.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.WilayaName != null && p.WilayaName.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.RC != null && p.RC.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.NIF != null && p.NIF.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.ContactName != null && p.ContactName.Contains(q, StringComparison.OrdinalIgnoreCase)));
            }

            FilteredSuppliers = new ObservableCollection<Profile>(query.Take(40));
        }

        private void RefreshFilteredProducts()
        {
            var q = ProductSearchText?.Trim().ToLowerInvariant();
            IEnumerable<Product> query = _allProducts;

            if (!string.IsNullOrWhiteSpace(q))
            {
                query = query.Where(p => p.SearchString != null && p.SearchString.Contains(q));
            }

            FilteredProducts = new ObservableCollection<Product>(query.Take(40));
        }

        [RelayCommand]
        private void ToggleSupplierDropdown()
        {
            RefreshFilteredSuppliers();
            IsSupplierDropdownOpen = !IsSupplierDropdownOpen;
        }

        [RelayCommand]
        private void ClearSupplierSelection()
        {
            _suppressSupplierTextChange = true;
            try
            {
                SelectedSupplier = null;
                SupplierSearchText = string.Empty;
            }
            finally
            {
                _suppressSupplierTextChange = false;
            }
            RefreshFilteredSuppliers();
            IsSupplierDropdownOpen = false;
        }

        public void SelectSupplier(Profile? supplier)
        {
            if (supplier == null) return;
            _suppressSupplierTextChange = true;
            try
            {
                SelectedSupplier = supplier;
                SupplierSearchText = supplier.Name ?? string.Empty;
                IsSupplierDropdownOpen = false;
            }
            finally
            {
                _suppressSupplierTextChange = false;
            }
        }

        public void SelectFirstMatchingSupplier()
        {
            if (SelectedSupplier != null)
            {
                IsSupplierDropdownOpen = false;
                return;
            }

            RefreshFilteredSuppliers();
            var first = FilteredSuppliers.FirstOrDefault();
            if (first != null)
                SelectSupplier(first);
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
                var prevSupId = SelectedSupplier?.Id;
                var prevRegId = SelectedRegister?.Id;

                List<Profile> suppliers;
                List<Product> products;
                List<ExpenseRegisterOptionDto> registers;

                if (!_catalogCache.HasParties("supplier") || !_catalogCache.HasProducts)
                {
                    var bootstrap = await _purchaseService.GetPurchaseBootstrapAsync(cts.Token);
                    if (cts.IsCancellationRequested) return;

                    suppliers = bootstrap.Suppliers;
                    products = bootstrap.Products;
                    registers = bootstrap.OpenRegisters;
                    _catalogCache.SeedParties("supplier", suppliers);
                    _catalogCache.SeedProducts(products);
                }
                else
                {
                    var supTask = _catalogCache.GetPartiesAsync("supplier", deltaRefresh: true, cts.Token);
                    var prodTask = _catalogCache.GetProductsAsync(deltaRefresh: true, cts.Token);
                    var regTask = _catalogCache.GetOpenRegistersAsync(cts.Token);
                    await Task.WhenAll(supTask, prodTask, regTask);
                    if (cts.IsCancellationRequested) return;

                    suppliers = supTask.Result;
                    products = prodTask.Result;
                    registers = regTask.Result;
                }

                _allSuppliers = suppliers;
                RefreshFilteredSuppliers();

                if (!string.IsNullOrWhiteSpace(prevSupId))
                {
                    var refreshedSup = _allSuppliers.FirstOrDefault(s => s.Id == prevSupId);
                    if (refreshedSup != null)
                        SelectSupplier(refreshedSup);
                }

                _allProducts = products;
                RefreshFilteredProducts();

                ApplyOpenRegisters(registers, prevRegId);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                    ErrorMessage = $"Erreur lors du chargement des achats : {ex.Message}";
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
            OnPropertyChanged(nameof(HasInsufficientCashBalance));
            OnPropertyChanged(nameof(CashRegisterBalanceHint));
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
                var newItem = new PurchaseCartItem(product);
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
            NotifyCartStateChanged();
        }

        private void OnCartItemPropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName is nameof(PurchaseCartItem.Quantity)
                or nameof(PurchaseCartItem.UnitPrice)
                or nameof(PurchaseCartItem.DiscountPercent)
                or nameof(PurchaseCartItem.TotalPrice)
                or nameof(PurchaseCartItem.RetailPrice)
                or nameof(PurchaseCartItem.WholesalePrice)
                or nameof(PurchaseCartItem.HasSellingPriceChange)
                or nameof(PurchaseCartItem.IsZeroCost)
                or nameof(PurchaseCartItem.IsBelowNetCost))
            {
                UpdateTotals();
                NotifyCartStateChanged();
            }
        }

        private void NotifyCartStateChanged()
        {
            OnPropertyChanged(nameof(HasProductSearchText));
            OnPropertyChanged(nameof(IsCartEmpty));
            OnPropertyChanged(nameof(CartLinesCount));
            OnPropertyChanged(nameof(CartUnitsCount));
            OnPropertyChanged(nameof(CartSummaryBadgeText));
            OnPropertyChanged(nameof(ModifiedSellingPricesCount));
            OnPropertyChanged(nameof(HasZeroCostWarnings));
            OnPropertyChanged(nameof(HasBelowCostWarnings));
            OnPropertyChanged(nameof(HasCartWarnings));
            OnPropertyChanged(nameof(CartWarningBannerText));
        }

        [RelayCommand]
        private void IncrementQty(PurchaseCartItem? item)
        {
            if (item == null) return;
            item.Quantity++;
        }

        [RelayCommand]
        private void DecrementQty(PurchaseCartItem? item)
        {
            if (item == null) return;
            if (item.Quantity > 1)
                item.Quantity--;
            else
                RemoveItemFromCart(item);
        }

        [RelayCommand]
        private void RemoveItemFromCart(PurchaseCartItem? item)
        {
            if (item == null || !CartItems.Contains(item)) return;
            item.PropertyChanged -= OnCartItemPropertyChanged;
            CartItems.Remove(item);
            UpdateTotals();
            NotifyCartStateChanged();
        }

        [RelayCommand]
        private void OpenPriceEdit(PurchaseCartItem? item)
        {
            if (!IsAdmin || item == null) return;
            EditingCartItem = item;
            EditNetPurchaseCost = item.NetUnitCost;

            _isUpdatingModalFields = true;
            try
            {
                EditRetailPriceText = item.RetailPrice.ToString("0.##", CultureInfo.CurrentCulture);
                EditWholesalePriceText = item.WholesalePrice.ToString("0.##", CultureInfo.CurrentCulture);
                SyncModalMarginsFromPrices();
            }
            finally
            {
                _isUpdatingModalFields = false;
            }

            IsPriceEditOpen = true;
        }

        partial void OnEditRetailPriceTextChanged(string value)
        {
            if (_isUpdatingModalFields) return;
            _isUpdatingModalFields = true;
            try
            {
                if (TryParseDecimal(value, out decimal price) && EditNetPurchaseCost > 0m)
                {
                    decimal m = Math.Round(((price - EditNetPurchaseCost) / EditNetPurchaseCost) * 100m, 1);
                    EditRetailMarginText = m.ToString("0.#", CultureInfo.CurrentCulture);
                }
            }
            finally { _isUpdatingModalFields = false; }
        }

        partial void OnEditRetailMarginTextChanged(string value)
        {
            if (_isUpdatingModalFields) return;
            _isUpdatingModalFields = true;
            try
            {
                if (TryParseDecimal(value, out decimal marginPct) && EditNetPurchaseCost > 0m)
                {
                    decimal price = Math.Round(EditNetPurchaseCost * (1m + (marginPct / 100m)), 2);
                    EditRetailPriceText = Math.Max(0m, price).ToString("0.##", CultureInfo.CurrentCulture);
                }
            }
            finally { _isUpdatingModalFields = false; }
        }

        partial void OnEditWholesalePriceTextChanged(string value)
        {
            if (_isUpdatingModalFields) return;
            _isUpdatingModalFields = true;
            try
            {
                if (TryParseDecimal(value, out decimal price) && EditNetPurchaseCost > 0m)
                {
                    decimal m = Math.Round(((price - EditNetPurchaseCost) / EditNetPurchaseCost) * 100m, 1);
                    EditWholesaleMarginText = m.ToString("0.#", CultureInfo.CurrentCulture);
                }
            }
            finally { _isUpdatingModalFields = false; }
        }

        partial void OnEditWholesaleMarginTextChanged(string value)
        {
            if (_isUpdatingModalFields) return;
            _isUpdatingModalFields = true;
            try
            {
                if (TryParseDecimal(value, out decimal marginPct) && EditNetPurchaseCost > 0m)
                {
                    decimal price = Math.Round(EditNetPurchaseCost * (1m + (marginPct / 100m)), 2);
                    EditWholesalePriceText = Math.Max(0m, price).ToString("0.##", CultureInfo.CurrentCulture);
                }
            }
            finally { _isUpdatingModalFields = false; }
        }

        private void SyncModalMarginsFromPrices()
        {
            if (EditNetPurchaseCost > 0m)
            {
                TryParseDecimal(EditRetailPriceText, out decimal retail);
                TryParseDecimal(EditWholesalePriceText, out decimal wholesale);
                EditRetailMarginText = Math.Round(((retail - EditNetPurchaseCost) / EditNetPurchaseCost) * 100m, 1).ToString("0.#", CultureInfo.CurrentCulture);
                EditWholesaleMarginText = Math.Round(((wholesale - EditNetPurchaseCost) / EditNetPurchaseCost) * 100m, 1).ToString("0.#", CultureInfo.CurrentCulture);
            }
            else
            {
                EditRetailMarginText = "0";
                EditWholesaleMarginText = "0";
            }
        }

        [RelayCommand]
        private void SavePriceEdit()
        {
            if (EditingCartItem == null)
            {
                IsPriceEditOpen = false;
                return;
            }

            if (TryParseDecimal(EditRetailPriceText, out decimal retail))
                EditingCartItem.ApplyRetailPriceFromModal(Math.Max(0m, Math.Round(retail, 2)));

            if (TryParseDecimal(EditWholesalePriceText, out decimal wholesale))
                EditingCartItem.ApplyWholesalePriceFromModal(Math.Max(0m, Math.Round(wholesale, 2)));

            IsPriceEditOpen = false;
            EditingCartItem = null;
            UpdateTotals();
            NotifyCartStateChanged();
        }

        [RelayCommand]
        private void CancelPriceEdit()
        {
            IsPriceEditOpen = false;
            EditingCartItem = null;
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
            ExpectedDebtAfterPurchase = Math.Round(SupplierCurrentDebt + (TotalAmount - AmountPaid), 2);

            OnPropertyChanged(nameof(HasInsufficientCashBalance));
            OnPropertyChanged(nameof(CashRegisterBalanceHint));
        }

        [RelayCommand]
        private Task SavePurchaseAsync() => SavePurchaseInternalAsync(printPdfAfter: false);

        [RelayCommand]
        private Task SaveAndPrintPdfAsync() => SavePurchaseInternalAsync(printPdfAfter: true);

        private async Task SavePurchaseInternalAsync(bool printPdfAfter)
        {
            if (IsLoading) return;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            if (!_supabaseService.HasPermission(DriverPermissionKeys.PurchasesCreate))
            {
                ErrorMessage = "Permission requise : vous n'avez pas l'autorisation d'enregistrer des achats.";
                return;
            }

            if (SelectedSupplier == null || !Guid.TryParse(SelectedSupplier.Id, out var supplierId))
            {
                ErrorMessage = "Veuillez sélectionner un fournisseur.";
                return;
            }

            if (!CartItems.Any())
            {
                ErrorMessage = "Le panier d'achat est vide. Veuillez ajouter au moins un produit.";
                return;
            }

            if (CartItems.Any(i => i.Quantity <= 0))
            {
                ErrorMessage = "La quantité de chaque produit doit être supérieure à 0.";
                return;
            }

            if (CartItems.Any(i => i.UnitPrice < 0 || i.DiscountPercent < 0 || i.DiscountPercent > 100 || i.RetailPrice < 0 || i.WholesalePrice < 0))
            {
                ErrorMessage = "Vérifiez les prix et remises (%) dans le panier (valeurs négatives interdites).";
                return;
            }

            if (AmountPaid < 0)
            {
                ErrorMessage = "Le montant payé ne peut pas être négatif.";
                return;
            }

            decimal totalPossibleDue = Math.Round(SupplierCurrentDebt + TotalAmount, 2);
            if (AmountPaid > totalPossibleDue)
            {
                ErrorMessage = $"Le montant payé ({AmountPaid:N2} DA) dépasse le total dû au fournisseur ({totalPossibleDue:N2} DA).";
                return;
            }

            if (IsCashRegisterRequired && AmountPaid > 0)
            {
                if (SelectedRegister == null || !SelectedRegister.Id.HasValue)
                {
                    ErrorMessage = IsAdmin
                        ? "Aucune caisse ouverte disponible pour régler cet achat en espèces."
                        : "Aucune caisse ouverte à votre nom. Ouvrez votre caisse depuis « Mon Espace » ou « Ma Caisse » pour régler cet achat en espèces.";
                    return;
                }

                if (AmountPaid > SelectedRegister.CurrentBalance)
                {
                    ErrorMessage = $"Fonds insuffisants dans « {SelectedRegister.ShortLabel} » (Solde actuel : {SelectedRegister.CurrentBalance:N2} DA, Montant demandé : {AmountPaid:N2} DA).";
                    return;
                }
            }

            // Confirmed Business Rule #3: Warn & confirm on 0 DA purchase cost or Selling Below Net Cost
            var zeroItems = CartItems.Where(i => i.IsZeroCost).ToList();
            var belowCostItems = IsAdmin ? CartItems.Where(i => i.IsBelowNetCost).ToList() : new List<PurchaseCartItem>();

            if (zeroItems.Count > 0 || belowCostItems.Count > 0)
            {
                var warningLines = new List<string>();
                if (zeroItems.Count > 0)
                {
                    warningLines.Add("• Coût d'achat nul (0 DA) :");
                    foreach (var zi in zeroItems.Take(5))
                        warningLines.Add($"   - {zi.ProductName} (Qté : {zi.Quantity})");
                    if (zeroItems.Count > 5)
                        warningLines.Add($"   ... et {zeroItems.Count - 5} autre(s)");
                }
                if (belowCostItems.Count > 0)
                {
                    if (warningLines.Count > 0) warningLines.Add(string.Empty);
                    warningLines.Add("• Prix de vente inférieur au coût net :");
                    foreach (var bi in belowCostItems.Take(5))
                        warningLines.Add($"   - {bi.ProductName} : Coût net {bi.NetUnitCost:N2} DA | Détail {bi.RetailPrice:N2} DA | Gros {bi.WholesalePrice:N2} DA");
                    if (belowCostItems.Count > 5)
                        warningLines.Add($"   ... et {belowCostItems.Count - 5} autre(s)");
                }

                var confirm = MessageBox.Show(
                    string.Join("\n", warningLines) +
                    "\n\nVoulez-vous tout de même enregistrer cet achat avec ces conditions ?",
                    "Avertissement Tarification Achat",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);

                if (confirm != MessageBoxResult.Yes)
                    return;
            }

            IsLoading = true;
            try
            {
                var reqItems = CartItems.Select(ci => new PurchaseLineRequest
                {
                    ProductId = ci.ProductId,
                    Quantity = ci.Quantity,
                    UnitPrice = ci.UnitPrice,
                    DiscountPercent = ci.DiscountPercent,
                    UpdateSellingPrices = IsAdmin && ci.HasSellingPriceChange,
                    RetailPrice = ci.RetailPrice,
                    WholesalePrice = ci.WholesalePrice
                }).ToList();

                Guid? regId = (IsCashRegisterRequired && AmountPaid > 0) ? SelectedRegister?.Id : null;
                string supName = SelectedSupplier.Name ?? "Fournisseur";
                int updatedCount = reqItems.Count(x => x.UpdateSellingPrices);

                var res = await _purchaseService.ProcessPurchaseAsync(
                    supplierId,
                    reqItems,
                    DiscountAmount,
                    AmountPaid,
                    PaymentMethod,
                    PurchaseNotes,
                    regId,
                    clientRequestId: Guid.NewGuid().ToString("N"));

                LastSavedPurchase = res;
                LastSavedSupplierName = supName;
                OnPropertyChanged(nameof(HasLastSavedPurchase));

                string fifoNote = res.ExcessFifoPaid > 0m
                    ? $" (Facture : {res.InvoiceAmountPaid:N2} DA + Excédent FIFO : {res.ExcessFifoPaid:N2} DA)"
                    : string.Empty;
                string priceNote = updatedCount > 0 ? $" | {updatedCount} tarif(s) catalogue mis à jour" : "";
                SuccessMessage = $"Achat {res.DocRef} enregistré pour « {supName} » — Net : {res.TotalAmount:N2} DA | Payé : {res.AmountPaid:N2} DA{fifoNote}{priceNote}.";

                var patchLines = CartItems.Select(ci => (
                    ci.ProductId,
                    ci.Quantity,
                    ci.NetUnitCost,
                    IsAdmin && ci.HasSellingPriceChange,
                    ci.RetailPrice,
                    ci.WholesalePrice)).ToList();

                _catalogCache.ApplyPurchasePatch(supplierId, res.DebtAfter, patchLines);

                ResetCartCore(clearLastSaved: false);

                _allSuppliers = await _catalogCache.GetPartiesAsync("supplier", deltaRefresh: false);
                _allProducts = await _catalogCache.GetProductsAsync(deltaRefresh: false);
                RefreshFilteredSuppliers();
                RefreshFilteredProducts();
                var freshRegs = await _catalogCache.GetOpenRegistersAsync();
                ApplyOpenRegisters(freshRegs, SelectedRegister?.Id);

                if (printPdfAfter)
                {
                    await PrintLastPurchasePdfAsync();
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement de l'achat : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task PrintLastPurchasePdfAsync()
        {
            if (LastSavedPurchase == null || LastSavedPurchase.TransactionId == Guid.Empty) return;

            try
            {
                IsLoading = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(LastSavedPurchase.TransactionId.ToString());
                if (fullTx == null)
                {
                    ErrorMessage = "Impossible de récupérer les détails du bon d'achat pour l'impression.";
                    return;
                }

                await _pdfGenerationService.GenerateTransactionPdfAsync(fullTx, fullTx.Items ?? new List<TransactionItem>());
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
        private async Task OpenLastPurchaseDetailsAsync()
        {
            if (LastSavedPurchase == null || LastSavedPurchase.TransactionId == Guid.Empty) return;

            try
            {
                IsLoading = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(LastSavedPurchase.TransactionId.ToString());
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

            _suppressSupplierTextChange = true;
            _suppressProductTextChange = true;
            try
            {
                SelectedSupplier = null;
                SupplierSearchText = string.Empty;
                IsSupplierDropdownOpen = false;
                SelectedProduct = null;
                ProductSearchText = string.Empty;
                IsProductDropdownOpen = false;
            }
            finally
            {
                _suppressSupplierTextChange = false;
                _suppressProductTextChange = false;
            }

            BarcodeScanText = string.Empty;
            ScanFeedback = string.Empty;
            DiscountAmount = 0m;
            DiscountText = "0";
            AmountPaid = 0m;
            AmountPaidText = "0";
            PurchaseNotes = string.Empty;
            PaymentMethod = "Espèces";
            IsPriceEditOpen = false;
            EditingCartItem = null;

            if (clearLastSaved)
            {
                LastSavedPurchase = null;
                LastSavedSupplierName = string.Empty;
                OnPropertyChanged(nameof(HasLastSavedPurchase));
            }

            RefreshFilteredSuppliers();
            RefreshFilteredProducts();
            UpdateTotals();
            NotifyCartStateChanged();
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

    public partial class PurchaseCartItem : ObservableObject
    {
        public Guid ProductId { get; }
        public string ProductName { get; }
        public string? Brand { get; }
        public string? Reference { get; }
        public string? Barcode { get; }
        public string CategoryName { get; }

        public int PiecesPerCarton { get; }
        public int CurrentStock { get; }
        public decimal PreviousBuyingPrice { get; }
        public decimal OriginalRetailPrice { get; }
        public decimal OriginalWholesalePrice { get; }

        [ObservableProperty] private int _quantity = 1;
        [ObservableProperty] private decimal _unitPrice;
        [ObservableProperty] private string _unitPriceText = "0";
        [ObservableProperty] private decimal _discountPercent;
        [ObservableProperty] private string _discountPercentText = "0";
        [ObservableProperty] private decimal _retailPrice;
        [ObservableProperty] private string _retailPriceText = "0";
        [ObservableProperty] private decimal _wholesalePrice;
        [ObservableProperty] private string _wholesalePriceText = "0";

        private bool _suppressTextSync;

        public PurchaseCartItem(Product product)
        {
            ProductId = product.Id;
            ProductName = product.Name ?? "Produit";
            Brand = product.Brand;
            Reference = product.Reference;
            Barcode = product.Barcode;
            CategoryName = product.CategoryName ?? "-";

            PiecesPerCarton = product.PiecesPerCarton ?? 1;
            CurrentStock = product.StockActuel ?? 0;
            PreviousBuyingPrice = product.BuyingPrice.HasValue ? Math.Round(product.BuyingPrice.Value, 2) : 0m;
            OriginalRetailPrice = Math.Round(product.PricePerUnit ?? 0m, 2);
            OriginalWholesalePrice = Math.Round(product.PricePerCarton ?? 0m, 2);

            _suppressTextSync = true;
            try
            {
                UnitPrice = PreviousBuyingPrice;
                UnitPriceText = UnitPrice.ToString("0.##", CultureInfo.CurrentCulture);
                DiscountPercent = 0m;
                DiscountPercentText = "0";
                // Confirmed Business Rule #1: Preserve catalog selling prices by default
                RetailPrice = OriginalRetailPrice;
                RetailPriceText = RetailPrice.ToString("0.##", CultureInfo.CurrentCulture);
                WholesalePrice = OriginalWholesalePrice;
                WholesalePriceText = WholesalePrice.ToString("0.##", CultureInfo.CurrentCulture);
            }
            finally
            {
                _suppressTextSync = false;
            }
        }

        public decimal NetUnitCost => Math.Round(UnitPrice * (1m - (Math.Clamp(DiscountPercent, 0m, 100m) / 100m)), 2);
        public decimal TotalPrice => Math.Round(Quantity * UnitPrice * (1m - (Math.Clamp(DiscountPercent, 0m, 100m) / 100m)), 2);
        public int NewProjectedStock => CurrentStock + Quantity;

        public bool HasSellingPriceChange =>
            Math.Round(RetailPrice, 2) != OriginalRetailPrice ||
            Math.Round(WholesalePrice, 2) != OriginalWholesalePrice;

        public bool IsZeroCost => NetUnitCost <= 0m;
        public bool IsBelowNetCost =>
            NetUnitCost > 0m &&
            (RetailPrice < NetUnitCost || (WholesalePrice > 0m && WholesalePrice < NetUnitCost));

        public string DisplayMeta => string.Join(" • ", new[]
        {
            string.IsNullOrWhiteSpace(Reference) ? null : $"Réf: {Reference}",
            string.IsNullOrWhiteSpace(Brand) ? null : Brand,
            $"Stock: {CurrentStock} → {NewProjectedStock}"
        }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public string NetCostBadgeText => $"{NetUnitCost:N2} DA";
        public string NetCostBadgeColor => IsZeroCost ? "#D97706" : "#0F172A";

        public string RetailMarginBadgeText
        {
            get
            {
                if (NetUnitCost <= 0m) return RetailPrice > 0m ? "100 %" : "—";
                decimal pct = Math.Round(((RetailPrice - NetUnitCost) / NetUnitCost) * 100m, 1);
                return $"{(pct >= 0m ? "+" : "")}{pct:N1}%";
            }
        }

        public string RetailMarginBadgeBg => RetailPrice < NetUnitCost && NetUnitCost > 0m ? "#FEE2E2" : HasSellingPriceChange ? "#FEF3C7" : "#ECFDF5";
        public string RetailMarginBadgeFg => RetailPrice < NetUnitCost && NetUnitCost > 0m ? "#DC2626" : HasSellingPriceChange ? "#B45309" : "#047857";

        public void ApplyRetailPriceFromModal(decimal value)
        {
            _suppressTextSync = true;
            try
            {
                RetailPrice = Math.Max(0m, Math.Round(value, 2));
                RetailPriceText = RetailPrice.ToString("0.##", CultureInfo.CurrentCulture);
            }
            finally
            {
                _suppressTextSync = false;
            }
            NotifyComputedChanged();
        }

        public void ApplyWholesalePriceFromModal(decimal value)
        {
            _suppressTextSync = true;
            try
            {
                WholesalePrice = Math.Max(0m, Math.Round(value, 2));
                WholesalePriceText = WholesalePrice.ToString("0.##", CultureInfo.CurrentCulture);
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
            NotifyComputedChanged();
        }

        partial void OnUnitPriceTextChanged(string value)
        {
            if (_suppressTextSync) return;

            if (TryParseNumber(value, out decimal parsed))
            {
                if (parsed < 0) parsed = 0m;
                parsed = Math.Round(parsed, 2);
                if (parsed != UnitPrice)
                    UnitPrice = parsed;
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                UnitPrice = 0m;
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
            if (!_suppressTextSync)
                NotifyComputedChanged();
        }

        partial void OnRetailPriceTextChanged(string value)
        {
            if (_suppressTextSync) return;

            if (TryParseNumber(value, out decimal parsed))
            {
                if (parsed < 0) parsed = 0m;
                RetailPrice = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                RetailPrice = 0m;
            }
            NotifyComputedChanged();
        }

        partial void OnWholesalePriceTextChanged(string value)
        {
            if (_suppressTextSync) return;

            if (TryParseNumber(value, out decimal parsed))
            {
                if (parsed < 0) parsed = 0m;
                WholesalePrice = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                WholesalePrice = 0m;
            }
            NotifyComputedChanged();
        }

        private void NotifyComputedChanged()
        {
            OnPropertyChanged(nameof(NetUnitCost));
            OnPropertyChanged(nameof(TotalPrice));
            OnPropertyChanged(nameof(NewProjectedStock));
            OnPropertyChanged(nameof(HasSellingPriceChange));
            OnPropertyChanged(nameof(IsZeroCost));
            OnPropertyChanged(nameof(IsBelowNetCost));
            OnPropertyChanged(nameof(DisplayMeta));
            OnPropertyChanged(nameof(NetCostBadgeText));
            OnPropertyChanged(nameof(NetCostBadgeColor));
            OnPropertyChanged(nameof(RetailMarginBadgeText));
            OnPropertyChanged(nameof(RetailMarginBadgeBg));
            OnPropertyChanged(nameof(RetailMarginBadgeFg));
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
