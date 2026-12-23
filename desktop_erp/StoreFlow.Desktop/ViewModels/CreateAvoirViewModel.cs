using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Data;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class AvoirItem : ObservableObject
    {
        public string? OriginalItemId { get; set; }
        public string? ProductId { get; set; }
        public string? ProductName { get; set; }
        public string? ProductBrand { get; set; }
        public string? ProductReference { get; set; }
        public string? OriginalTransactionId { get; set; }
        public string? OriginalTransactionNumber { get; set; }
        public DateTime? OriginalTransactionDate { get; set; }

        [ObservableProperty] private decimal _quantityFacturee;
        [ObservableProperty] private decimal _quantityRetournee;
        [ObservableProperty] private decimal _quantityARetourner;
        [ObservableProperty] private decimal _unitPrice;

        public decimal MaxUnitPrice { get; set; }
        public decimal AvailableQty => Math.Max(0, QuantityFacturee - QuantityRetournee);
        public decimal TotalLigne => Math.Round(QuantityARetourner * UnitPrice, 2);

        public string DisplaySubtitle
        {
            get
            {
                var parts = new List<string>();
                if (!string.IsNullOrWhiteSpace(ProductBrand)) parts.Add(ProductBrand);
                if (!string.IsNullOrWhiteSpace(ProductReference)) parts.Add($"Réf: {ProductReference}");
                if (!string.IsNullOrWhiteSpace(OriginalTransactionNumber))
                    parts.Add($"Origine: {OriginalTransactionNumber}");
                return string.Join(" • ", parts);
            }
        }

        public Action? OnQuantityOrPriceChanged { get; set; }

        partial void OnQuantityARetournerChanged(decimal value)
        {
            var maxAvail = Math.Max(0, QuantityFacturee - QuantityRetournee);
            var floored = Math.Floor(value);
            if (floored != value)
            {
                QuantityARetourner = floored;
                return;
            }
            if (value < 0)
            {
                QuantityARetourner = 0;
                return;
            }
            if (maxAvail > 0 && value > maxAvail)
            {
                QuantityARetourner = maxAvail;
                return;
            }

            OnPropertyChanged(nameof(TotalLigne));
            OnQuantityOrPriceChanged?.Invoke();
        }

        partial void OnUnitPriceChanged(decimal value)
        {
            if (value < 0)
            {
                UnitPrice = 0;
                return;
            }
            if (MaxUnitPrice > 0 && value > MaxUnitPrice)
            {
                UnitPrice = MaxUnitPrice;
                return;
            }

            OnPropertyChanged(nameof(TotalLigne));
            OnQuantityOrPriceChanged?.Invoke();
        }
    }

    public partial class LifoDistributionItem : ObservableObject
    {
        public ReturnableInvoiceDto? Facture { get; set; }
        public ReturnableItemDto? OriginalItem { get; set; }

        public string DisplayProduct
        {
            get
            {
                var name = OriginalItem?.ProductName ?? "";
                var refPart = string.IsNullOrWhiteSpace(OriginalItem?.ProductReference) ? "" : $" ({OriginalItem.ProductReference})";
                var brandPart = string.IsNullOrWhiteSpace(OriginalItem?.ProductBrand) ? "" : $" - {OriginalItem.ProductBrand}";
                return $"{name}{refPart}{brandPart}".Trim();
            }
        }

        public string NumeroFacture => OriginalItem?.DocRef ?? Facture?.DocRef ?? "";
        public DateTime DateFacture => (OriginalItem?.TransactionDate ?? Facture?.CreatedAt ?? DateTime.MinValue).ToLocalTime();
        public decimal PrixUnitaire => OriginalItem?.NetUnitPrice ?? 0m;
        public decimal QuantiteFacturee => OriginalItem?.Quantity ?? 0m;
        public decimal QuantiteDejaRetournee => OriginalItem?.ReturnedQuantity ?? 0m;
        public decimal QuantiteDisponible => OriginalItem?.AvailableQty ?? 0m;

        [ObservableProperty] private decimal _quantiteARetourner;

        public decimal MontantLigne => Math.Round(QuantiteARetourner * PrixUnitaire, 2);

        partial void OnQuantiteARetournerChanged(decimal value)
        {
            OnPropertyChanged(nameof(MontantLigne));
        }
    }

    public partial class CreateAvoirViewModel : ObservableObject, IDisposable
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ICustomerService _customerService;
        private readonly ISupplierService _supplierService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested;

        private bool _isLoadingDraft;
        private bool _isUpdatingTiersText;
        private CancellationTokenSource? _historyCts;
        private int _disposed;
        private PreOrder? _currentPreOrder;
        private readonly System.Windows.Threading.DispatcherTimer _searchTimer;

        [ObservableProperty] private bool _isClientContext = true;
        [ObservableProperty] private string _title = "Nouvel Avoir Client";
        [ObservableProperty] private string _numeroAvoir = "Auto-généré";
        [ObservableProperty] private DateTime _dateAvoir = DateTime.Today;

        // Parties & Search
        [ObservableProperty] private ObservableCollection<Profile> _tiersList = new();
        public ICollectionView TiersView { get; private set; }
        [ObservableProperty] private Profile? _selectedTiers;
        [ObservableProperty] private string _tiersSearchText = string.Empty;
        [ObservableProperty] private bool _isTiersDropdownOpen;

        // Returnable Invoices (#FAC- / #ACH-)
        [ObservableProperty] private ObservableCollection<ReturnableInvoiceDto> _facturesList = new();
        [ObservableProperty] private ReturnableInvoiceDto? _selectedFacture;

        // Lines & Totals
        [ObservableProperty] private ObservableCollection<AvoirItem> _avoirItems = new();
        [ObservableProperty] private decimal _totalAvoir;

        // Settlement & Cash Register
        [ObservableProperty] private string _modeDeReglement = "Dette";
        [ObservableProperty] private ObservableCollection<ExpenseRegisterOptionDto> _openRegisters = new();
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedRegister;
        [ObservableProperty] private string _motifRetour = string.Empty;

        // UI State & Warnings
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private string _statusMessage = string.Empty;
        [ObservableProperty] private string _lifoWarningMessage = string.Empty;

        // LIFO Product Search
        [ObservableProperty] private ObservableCollection<Product> _productsList = new();
        public ICollectionView ProductsView { get; private set; }
        [ObservableProperty] private bool _isProductDropdownOpen;
        [ObservableProperty] private string _searchProductQuery = string.Empty;
        [ObservableProperty] private string _emptyStateMessage = "Sélectionnez un tiers puis saisissez le nom ou la référence d'un produit...";
        [ObservableProperty] private decimal _totalQuantityToReturn;
        [ObservableProperty] private ObservableCollection<LifoDistributionItem> _lifoDistributions = new();
        [ObservableProperty] private decimal _lifoTotalAmount;

        public string PartyFieldLabel => IsClientContext ? "Client *" : "Fournisseur *";
        public string InvoiceFieldLabel => IsClientContext ? "Facture d'Origine (#FAC) :" : "Achat d'Origine (#ACH) :";
        public string ModeDetteLabel => IsClientContext
            ? "Imputation sur Dette Client (réduit la créance / facture)"
            : "Imputation sur Dette Fournisseur (réduit la dette / achat)";
        public string ModeEspecesLabel => IsClientContext
            ? "Remboursement en Espèces (sortie de caisse)"
            : "Encaissement en Espèces (entrée en caisse)";

        public bool IsModeDette
        {
            get => ModeDeReglement == "Dette";
            set { if (value) ModeDeReglement = "Dette"; }
        }

        public bool IsModeEspeces
        {
            get => ModeDeReglement == "Especes";
            set { if (value) ModeDeReglement = "Especes"; }
        }

        public decimal SelectedTiersDebt => SelectedTiers?.TotalDebt ?? 0m;
        public string SelectedTiersSubInfo => SelectedTiers == null
            ? "Aucun tiers sélectionné"
            : $"{SelectedTiers.Phone ?? "Sans tél."} • {SelectedTiers.WilayaName ?? ""}".Trim(' ', '•');

        partial void OnIsClientContextChanged(bool value)
        {
            OnPropertyChanged(nameof(PartyFieldLabel));
            OnPropertyChanged(nameof(InvoiceFieldLabel));
            OnPropertyChanged(nameof(ModeDetteLabel));
            OnPropertyChanged(nameof(ModeEspecesLabel));
        }

        partial void OnModeDeReglementChanged(string value)
        {
            OnPropertyChanged(nameof(IsModeDette));
            OnPropertyChanged(nameof(IsModeEspeces));
        }

        public CreateAvoirViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            ICustomerService customerService,
            ISupplierService supplierService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _customerService = customerService;
            _supplierService = supplierService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;

            TiersView = CollectionViewSource.GetDefaultView(TiersList);
            ProductsView = CollectionViewSource.GetDefaultView(ProductsList);

            _searchTimer = new System.Windows.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromMilliseconds(220)
            };
            _searchTimer.Tick += SearchTimer_Tick;
        }

        private void SearchTimer_Tick(object? sender, EventArgs e)
        {
            _searchTimer.Stop();
            ComputeLifoCandidates();
        }

        public async Task InitializeAsync(
            bool isClientContext,
            List<Profile>? preloadedParties = null,
            List<ExpenseRegisterOptionDto>? openRegisters = null)
        {
            _isLoadingDraft = true;
            try
            {
                IsClientContext = isClientContext;
                Title = IsClientContext ? "Nouvel Avoir Client (#AVR)" : "Nouvel Avoir Fournisseur (#AVF)";
                _currentPreOrder = null;
                NumeroAvoir = "Auto-généré";
                DateAvoir = DateTime.Today;
                SelectedTiers = null;
                _isUpdatingTiersText = true;
                TiersSearchText = string.Empty;
                _isUpdatingTiersText = false;
                IsTiersDropdownOpen = false;

                FacturesList.Clear();
                SelectedFacture = null;
                AvoirItems.Clear();
                LifoDistributions.Clear();
                SearchProductQuery = string.Empty;
                TotalQuantityToReturn = 0;
                LifoTotalAmount = 0;
                LifoWarningMessage = string.Empty;
                EmptyStateMessage = "Sélectionnez un tiers puis recherchez un article ou choisissez une facture d'origine.";
                ModeDeReglement = "Dette";
                MotifRetour = string.Empty;
                TotalAvoir = 0;
                StatusMessage = string.Empty;

                await LoadPartiesAndRegistersAsync(preloadedParties, openRegisters);
            }
            finally
            {
                _isLoadingDraft = false;
            }
        }

        public async Task InitializeForEditAsync(
            PreOrder preOrder,
            bool isClientContext,
            List<Profile>? preloadedParties = null,
            List<ExpenseRegisterOptionDto>? openRegisters = null)
        {
            _isLoadingDraft = true;
            try
            {
                IsClientContext = isClientContext;
                Title = IsClientContext ? $"Modifier Avoir Client {preOrder.ShortId}" : $"Modifier Avoir Fournisseur {preOrder.ShortId}";
                _currentPreOrder = preOrder;
                NumeroAvoir = preOrder.ShortId;
                DateAvoir = preOrder.LocalCreatedAt.Date;
                MotifRetour = preOrder.Notes ?? string.Empty;
                ModeDeReglement = string.Equals(preOrder.SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
                    ? "Especes"
                    : "Dette";
                StatusMessage = string.Empty;
                LifoWarningMessage = string.Empty;

                await LoadPartiesAndRegistersAsync(preloadedParties, openRegisters);

                if (!string.IsNullOrWhiteSpace(preOrder.CashRegisterId))
                {
                    SelectedRegister = OpenRegisters.FirstOrDefault(r =>
                        string.Equals(r.Id.ToString(), preOrder.CashRegisterId, StringComparison.OrdinalIgnoreCase))
                        ?? OpenRegisters.FirstOrDefault();
                }

                SelectedTiers = TiersList.FirstOrDefault(t => t.Id == preOrder.PartyId);
                if (SelectedTiers != null)
                {
                    _isUpdatingTiersText = true;
                    TiersSearchText = SelectedTiers.Name ?? string.Empty;
                    _isUpdatingTiersText = false;
                    OnPropertyChanged(nameof(SelectedTiersDebt));
                    OnPropertyChanged(nameof(SelectedTiersSubInfo));
                }

                await LoadReturnableInvoicesForSelectedPartyAsync();

                if (!string.IsNullOrEmpty(preOrder.ConvertedTransactionId) &&
                    Guid.TryParse(preOrder.ConvertedTransactionId, out var txGuid))
                {
                    SelectedFacture = FacturesList.FirstOrDefault(f => f.Id == txGuid);
                }

                // Always hydrate saved draft items (supports both single-invoice and LIFO multi-invoice drafts!)
                var savedItems = await _preOrderService.GetPreOrderItemsAsync(preOrder.Id ?? string.Empty);
                var allHistoryItems = FacturesList.SelectMany(f => f.Items).ToList();

                AvoirItems.Clear();
                foreach (var pi in savedItems)
                {
                    ReturnableItemDto? match = null;
                    if (!string.IsNullOrWhiteSpace(pi.OriginalTransactionItemId) &&
                        Guid.TryParse(pi.OriginalTransactionItemId, out var origItemGuid))
                    {
                        match = allHistoryItems.FirstOrDefault(h => h.Id == origItemGuid);
                    }
                    if (match == null && !string.IsNullOrWhiteSpace(pi.OriginalTransactionId) &&
                        Guid.TryParse(pi.OriginalTransactionId, out var origTxGuid) &&
                        Guid.TryParse(pi.ProductId, out var prodGuid))
                    {
                        match = allHistoryItems.FirstOrDefault(h => h.TransactionId == origTxGuid && h.ProductId == prodGuid);
                    }

                    var item = new AvoirItem
                    {
                        OriginalItemId = match?.Id.ToString() ?? pi.OriginalTransactionItemId,
                        ProductId = pi.ProductId,
                        ProductName = match?.ProductName ?? pi.ProductName,
                        ProductBrand = match?.ProductBrand ?? pi.ProductBrand,
                        ProductReference = match?.ProductReference ?? pi.ProductReference,
                        OriginalTransactionId = match?.TransactionId.ToString() ?? pi.OriginalTransactionId ?? preOrder.ConvertedTransactionId,
                        OriginalTransactionNumber = match?.DocRef ?? pi.OriginalTransactionNumber,
                        OriginalTransactionDate = match?.TransactionDate ?? pi.OriginalTransactionDate,
                        QuantityFacturee = match?.Quantity ?? pi.Quantity,
                        QuantityRetournee = match?.ReturnedQuantity ?? 0m,
                        MaxUnitPrice = match?.NetUnitPrice ?? pi.UnitPrice,
                        UnitPrice = pi.UnitPrice,
                        QuantityARetourner = pi.Quantity
                    };
                    item.OnQuantityOrPriceChanged = RecalculateTotal;
                    AvoirItems.Add(item);
                }

                RecalculateTotal();
            }
            finally
            {
                _isLoadingDraft = false;
            }
        }

        private async Task LoadPartiesAndRegistersAsync(
            List<Profile>? preloadedParties,
            List<ExpenseRegisterOptionDto>? openRegisters)
        {
            List<Profile> parties;
            if (preloadedParties != null && preloadedParties.Count > 0)
            {
                parties = preloadedParties;
            }
            else
            {
                parties = IsClientContext
                    ? await _customerService.GetCustomersAsync()
                    : await _supplierService.GetSuppliersAsync();
            }

            TiersList.Clear();
            foreach (var p in parties.OrderBy(x => x.Name))
            {
                TiersList.Add(p);
            }

            TiersView = CollectionViewSource.GetDefaultView(TiersList);
            TiersView.Filter = obj =>
            {
                if (obj is not Profile p) return false;
                if (string.IsNullOrWhiteSpace(TiersSearchText)) return true;
                return (p.Name?.Contains(TiersSearchText, StringComparison.OrdinalIgnoreCase) ?? false) ||
                       (p.Phone?.Contains(TiersSearchText, StringComparison.OrdinalIgnoreCase) ?? false) ||
                       (p.WilayaName?.Contains(TiersSearchText, StringComparison.OrdinalIgnoreCase) ?? false);
            };
            OnPropertyChanged(nameof(TiersView));

            OpenRegisters.Clear();
            if (openRegisters != null && openRegisters.Count > 0)
            {
                foreach (var r in openRegisters) OpenRegisters.Add(r);
            }
            else
            {
                var ws = await _preOrderService.GetAvoirsWorkspaceAsync(
                    IsClientContext ? "avoir_client" : "avoir_fournisseur",
                    page: 1,
                    pageSize: 1);
                foreach (var r in ws.OpenRegisters) OpenRegisters.Add(r);
            }

            SelectedRegister ??= OpenRegisters.FirstOrDefault();
        }

        partial void OnTiersSearchTextChanged(string value)
        {
            if (_isUpdatingTiersText) return;
            TiersView?.Refresh();
            IsTiersDropdownOpen = !string.IsNullOrWhiteSpace(value) && TiersView != null && !TiersView.IsEmpty;
        }

        partial void OnSelectedTiersChanged(Profile? value)
        {
            OnPropertyChanged(nameof(SelectedTiersDebt));
            OnPropertyChanged(nameof(SelectedTiersSubInfo));

            if (_isLoadingDraft) return;

            if (value != null)
            {
                _isUpdatingTiersText = true;
                TiersSearchText = value.Name ?? string.Empty;
                _isUpdatingTiersText = false;
                IsTiersDropdownOpen = false;
                _ = LoadReturnableInvoicesForSelectedPartyAsync();
            }
            else
            {
                FacturesList.Clear();
                SelectedFacture = null;
                AvoirItems.Clear();
                ProductsList.Clear();
                LifoDistributions.Clear();
                TotalAvoir = 0;
            }
        }

        private async Task LoadReturnableInvoicesForSelectedPartyAsync()
        {
            var ct = DisposeHelper.ReplaceCts(ref _historyCts).Token;

            FacturesList.Clear();
            ProductsList.Clear();

            if (SelectedTiers == null || !Guid.TryParse(SelectedTiers.Id, out var partyGuid))
                return;

            IsLoading = true;
            try
            {
                var cat = IsClientContext ? "sale" : "purchase";
                var res = await _preOrderService.GetPartyReturnableHistoryAsync(partyGuid, cat, cancellationToken: ct);
                if (ct.IsCancellationRequested) return;

                foreach (var inv in res.Invoices)
                {
                    FacturesList.Add(inv);
                }

                // Populate searchable ProductsList from the party's actual returnable SKUs!
                var distinctProducts = res.Invoices
                    .SelectMany(f => f.Items)
                    .GroupBy(i => i.ProductId)
                    .Select(g =>
                    {
                        var first = g.First();
                        var totalAvail = g.Sum(x => x.AvailableQty);
                        return new Product
                        {
                            Id = first.ProductId,
                            Name = first.ProductName,
                            Brand = first.ProductBrand,
                            Reference = first.ProductReference,
                            StockActuel = totalAvail,
                            PricePerUnit = first.NetUnitPrice
                        };
                    })
                    .OrderBy(p => p.Name)
                    .ToList();

                foreach (var prod in distinctProducts)
                {
                    ProductsList.Add(prod);
                }

                ProductsView = CollectionViewSource.GetDefaultView(ProductsList);
                ProductsView.Filter = obj =>
                {
                    if (obj is not Product p) return false;
                    if (string.IsNullOrWhiteSpace(SearchProductQuery)) return true;
                    return (p.Name?.Contains(SearchProductQuery, StringComparison.OrdinalIgnoreCase) ?? false) ||
                           (p.Reference?.Contains(SearchProductQuery, StringComparison.OrdinalIgnoreCase) ?? false) ||
                           (p.Brand?.Contains(SearchProductQuery, StringComparison.OrdinalIgnoreCase) ?? false);
                };
                OnPropertyChanged(nameof(ProductsView));

                EmptyStateMessage = res.Invoices.Count == 0
                    ? "Aucune facture non annulée avec articles retournables pour ce tiers."
                    : "Saisissez le nom ou la référence d'un produit, ou sélectionnez une facture ci-dessus.";
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur lors du chargement de l'historique : {ex.Message}";
            }
            finally
            {
                if (!ct.IsCancellationRequested) IsLoading = false;
            }
        }

        partial void OnSelectedFactureChanged(ReturnableInvoiceDto? value)
        {
            if (_isLoadingDraft) return;
            if (value == null) return;

            AvoirItems.Clear();
            foreach (var orig in value.Items)
            {
                var line = new AvoirItem
                {
                    OriginalItemId = orig.Id.ToString(),
                    ProductId = orig.ProductId.ToString(),
                    ProductName = orig.ProductName,
                    ProductBrand = orig.ProductBrand,
                    ProductReference = orig.ProductReference,
                    OriginalTransactionId = value.Id.ToString(),
                    OriginalTransactionNumber = value.DocRef,
                    OriginalTransactionDate = value.CreatedAt,
                    QuantityFacturee = orig.Quantity,
                    QuantityRetournee = orig.ReturnedQuantity,
                    MaxUnitPrice = orig.NetUnitPrice,
                    UnitPrice = orig.NetUnitPrice,
                    QuantityARetourner = 0
                };
                line.OnQuantityOrPriceChanged = RecalculateTotal;
                AvoirItems.Add(line);
            }

            RecalculateTotal();
        }

        partial void OnSearchProductQueryChanged(string value)
        {
            if (SelectedTiers == null)
            {
                EmptyStateMessage = "Veuillez d'abord sélectionner un tiers.";
                IsProductDropdownOpen = false;
                return;
            }

            if (string.IsNullOrWhiteSpace(value))
            {
                LifoDistributions.Clear();
                LifoTotalAmount = 0;
                LifoWarningMessage = string.Empty;
                EmptyStateMessage = "Saisissez le nom ou la référence d'un produit pour rechercher...";
                IsProductDropdownOpen = false;
                ProductsView?.Refresh();
                return;
            }

            ProductsView?.Refresh();
            IsProductDropdownOpen = ProductsView != null && !ProductsView.IsEmpty;

            _searchTimer.Stop();
            _searchTimer.Start();
        }

        partial void OnTotalQuantityToReturnChanged(decimal value)
        {
            CalculerDistributionLIFO();
        }

        [RelayCommand]
        private Task RechercherHistoriqueProduitAsync()
        {
            ComputeLifoCandidates();
            return Task.CompletedTask;
        }

        private void ComputeLifoCandidates()
        {
            LifoDistributions.Clear();
            LifoTotalAmount = 0;
            LifoWarningMessage = string.Empty;

            if (SelectedTiers == null)
            {
                EmptyStateMessage = "Veuillez d'abord sélectionner un tiers.";
                return;
            }

            var q = SearchProductQuery?.Trim() ?? string.Empty;
            if (string.IsNullOrWhiteSpace(q))
            {
                EmptyStateMessage = "Saisissez le nom ou la référence d'un produit pour rechercher...";
                return;
            }

            // Already cached in FacturesList ordered newest-first (LIFO)!
            var matches = FacturesList
                .SelectMany(f => f.Items.Select(it => (Facture: f, Item: it)))
                .Where(pair =>
                    (pair.Item.ProductName?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
                    (pair.Item.ProductReference?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
                    (pair.Item.ProductBrand?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false))
                .OrderByDescending(pair => pair.Item.TransactionDate)
                .ToList();

            if (matches.Count == 0)
            {
                EmptyStateMessage = $"Aucune ligne retournable trouvée pour « {q} ».";
                return;
            }

            foreach (var pair in matches)
            {
                LifoDistributions.Add(new LifoDistributionItem
                {
                    Facture = pair.Facture,
                    OriginalItem = pair.Item
                });
            }

            CalculerDistributionLIFO();
        }

        private void CalculerDistributionLIFO()
        {
            LifoWarningMessage = string.Empty;
            if (LifoDistributions.Count == 0)
            {
                LifoTotalAmount = 0;
                return;
            }

            decimal totalDisponible = LifoDistributions.Sum(x => x.QuantiteDisponible);
            decimal remaining = Math.Max(0, Math.Floor(TotalQuantityToReturn));

            if (remaining > totalDisponible)
            {
                LifoWarningMessage = $"Quantité demandée ({remaining:N0}) supérieure au solde retournable total ({totalDisponible:N0}). Plafonnée à {totalDisponible:N0}.";
                remaining = totalDisponible;
            }

            decimal totalAmt = 0m;
            foreach (var item in LifoDistributions)
            {
                if (remaining <= 0)
                {
                    item.QuantiteARetourner = 0;
                }
                else
                {
                    decimal take = Math.Min(remaining, item.QuantiteDisponible);
                    item.QuantiteARetourner = take;
                    remaining -= take;
                    totalAmt += Math.Round(take * item.PrixUnitaire, 2);
                }
            }

            LifoTotalAmount = Math.Round(totalAmt, 2);
        }

        [RelayCommand]
        private void AjouterLignesAvoir()
        {
            var itemsToAdd = LifoDistributions.Where(x => x.QuantiteARetourner > 0).ToList();
            if (itemsToAdd.Count == 0)
            {
                StatusMessage = "Veuillez saisir une quantité à retourner supérieure à 0.";
                return;
            }

            foreach (var dist in itemsToAdd)
            {
                if (dist.OriginalItem == null) continue;
                var origIdStr = dist.OriginalItem.Id.ToString();
                var existing = AvoirItems.FirstOrDefault(a => string.Equals(a.OriginalItemId, origIdStr, StringComparison.OrdinalIgnoreCase));

                if (existing != null)
                {
                    existing.QuantityARetourner = Math.Min(
                        existing.QuantityFacturee - existing.QuantityRetournee,
                        existing.QuantityARetourner + dist.QuantiteARetourner);
                }
                else
                {
                    var line = new AvoirItem
                    {
                        OriginalItemId = origIdStr,
                        ProductId = dist.OriginalItem.ProductId.ToString(),
                        ProductName = dist.OriginalItem.ProductName,
                        ProductBrand = dist.OriginalItem.ProductBrand,
                        ProductReference = dist.OriginalItem.ProductReference,
                        OriginalTransactionId = dist.OriginalItem.TransactionId.ToString(),
                        OriginalTransactionNumber = dist.NumeroFacture,
                        OriginalTransactionDate = dist.OriginalItem.TransactionDate,
                        QuantityFacturee = dist.QuantiteFacturee,
                        QuantityRetournee = dist.QuantiteDejaRetournee,
                        MaxUnitPrice = dist.PrixUnitaire,
                        UnitPrice = dist.PrixUnitaire,
                        QuantityARetourner = dist.QuantiteARetourner
                    };
                    line.OnQuantityOrPriceChanged = RecalculateTotal;
                    AvoirItems.Add(line);
                }
            }

            SearchProductQuery = string.Empty;
            TotalQuantityToReturn = 0;
            LifoDistributions.Clear();
            LifoTotalAmount = 0;
            LifoWarningMessage = string.Empty;
            StatusMessage = string.Empty;
            RecalculateTotal();
        }

        [RelayCommand]
        private void RemoveAvoirLine(AvoirItem? line)
        {
            if (line == null) return;
            AvoirItems.Remove(line);
            RecalculateTotal();
        }

        private void RecalculateTotal()
        {
            TotalAvoir = Math.Round(AvoirItems.Where(i => i.QuantityARetourner > 0).Sum(i => i.TotalLigne), 2);
        }

        private bool HasAvoirPermission => IsClientContext
            ? _supabaseService.HasPermission(DriverPermissionKeys.ReturnsClientAvoir)
            : _supabaseService.HasPermission(DriverPermissionKeys.ReturnsSupplierAvoir);

        private bool ValidateFormBeforePersist(out List<AvoirItem> validLines, out Guid partyGuid, out string settlementMode, out Guid? registerGuid)
        {
            validLines = new List<AvoirItem>();
            partyGuid = Guid.Empty;
            settlementMode = IsModeEspeces ? "cash" : "debt";
            registerGuid = SelectedRegister?.Id;

            if (!HasAvoirPermission)
            {
                StatusMessage = IsClientContext
                    ? "Permission requise : création/validation d'avoirs clients non autorisée."
                    : "Permission requise : création/validation d'avoirs fournisseurs non autorisée.";
                return false;
            }

            if (SelectedTiers == null || !Guid.TryParse(SelectedTiers.Id, out partyGuid))
            {
                StatusMessage = "Veuillez sélectionner un tiers (Client ou Fournisseur).";
                return false;
            }

            validLines = AvoirItems.Where(i => i.QuantityARetourner > 0).ToList();
            if (validLines.Count == 0)
            {
                StatusMessage = "Veuillez saisir au moins un article avec une quantité à retourner > 0.";
                return false;
            }

            if (IsModeEspeces)
            {
                if (SelectedRegister == null)
                {
                    StatusMessage = "Veuillez sélectionner une caisse ouverte pour un règlement en espèces.";
                    return false;
                }

                if (IsClientContext && SelectedRegister.CurrentBalance < TotalAvoir)
                {
                    StatusMessage = $"Solde insuffisant dans « {SelectedRegister.ShortLabel} » ({SelectedRegister.CurrentBalance:N2} DA) pour rembourser {TotalAvoir:N2} DA.";
                    return false;
                }
            }

            return true;
        }

        private Guid? ResolveHeaderParentTxId(List<AvoirItem> validLines)
        {
            if (SelectedFacture != null) return SelectedFacture.Id;
            var distinctTx = validLines
                .Select(l => l.OriginalTransactionId)
                .Where(s => !string.IsNullOrWhiteSpace(s))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (distinctTx.Count == 1 && Guid.TryParse(distinctTx[0], out var singleGuid))
                return singleGuid;
            return null;
        }

        private async Task<AvoirSaveResult> PersistDraftInternalAsync(List<AvoirItem> validLines, Guid partyGuid, string settlementMode, Guid? registerGuid)
        {
            Guid? existingGuid = _currentPreOrder != null && Guid.TryParse(_currentPreOrder.Id, out var eg) ? eg : null;
            var reqItems = validLines.Select(i => new AvoirDraftLineRequest
            {
                ProductId = Guid.Parse(i.ProductId!),
                Quantity = (int)Math.Round(i.QuantityARetourner),
                UnitPrice = Math.Round(i.UnitPrice, 2),
                DiscountPercent = 0m,
                OriginalTransactionId = Guid.TryParse(i.OriginalTransactionId, out var otid) ? otid : null,
                OriginalTransactionItemId = Guid.TryParse(i.OriginalItemId, out var oiid) ? oiid : null,
                OriginalTransactionNumber = i.OriginalTransactionNumber,
                OriginalTransactionDate = i.OriginalTransactionDate
            }).ToList();

            var saveRes = await _preOrderService.SaveAvoirDraftAtomicAsync(
                avoirId: existingGuid,
                type: IsClientContext ? "avoir_client" : "avoir_fournisseur",
                partyId: partyGuid,
                parentTxId: ResolveHeaderParentTxId(validLines),
                settlementMode: settlementMode,
                cashRegisterId: registerGuid,
                notes: MotifRetour,
                avoirDate: DateAvoir,
                items: reqItems);

            _currentPreOrder = new PreOrder
            {
                Id = saveRes.Id.ToString(),
                Type = IsClientContext ? "avoir_client" : "avoir_fournisseur",
                PartyId = partyGuid.ToString(),
                PartyType = IsClientContext ? "customer" : "supplier",
                Status = saveRes.Status,
                TotalAmount = saveRes.TotalAmount,
                Notes = MotifRetour,
                SettlementMode = settlementMode,
                CashRegisterId = registerGuid?.ToString(),
                CreatedAt = DateAvoir
            };

            return saveRes;
        }

        [RelayCommand]
        private async Task EnregistrerBrouillonAsync()
        {
            if (!ValidateFormBeforePersist(out var validLines, out var partyGuid, out var settlementMode, out var registerGuid))
                return;

            IsLoading = true;
            StatusMessage = string.Empty;
            try
            {
                await PersistDraftInternalAsync(validLines, partyGuid, settlementMode, registerGuid);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
                CloseRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur lors de l'enregistrement : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ValiderAvoirAsync()
        {
            await ExecuteValidateAsync(printPdf: false);
        }

        [RelayCommand]
        private async Task ValiderEtImprimerAsync()
        {
            await ExecuteValidateAsync(printPdf: true);
        }

        private async Task ExecuteValidateAsync(bool printPdf)
        {
            if (IsLoading) return;
            if (!ValidateFormBeforePersist(out var validLines, out var partyGuid, out var settlementMode, out var registerGuid))
                return;

            IsLoading = true;
            StatusMessage = string.Empty;
            try
            {
                var saveRes = await PersistDraftInternalAsync(validLines, partyGuid, settlementMode, registerGuid);
                var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id ?? string.Empty;
                bool applyToDebt = settlementMode == "debt";

                var valRes = await _preOrderService.ConvertAvoirToTransactionAsync(
                    saveRes.Id.ToString(),
                    currentUserId,
                    registerGuid?.ToString(),
                    applyToDebt,
                    MotifRetour,
                    Guid.NewGuid().ToString("N"));

                if (!valRes.Success)
                {
                    StatusMessage = valRes.Message;
                    return;
                }

                if (printPdf && SelectedTiers != null)
                {
                    var pdfHeader = new PreOrder
                    {
                        Id = saveRes.Id.ToString(),
                        Type = IsClientContext ? "avoir_client" : "avoir_fournisseur",
                        Status = "Validé",
                        TotalAmount = saveRes.TotalAmount,
                        Notes = MotifRetour,
                        SettlementMode = settlementMode,
                        RegisterLabel = SelectedRegister?.ShortLabel,
                        OriginDocRef = validLines.Select(l => l.OriginalTransactionNumber).FirstOrDefault(s => !string.IsNullOrWhiteSpace(s)) ?? "Multiples",
                        CreatedAt = DateTime.UtcNow
                    };
                    var pdfItems = validLines.Select(v => new PreOrderItem
                    {
                        ProductName = v.ProductName,
                        ProductBrand = v.ProductBrand,
                        ProductReference = v.ProductReference,
                        Quantity = v.QuantityARetourner,
                        UnitPrice = v.UnitPrice,
                        TotalPrice = v.TotalLigne,
                        OriginalTransactionNumber = v.OriginalTransactionNumber,
                        OriginalTransactionDate = v.OriginalTransactionDate
                    }).ToList();

                    await _pdfGenerationService.GenerateAvoirPdfAsync(pdfHeader, pdfItems, SelectedTiers);
                }

                ReloadRequested?.Invoke(this, EventArgs.Empty);
                CloseRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur lors de la validation : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void Annuler()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            _searchTimer.Stop();
            _searchTimer.Tick -= SearchTimer_Tick;
            DisposeHelper.CancelAndDispose(ref _historyCts);
        }
    }
}
