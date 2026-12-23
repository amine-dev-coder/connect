using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CreatePreOrderViewModel : ObservableObject, IDisposable
    {
        public event EventHandler? CloseRequested;
        public event EventHandler<PreOrderSaveResult>? SavedSuccessfully;

        private bool _isEditMode;
        private PreOrder? _editingPreOrder;
        private CancellationTokenSource? _loadCts;
        private int _disposed;
        private bool _suppressPartyTextChange;
        private bool _suppressProductTextChange;
        private bool _suppressTierRecalc;

        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanCreateParty => IsDevis
            ? _supabaseService.HasPermission(DriverPermissionKeys.CustomersManage)
            : _supabaseService.HasPermission(DriverPermissionKeys.SuppliersManage);
        public bool CanEditCustomDiscountOrPrice =>
            !IsDevis || _supabaseService.HasPermission(DriverPermissionKeys.SalesCustomDiscount);
        public bool CanViewBuyingPrice => _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

        private List<Profile> _allParties = new();
        private List<Product> _allProducts = new();

        public QuickAddClientViewModel QuickAddClientVM { get; }
        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }
        public QuickAddProductViewModel QuickAddProductVM { get; }

        [ObservableProperty] private string _preOrderType = "devis"; // strictly "devis" or "bon_commande"
        [ObservableProperty] private Profile? _selectedParty;
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private string _scanFeedback = string.Empty;

        [ObservableProperty] private ObservableCollection<Profile> _filteredParties = new();
        [ObservableProperty] private ObservableCollection<Product> _filteredProducts = new();

        [ObservableProperty] private bool _isPartyDropdownOpen;
        [ObservableProperty] private string _partySearchText = string.Empty;

        [ObservableProperty] private string _barcodeScanText = string.Empty;
        [ObservableProperty] private bool _isProductDropdownOpen;
        [ObservableProperty] private string _productSearchText = string.Empty;
        [ObservableProperty] private Product? _selectedProduct;

        [ObservableProperty] private ObservableCollection<PreOrderCartItem> _cartItems = new();
        [ObservableProperty] private decimal _subtotalAmount;
        [ObservableProperty] private decimal _discountAmount;
        [ObservableProperty] private string _discountText = "0";
        [ObservableProperty] private decimal _totalAmount;
        [ObservableProperty] private DateTime? _validUntil = DateTime.Today.AddDays(30);
        [ObservableProperty] private string _notes = string.Empty;
        [ObservableProperty] private string _selectedStatus = "Brouillon";
        [ObservableProperty] private bool _visibleToDrivers;

        public ObservableCollection<string> PricingModes { get; } = new()
        {
            "Auto (Colisage)",
            "Tarif Détail",
            "Tarif Gros"
        };

        [ObservableProperty] private string _selectedPricingMode = "Auto (Colisage)";

        public ObservableCollection<string> AvailableStatuses { get; } = new()
        {
            "Brouillon",
            "Envoyé",
            "Confirmé",
            "Refusé",
            "Annulé"
        };

        public bool IsDevis => string.Equals(PreOrderType, "devis", StringComparison.OrdinalIgnoreCase);
        public bool IsSupplierOrder => !IsDevis;
        public bool HasSelectedParty => SelectedParty != null;
        public bool HasPartySearchText => !string.IsNullOrWhiteSpace(PartySearchText);
        public bool HasProductSearchText => !string.IsNullOrWhiteSpace(ProductSearchText);
        public bool IsCartEmpty => CartItems.Count == 0;
        public bool IsEditMode => _isEditMode;

        public string ModalTitle => _isEditMode
            ? (IsDevis ? $"Modifier Facture Proforma {_editingPreOrder?.ShortId}" : $"Modifier Bon de Commande {_editingPreOrder?.ShortId}")
            : (IsDevis ? "Nouvelle Facture Proforma (Client)" : "Nouveau Bon de Commande (Fournisseur)");

        public string ContextBadgeText => IsDevis ? "CLIENT — FACTURE PROFORMA" : "FOURNISSEUR — BON DE COMMANDE";
        public string ContextBadgeBg => IsDevis ? "#DBEAFE" : "#EEF2FF";
        public string ContextBadgeFg => IsDevis ? "#1D4ED8" : "#4338CA";
        public string PartyRoleLabel => IsDevis ? "Client *" : "Fournisseur *";
        public string PartySearchPlaceholder => IsDevis
            ? "Rechercher client (Nom, Tél, Wilaya) — F4"
            : "Rechercher fournisseur (Nom, Tél, Wilaya, RC) — F4";
        public string PartyQuickAddLabel => IsDevis ? "+ Client" : "+ Fournisseur";
        public string CartSummaryBadge => $"{CartItems.Count} article(s) • {CartItems.Sum(i => i.Quantity)} unité(s)";
        public decimal PartyCurrentDebt => Math.Round(SelectedParty?.TotalDebt ?? 0m, 2);

        public string PartyMetaLine => SelectedParty == null
            ? (IsDevis ? "Sélectionnez un client pour ce devis proforma" : "Sélectionnez un fournisseur pour ce bon de commande")
            : string.Join("  •  ", new[]
            {
                string.IsNullOrWhiteSpace(SelectedParty.Phone) ? null : $"Tél: {SelectedParty.Phone}",
                string.IsNullOrWhiteSpace(SelectedParty.WilayaName) ? null : SelectedParty.WilayaName,
                !IsDevis && !string.IsNullOrWhiteSpace(SelectedParty.RC) ? $"RC: {SelectedParty.RC}" : null,
                string.IsNullOrWhiteSpace(SelectedParty.Address) ? null : SelectedParty.Address
            }.Where(s => !string.IsNullOrWhiteSpace(s)));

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
                    if (string.IsNullOrWhiteSpace(newClient.WilayaName) && QuickAddClientVM.SelectedWilaya != null)
                        newClient.WilayaName = QuickAddClientVM.SelectedWilaya.WilayaNameLatin;
                    _allParties.Insert(0, newClient);
                    SelectParty(newClient);
                }
            };

            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = (newSupplier) =>
            {
                if (!IsDevis)
                {
                    if (string.IsNullOrWhiteSpace(newSupplier.WilayaName) && QuickAddSupplierVM.SelectedWilaya != null)
                        newSupplier.WilayaName = QuickAddSupplierVM.SelectedWilaya.WilayaNameLatin;
                    _allParties.Insert(0, newSupplier);
                    SelectParty(newSupplier);
                }
            };

            QuickAddProductVM = quickAddProductVM;
            QuickAddProductVM.OnProductAdded = (newProduct) =>
            {
                ProductService.ApplyComputedUiFields(newProduct);
                _allProducts.Insert(0, newProduct);
                AddProductInstanceToCart(newProduct);
            };
        }

        public async Task InitializeAsync(
            string type,
            Profile? preselectedParty,
            List<Profile>? preloadedParties = null,
            List<Product>? preloadedProducts = null)
        {
            _isEditMode = false;
            _editingPreOrder = null;
            PreOrderType = string.Equals(type, "bon_commande", StringComparison.OrdinalIgnoreCase) ? "bon_commande" : "devis";

            ResetEditorState();
            SelectedStatus = "Brouillon";
            ValidUntil = DateTime.Today.AddDays(30);
            VisibleToDrivers = false;
            NotifyContextProperties();

            await EnsureCatalogLoadedAsync(preloadedParties, preloadedProducts);

            if (preselectedParty != null)
            {
                var hydrated = _allParties.FirstOrDefault(p => p.Id == preselectedParty.Id) ?? preselectedParty;
                if (string.Equals(hydrated.Role, IsDevis ? "customer" : "supplier", StringComparison.OrdinalIgnoreCase)
                    || string.IsNullOrWhiteSpace(hydrated.Role))
                {
                    SelectParty(hydrated);
                }
            }
        }

        public async Task InitializeForEditAsync(
            PreOrder order,
            Profile? party,
            List<Profile>? preloadedParties = null,
            List<Product>? preloadedProducts = null)
        {
            _isEditMode = true;
            _editingPreOrder = order;
            PreOrderType = string.Equals(order.Type, "bon_commande", StringComparison.OrdinalIgnoreCase) ? "bon_commande" : "devis";

            ResetEditorState();
            DiscountAmount = Math.Round(order.Discount, 2);
            DiscountText = DiscountAmount.ToString("0.##", CultureInfo.CurrentCulture);
            Notes = order.Notes ?? string.Empty;
            ValidUntil = order.ValidUntil?.ToLocalTime().Date ?? DateTime.Today.AddDays(30);
            SelectedStatus = string.IsNullOrWhiteSpace(order.Status) ? "Brouillon" : order.Status!;
            VisibleToDrivers = IsDevis && order.VisibleToDrivers;
            NotifyContextProperties();

            await EnsureCatalogLoadedAsync(preloadedParties, preloadedProducts);

            string? targetPartyId = party?.Id ?? order.PartyId;
            if (!string.IsNullOrWhiteSpace(targetPartyId))
            {
                var hydrated = _allParties.FirstOrDefault(p => p.Id == targetPartyId) ?? party;
                if (hydrated != null)
                    SelectParty(hydrated);
            }

            var existingItems = order.Items != null && order.Items.Count > 0
                ? order.Items
                : await _preOrderService.GetPreOrderItemsAsync(order.Id!);

            var productLookup = _allProducts.ToDictionary(p => p.Id.ToString(), p => p);

            foreach (var item in existingItems)
            {
                Product? prod = !string.IsNullOrEmpty(item.ProductId) && productLookup.TryGetValue(item.ProductId, out var matched)
                    ? matched
                    : null;

                var cartItem = new PreOrderCartItem(item, prod, IsDevis);
                cartItem.PropertyChanged += OnCartItemPropertyChanged;
                CartItems.Add(cartItem);
            }

            UpdateTotals();
            NotifyCartState();
        }

        private void ResetEditorState()
        {
            foreach (var item in CartItems)
                item.PropertyChanged -= OnCartItemPropertyChanged;
            CartItems.Clear();

            _suppressPartyTextChange = true;
            _suppressProductTextChange = true;
            try
            {
                SelectedParty = null;
                PartySearchText = string.Empty;
                IsPartyDropdownOpen = false;
                SelectedProduct = null;
                ProductSearchText = string.Empty;
                IsProductDropdownOpen = false;
            }
            finally
            {
                _suppressPartyTextChange = false;
                _suppressProductTextChange = false;
            }

            BarcodeScanText = string.Empty;
            ScanFeedback = string.Empty;
            ErrorMessage = string.Empty;
            DiscountAmount = 0m;
            DiscountText = "0";
            Notes = string.Empty;
            UpdateTotals();
            NotifyCartState();
        }

        private void NotifyContextProperties()
        {
            OnPropertyChanged(nameof(IsDevis));
            OnPropertyChanged(nameof(IsSupplierOrder));
            OnPropertyChanged(nameof(IsEditMode));
            OnPropertyChanged(nameof(ModalTitle));
            OnPropertyChanged(nameof(ContextBadgeText));
            OnPropertyChanged(nameof(ContextBadgeBg));
            OnPropertyChanged(nameof(ContextBadgeFg));
            OnPropertyChanged(nameof(PartyRoleLabel));
            OnPropertyChanged(nameof(PartySearchPlaceholder));
            OnPropertyChanged(nameof(PartyQuickAddLabel));
            OnPropertyChanged(nameof(PartyMetaLine));
            OnPropertyChanged(nameof(CanCreateParty));
            OnPropertyChanged(nameof(CanEditCustomDiscountOrPrice));
            OnPropertyChanged(nameof(CanViewBuyingPrice));
        }

        private async Task EnsureCatalogLoadedAsync(List<Profile>? preloadedParties, List<Product>? preloadedProducts)
        {
            if (preloadedParties != null && preloadedParties.Count > 0 && preloadedProducts != null && preloadedProducts.Count > 0)
            {
                _allParties = new List<Profile>(preloadedParties);
                _allProducts = new List<Product>(preloadedProducts);
                RefreshFilteredParties();
                RefreshFilteredProducts();
                return;
            }

            var cts = DisposeHelper.ReplaceCts(ref _loadCts);

            IsLoading = true;
            try
            {
                var ws = await _preOrderService.GetPreOrdersWorkspaceAsync(
                    PreOrderType, "Tous", null, null, null, null, 1, 1, includeLookups: true, cancellationToken: cts.Token);
                if (cts.IsCancellationRequested) return;

                _allParties = preloadedParties != null && preloadedParties.Count > 0 ? preloadedParties : ws.Parties;
                _allProducts = preloadedProducts != null && preloadedProducts.Count > 0 ? preloadedProducts : ws.Products;
                RefreshFilteredParties();
                RefreshFilteredProducts();
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                    ErrorMessage = $"Erreur de chargement catalogue : {ex.Message}";
            }
            finally
            {
                if (!cts.IsCancellationRequested)
                    IsLoading = false;
            }
        }

        partial void OnPartySearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasPartySearchText));
            if (_suppressPartyTextChange) return;

            if (SelectedParty != null && !string.Equals(value, SelectedParty.Name, StringComparison.Ordinal))
            {
                SelectedParty = null;
            }

            RefreshFilteredParties();
            IsPartyDropdownOpen = true;
        }

        partial void OnSelectedPartyChanged(Profile? value)
        {
            OnPropertyChanged(nameof(HasSelectedParty));
            OnPropertyChanged(nameof(PartyMetaLine));
            OnPropertyChanged(nameof(PartyCurrentDebt));
        }

        partial void OnProductSearchTextChanged(string value)
        {
            OnPropertyChanged(nameof(HasProductSearchText));
            if (_suppressProductTextChange) return;

            RefreshFilteredProducts();
            IsProductDropdownOpen = !string.IsNullOrWhiteSpace(value) || IsProductDropdownOpen;
        }

        partial void OnSelectedPricingModeChanged(string value)
        {
            if (_suppressTierRecalc || !IsDevis) return;
            foreach (var item in CartItems)
                item.ApplyClientPricingMode(value, forceOverrideCustom: false);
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
                if (parsed < 0m) parsed = 0m;
                if (SubtotalAmount > 0m && parsed > SubtotalAmount) parsed = SubtotalAmount;
                DiscountAmount = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                DiscountAmount = 0m;
            }
            UpdateTotals();
        }

        private void RefreshFilteredParties()
        {
            var q = PartySearchText?.Trim();
            IEnumerable<Profile> query = _allParties;

            if (!string.IsNullOrWhiteSpace(q))
            {
                query = query.Where(p =>
                    (p.Name != null && p.Name.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.Phone != null && p.Phone.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.WilayaName != null && p.WilayaName.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.RC != null && p.RC.Contains(q, StringComparison.OrdinalIgnoreCase)) ||
                    (p.NIF != null && p.NIF.Contains(q, StringComparison.OrdinalIgnoreCase)));
            }

            FilteredParties = new ObservableCollection<Profile>(query.Take(40));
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
        private void TogglePartyDropdown()
        {
            RefreshFilteredParties();
            IsPartyDropdownOpen = !IsPartyDropdownOpen;
        }

        [RelayCommand]
        private void ClearPartySelection()
        {
            _suppressPartyTextChange = true;
            try
            {
                SelectedParty = null;
                PartySearchText = string.Empty;
            }
            finally
            {
                _suppressPartyTextChange = false;
            }
            RefreshFilteredParties();
            IsPartyDropdownOpen = false;
        }

        public void SelectParty(Profile? party)
        {
            if (party == null) return;
            _suppressPartyTextChange = true;
            try
            {
                SelectedParty = party;
                PartySearchText = party.Name ?? string.Empty;
                IsPartyDropdownOpen = false;
            }
            finally
            {
                _suppressPartyTextChange = false;
            }
        }

        public void SelectFirstMatchingParty()
        {
            if (SelectedParty != null)
            {
                IsPartyDropdownOpen = false;
                return;
            }
            RefreshFilteredParties();
            var first = FilteredParties.FirstOrDefault();
            if (first != null) SelectParty(first);
        }

        [RelayCommand]
        private void OpenQuickAddParty()
        {
            if (IsDevis)
                QuickAddClientVM.OpenCommand.Execute(null);
            else
                QuickAddSupplierVM.OpenCommand.Execute(null);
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
        private void AddProductFromSearch()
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
                    AddProductInstanceToCart(first);
            }
        }

        public void AddProductInstanceToCart(Product product)
        {
            var pid = product.Id.ToString();
            var existing = CartItems.FirstOrDefault(i => i.ProductId == pid);
            if (existing != null)
            {
                existing.Quantity++;
                UpdateTotals();
            }
            else
            {
                var newItem = new PreOrderCartItem(product, PreOrderType, SelectedPricingMode, CanViewBuyingPrice);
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
            NotifyCartState();
        }

        private void OnCartItemPropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName is nameof(PreOrderCartItem.Quantity)
                or nameof(PreOrderCartItem.UnitPrice)
                or nameof(PreOrderCartItem.DiscountPercent)
                or nameof(PreOrderCartItem.TotalPrice))
            {
                UpdateTotals();
                NotifyCartState();
            }
        }

        private void NotifyCartState()
        {
            OnPropertyChanged(nameof(HasProductSearchText));
            OnPropertyChanged(nameof(IsCartEmpty));
            OnPropertyChanged(nameof(CartSummaryBadge));
        }

        [RelayCommand]
        private void IncrementQty(PreOrderCartItem? item)
        {
            if (item == null) return;
            item.Quantity++;
        }

        [RelayCommand]
        private void DecrementQty(PreOrderCartItem? item)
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
            if (!IsDevis) return;
            var target = string.IsNullOrWhiteSpace(mode) ? SelectedPricingMode : mode;
            _suppressTierRecalc = true;
            SelectedPricingMode = target;
            _suppressTierRecalc = false;

            foreach (var item in CartItems)
                item.ApplyClientPricingMode(target, forceOverrideCustom: true);

            UpdateTotals();
        }

        [RelayCommand]
        private void RemoveItemFromCart(PreOrderCartItem? item)
        {
            if (item == null || !CartItems.Contains(item)) return;
            item.PropertyChanged -= OnCartItemPropertyChanged;
            CartItems.Remove(item);
            UpdateTotals();
            NotifyCartState();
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
        }

        [RelayCommand]
        private async Task SavePreOrderAsync()
        {
            if (IsLoading) return;
            ErrorMessage = string.Empty;

            if (IsDevis && !_supabaseService.HasPermission(DriverPermissionKeys.SalesDevis))
            {
                ErrorMessage = "Permission requise : vous n'avez pas le droit de créer ou modifier un devis.";
                return;
            }
            if (!IsDevis && !_supabaseService.HasPermission(DriverPermissionKeys.PurchasesBonCommande))
            {
                ErrorMessage = "Permission requise : vous n'avez pas le droit de créer ou modifier un bon de commande.";
                return;
            }
            if (IsDevis && !CanEditCustomDiscountOrPrice && (DiscountAmount > 0m || CartItems.Any(i => i.DiscountPercent > 0m || i.IsCustomPrice)))
            {
                ErrorMessage = "Permission requise : vous n'avez pas le droit d'appliquer des remises ou des prix personnalisés.";
                return;
            }

            if (SelectedParty == null || !Guid.TryParse(SelectedParty.Id, out var partyId))
            {
                ErrorMessage = IsDevis ? "Veuillez sélectionner un client." : "Veuillez sélectionner un fournisseur.";
                return;
            }

            if (!CartItems.Any())
            {
                ErrorMessage = "Veuillez ajouter au moins un produit.";
                return;
            }

            if (CartItems.Any(i => i.Quantity <= 0))
            {
                ErrorMessage = "La quantité de chaque article doit être supérieure à 0.";
                return;
            }

            if (CartItems.Any(i => i.UnitPrice < 0m || i.DiscountPercent < 0m || i.DiscountPercent > 100m))
            {
                ErrorMessage = "Vérifiez les prix unitaires et remises (%) des articles.";
                return;
            }

            IsLoading = true;
            try
            {
                var lineRequests = new List<PreOrderLineRequest>();
                foreach (var ci in CartItems)
                {
                    if (!Guid.TryParse(ci.ProductId, out var prodGuid))
                        throw new Exception($"Identifiant produit invalide pour « {ci.ProductName} ».");

                    lineRequests.Add(new PreOrderLineRequest
                    {
                        ProductId = prodGuid,
                        Quantity = ci.Quantity,
                        UnitPrice = ci.UnitPrice,
                        DiscountPercent = ci.DiscountPercent
                    });
                }

                Guid? editId = _isEditMode && _editingPreOrder != null && Guid.TryParse(_editingPreOrder.Id, out var parsedId)
                    ? parsedId
                    : null;

                var saveResult = await _preOrderService.SavePreOrderAtomicAsync(
                    editId,
                    PreOrderType,
                    partyId,
                    DiscountAmount,
                    ValidUntil,
                    Notes,
                    lineRequests,
                    SelectedStatus,
                    IsDevis ? VisibleToDrivers : null);

                SavedSuccessfully?.Invoke(this, saveResult);
                CloseRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la sauvegarde : {ex.Message}";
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

        private static bool TryParseDecimal(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            var cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                             .Replace(" ", "").Replace("\u00A0", "").Replace(",", ".").Trim();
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

    public partial class PreOrderCartItem : ObservableObject
    {
        public string ProductId { get; }
        public string ProductName { get; }
        public string Brand { get; }
        public string Reference { get; }
        public int AvailableStock { get; }
        public int PiecesPerCarton { get; }
        public decimal CatalogUnitPrice { get; }
        public decimal CatalogCartonPrice { get; }
        public bool IsDevis { get; }

        private string _activePricingMode;

        [ObservableProperty] private int _quantity = 1;
        [ObservableProperty] private decimal _unitPrice;
        [ObservableProperty] private string _unitPriceText = "0";
        [ObservableProperty] private decimal _discountPercent;
        [ObservableProperty] private string _discountPercentText = "0";
        [ObservableProperty] private bool _isCustomPrice;

        private bool _suppressTextSync;

        public decimal TotalPrice => Math.Round(Quantity * UnitPrice * (1m - (Math.Clamp(DiscountPercent, 0m, 100m) / 100m)), 2);

        public bool ShowStockWarning => IsDevis && Quantity > AvailableStock;
        public string DisplayMeta => string.Join(" • ", new[]
        {
            string.IsNullOrWhiteSpace(Reference) ? null : $"Réf: {Reference}",
            string.IsNullOrWhiteSpace(Brand) ? null : Brand,
            IsDevis ? $"Stock: {AvailableStock}" : $"Stock act.: {AvailableStock}"
        }.Where(s => !string.IsNullOrWhiteSpace(s)));

        public PreOrderCartItem(Product product, string preOrderType, string pricingMode = "Auto (Colisage)", bool canViewBuyingPrice = true)
        {
            ProductId = product.Id.ToString();
            ProductName = product.Name ?? string.Empty;
            Brand = product.Brand ?? string.Empty;
            Reference = product.Reference ?? string.Empty;
            AvailableStock = product.StockActuel ?? 0;
            PiecesPerCarton = product.PiecesPerCarton ?? 1;
            CatalogUnitPrice = product.PricePerUnit ?? 0m;
            CatalogCartonPrice = product.PricePerCarton ?? 0m;
            IsDevis = string.Equals(preOrderType, "devis", StringComparison.OrdinalIgnoreCase);
            _activePricingMode = string.IsNullOrWhiteSpace(pricingMode) ? "Auto (Colisage)" : pricingMode;

            if (IsDevis)
            {
                ApplyClientPricingMode(_activePricingMode, forceOverrideCustom: true);
            }
            else
            {
                _suppressTextSync = true;
                try
                {
                    UnitPrice = (product.BuyingPrice.HasValue && canViewBuyingPrice)
                        ? Math.Round(product.BuyingPrice.Value, 2)
                        : 0m;
                    UnitPriceText = UnitPrice.ToString("0.##", CultureInfo.CurrentCulture);
                }
                finally { _suppressTextSync = false; }
            }
        }

        public PreOrderCartItem(PreOrderItem existingItem, Product? linkedProduct, bool isDevis)
        {
            ProductId = existingItem.ProductId ?? string.Empty;
            ProductName = existingItem.ProductName ?? string.Empty;
            Brand = existingItem.ProductBrand ?? string.Empty;
            Reference = existingItem.ProductReference ?? string.Empty;
            IsDevis = isDevis;
            AvailableStock = linkedProduct?.StockActuel ?? 0;
            PiecesPerCarton = linkedProduct?.PiecesPerCarton ?? 1;
            CatalogUnitPrice = linkedProduct?.PricePerUnit ?? existingItem.UnitPrice;
            CatalogCartonPrice = linkedProduct?.PricePerCarton ?? existingItem.UnitPrice;
            _activePricingMode = "Auto (Colisage)";
            IsCustomPrice = true;

            _suppressTextSync = true;
            try
            {
                Quantity = Math.Max(1, (int)Math.Round(existingItem.Quantity));
                UnitPrice = Math.Round(existingItem.UnitPrice, 2);
                UnitPriceText = UnitPrice.ToString("0.##", CultureInfo.CurrentCulture);
                DiscountPercent = Math.Round(existingItem.DiscountPercent, 2);
                DiscountPercentText = DiscountPercent.ToString("0.##", CultureInfo.CurrentCulture);
            }
            finally { _suppressTextSync = false; }
        }

        public void ApplyClientPricingMode(string pricingMode, bool forceOverrideCustom)
        {
            if (!IsDevis) return;
            _activePricingMode = string.IsNullOrWhiteSpace(pricingMode) ? "Auto (Colisage)" : pricingMode;

            if (IsCustomPrice && !forceOverrideCustom) return;
            if (forceOverrideCustom) IsCustomPrice = false;

            decimal computed = _activePricingMode switch
            {
                "Tarif Gros" => CatalogCartonPrice > 0m ? CatalogCartonPrice : CatalogUnitPrice,
                "Tarif Détail" => CatalogUnitPrice,
                _ => (PiecesPerCarton > 0 && Quantity >= PiecesPerCarton && CatalogCartonPrice > 0m)
                    ? CatalogCartonPrice
                    : CatalogUnitPrice
            };

            _suppressTextSync = true;
            try
            {
                UnitPrice = Math.Round(computed, 2);
                UnitPriceText = UnitPrice.ToString("0.##", CultureInfo.CurrentCulture);
            }
            finally { _suppressTextSync = false; }
            NotifyComputed();
        }

        partial void OnQuantityChanged(int value)
        {
            if (value < 1) { Quantity = 1; return; }
            if (IsDevis && !IsCustomPrice && _activePricingMode == "Auto (Colisage)")
                ApplyClientPricingMode(_activePricingMode, forceOverrideCustom: false);
            else
                NotifyComputed();
        }

        partial void OnUnitPriceTextChanged(string value)
        {
            if (_suppressTextSync) return;
            if (TryParseNumber(value, out decimal parsed))
            {
                if (parsed < 0m) parsed = 0m;
                parsed = Math.Round(parsed, 2);
                if (parsed != UnitPrice)
                {
                    UnitPrice = parsed;
                    IsCustomPrice = true;
                }
            }
            NotifyComputed();
        }

        partial void OnDiscountPercentTextChanged(string value)
        {
            if (_suppressTextSync) return;
            if (TryParseNumber(value, out decimal parsed))
            {
                DiscountPercent = Math.Round(Math.Clamp(parsed, 0m, 100m), 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                DiscountPercent = 0m;
            }
            NotifyComputed();
        }

        private void NotifyComputed()
        {
            OnPropertyChanged(nameof(TotalPrice));
            OnPropertyChanged(nameof(ShowStockWarning));
            OnPropertyChanged(nameof(DisplayMeta));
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
