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
        
        [ObservableProperty]
        private decimal _quantityFacturee;

        [ObservableProperty]
        private decimal _quantityRetournee;

        [ObservableProperty]
        private decimal _quantityARetourner;

        [ObservableProperty]
        private decimal _unitPrice;

        public decimal MaxUnitPrice { get; set; }

        public decimal TotalLigne => QuantityARetourner * UnitPrice;

        public Action? OnQuantityOrPriceChanged { get; set; }

        partial void OnQuantityARetournerChanged(decimal value)
        {
            // Validation
            if (value < 0) QuantityARetourner = 0;
            if (value > (QuantityFacturee - QuantityRetournee))
                QuantityARetourner = QuantityFacturee - QuantityRetournee;

            OnPropertyChanged(nameof(TotalLigne));
            OnQuantityOrPriceChanged?.Invoke();
        }

        partial void OnUnitPriceChanged(decimal value)
        {
            if (value < 0) UnitPrice = 0;
            if (value > MaxUnitPrice) UnitPrice = MaxUnitPrice;

            OnPropertyChanged(nameof(TotalLigne));
            OnQuantityOrPriceChanged?.Invoke();
        }
    }

    public partial class LifoDistributionItem : ObservableObject
    {
        public Transaction? Facture { get; set; }
        public TransactionItem? OriginalItem { get; set; }

        public string NumeroFacture => Facture?.Id?.Substring(0, 8) ?? "";
        public DateTime DateFacture => Facture?.CreatedAt ?? DateTime.MinValue;
        public decimal PrixUnitaire => OriginalItem?.UnitPrice ?? 0;
        public decimal QuantiteFacturee => OriginalItem?.Quantity ?? 0;
        public decimal QuantiteDejaRetournee => OriginalItem?.ReturnedQuantity ?? 0;
        
        public decimal QuantiteDisponible => QuantiteFacturee - QuantiteDejaRetournee;

        [ObservableProperty]
        private decimal _quantiteDistribuee;

        public decimal TotalLigne => QuantiteDistribuee * PrixUnitaire;

        partial void OnQuantiteDistribueeChanged(decimal value)
        {
            OnPropertyChanged(nameof(TotalLigne));
        }
    }

    public partial class CreateAvoirViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ICustomerService _customerService;
        private readonly ISupplierService _supplierService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        // Assuming CashRegisterService exists, otherwise we just check DB or prompt
        // I will use SupabaseService to check active registers if needed.

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested;

        [ObservableProperty]
        private bool _isClientContext = true;

        [ObservableProperty]
        private string _title = "Nouvel Avoir";

        [ObservableProperty]
        private ObservableCollection<Profile> _tiersList = new();

        [ObservableProperty]
        private Profile? _selectedTiers;

        [ObservableProperty]
        private ObservableCollection<Transaction> _facturesList = new();

        [ObservableProperty]
        private Transaction? _selectedFacture;

        [ObservableProperty]
        private ObservableCollection<AvoirItem> _avoirItems = new();

        [ObservableProperty]
        private DateTime _dateAvoir = DateTime.Today;

        [ObservableProperty]
        private string _numeroAvoir = "Auto-généré";

        [ObservableProperty]
        private string _modeDeReglement = "Dette"; // Dette or Especes

        partial void OnModeDeReglementChanged(string value)
        {
            OnPropertyChanged(nameof(IsModeDette));
            OnPropertyChanged(nameof(IsModeEspeces));
        }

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

        [ObservableProperty]
        private string _motifRetour = string.Empty;

        [ObservableProperty]
        private decimal _totalAvoir;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private string _searchProductQuery = string.Empty;

        [ObservableProperty]
        private string _emptyStateMessage = "Saisissez le nom ou la référence d'un produit pour rechercher...";

        private System.Windows.Threading.DispatcherTimer _searchTimer;

        partial void OnSearchProductQueryChanged(string value)
        {
            if (SelectedTiers == null)
            {
                EmptyStateMessage = "Veuillez d'abord sélectionner un client/fournisseur.";
                return;
            }

            if (string.IsNullOrWhiteSpace(value))
            {
                LifoDistributions.Clear();
                LifoTotalAmount = 0;
                EmptyStateMessage = "Saisissez le nom ou la référence d'un produit pour rechercher...";
                return;
            }
            
            _searchTimer?.Stop();
            _searchTimer?.Start();
        }

        [ObservableProperty]
        private decimal _totalQuantityToReturn;

        partial void OnTotalQuantityToReturnChanged(decimal value)
        {
            CalculerDistributionLIFO();
        }

        [ObservableProperty]
        private ObservableCollection<LifoDistributionItem> _lifoDistributions = new();

        [ObservableProperty]
        private decimal _lifoTotalAmount;

        [ObservableProperty]
        private bool _isPreviewMode;

        // ------------------------------------

        // Current PreOrder being edited, null if creating new
        private PreOrder? _currentPreOrder;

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

            _searchTimer = new System.Windows.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromMilliseconds(400)
            };
            _searchTimer.Tick += async (s, e) =>
            {
                _searchTimer.Stop();
                await RechercherHistoriqueProduitAsync();
            };
        }

        public async Task InitializeAsync(bool isClientContext)
        {
            IsClientContext = isClientContext;
            Title = IsClientContext ? "Nouvel Avoir Client" : "Nouvel Avoir Fournisseur";
            _currentPreOrder = null;
            NumeroAvoir = "Auto-généré";
            DateAvoir = DateTime.Today;
            SelectedTiers = null;
            SelectedFacture = null;
            FacturesList.Clear();
            AvoirItems.Clear();
            ModeDeReglement = "Dette";
            MotifRetour = string.Empty;
            TotalAvoir = 0;
            StatusMessage = string.Empty;

            await LoadTiersAsync();
        }

        public async Task InitializeForEditAsync(PreOrder preOrder, bool isClientContext)
        {
            IsClientContext = isClientContext;
            Title = IsClientContext ? "Modifier Avoir Client" : "Modifier Avoir Fournisseur";
            _currentPreOrder = preOrder;
            NumeroAvoir = preOrder.Id ?? "Auto-généré";
            DateAvoir = preOrder.CreatedAt;
            MotifRetour = preOrder.Notes ?? "";
            // Extract PaymentMethod from preOrder or default to Dette
            ModeDeReglement = "Dette"; // Default, could be extracted if stored

            await LoadTiersAsync();
            
            if (!string.IsNullOrEmpty(preOrder.PartyId))
            {
                SelectedTiers = TiersList.FirstOrDefault(t => t.Id == preOrder.PartyId);
                if (SelectedTiers != null)
                {
                    await LoadFacturesAsync();
                    if (!string.IsNullOrEmpty(preOrder.ConvertedTransactionId))
                    {
                        SelectedFacture = FacturesList.FirstOrDefault(f => f.Id == preOrder.ConvertedTransactionId);
                        // If we are editing, we also need to load the saved PreOrderItems and map them.
                        // We will call LoadFactureItemsAsync, then overwrite QuantityARetourner with what was saved in PreOrderItems.
                        if (SelectedFacture != null)
                        {
                            await LoadFactureItemsAsync();
                            var savedItems = await _preOrderService.GetPreOrderItemsAsync(preOrder.Id);
                            foreach (var ai in AvoirItems)
                            {
                                var savedItem = savedItems.FirstOrDefault(si => si.ProductId == ai.ProductId);
                                if (savedItem != null)
                                {
                                    ai.QuantityARetourner = savedItem.Quantity;
                                    ai.UnitPrice = savedItem.UnitPrice;
                                }
                            }
                        }
                    }
                }
            }
            CalculerTotal();
        }

        private async Task LoadTiersAsync()
        {
            IsLoading = true;
            try
            {
                if (IsClientContext)
                {
                    var clients = await _customerService.GetCustomersAsync();
                    TiersList = new ObservableCollection<Profile>(clients);
                }
                else
                {
                    var fournisseurs = await _supplierService.GetSuppliersAsync();
                    TiersList = new ObservableCollection<Profile>(fournisseurs);
                }
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur chargement Tiers: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSelectedTiersChanged(Profile? value)
        {
            SelectedFacture = null;
            FacturesList.Clear();
            AvoirItems.Clear();
            TotalAvoir = 0;
            if (value != null)
            {
                _ = LoadFacturesAsync();
            }
        }

        private async Task LoadFacturesAsync()
        {
            if (SelectedTiers == null) return;
            IsLoading = true;
            try
            {
                var category = IsClientContext ? "sale" : "purchase";
                var res = await _supabaseService.Client.From<Transaction>()
                    .Where(t => t.PartyId == SelectedTiers.Id && t.Category == category)
                    .Get();
                
                var validTxs = res.Models.OrderByDescending(t => t.CreatedAt).ToList();
                FacturesList = new ObservableCollection<Transaction>(validTxs);
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur chargement Factures: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSelectedFactureChanged(Transaction? value)
        {
            if (value != null && _currentPreOrder == null) // Only auto-load if creating new
            {
                _ = LoadFactureItemsAsync();
            }
        }

        private async Task LoadFactureItemsAsync()
        {
            if (SelectedFacture == null) return;
            IsLoading = true;
            try
            {
                // We fetch the items of the selected transaction
                var response = await _supabaseService.Client.From<TransactionItem>()
                    .Where(ti => ti.TransactionId == SelectedFacture.Id).Get();
                    
                var items = response.Models;
                AvoirItems.Clear();

                foreach (var item in items)
                {
                    var ai = new AvoirItem
                    {
                        OriginalItemId = item.Id,
                        ProductId = item.ProductId,
                        ProductName = item.ProductName,
                        ProductBrand = item.ProductBrand,
                        ProductReference = item.ProductReference,
                        QuantityFacturee = item.Quantity,
                        QuantityRetournee = item.ReturnedQuantity,
                        QuantityARetourner = 0,
                        MaxUnitPrice = item.UnitPrice,
                        UnitPrice = item.UnitPrice,
                        OnQuantityOrPriceChanged = CalculerTotal
                    };
                    AvoirItems.Add(ai);
                }
                CalculerTotal();
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur chargement articles: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        // --- SMART AVOIR LIFO LOGIC ---
        [RelayCommand]
        private async Task RechercherHistoriqueProduitAsync()
        {
            if (SelectedTiers == null)
            {
                EmptyStateMessage = "Veuillez d'abord sélectionner un client/fournisseur.";
                return;
            }
            if (string.IsNullOrWhiteSpace(SearchProductQuery)) return;

            IsLoading = true;
            try
            {
                var category = IsClientContext ? "sale" : "purchase";
                var history = await _transactionService.GetHistoriqueProduitParTiersAsync(SelectedTiers.Id, category, SearchProductQuery);
                
                LifoDistributions.Clear();
                foreach (var tuple in history)
                {
                    // Calculate available quantity
                    var available = tuple.Item.Quantity - tuple.Item.ReturnedQuantity;
                    if (available > 0)
                    {
                        LifoDistributions.Add(new LifoDistributionItem
                        {
                            Facture = tuple.Transaction,
                            OriginalItem = tuple.Item,
                            QuantiteDistribuee = 0
                        });
                    }
                }

                if (LifoDistributions.Count == 0)
                {
                    EmptyStateMessage = "Aucun produit trouvé.";
                }
                
                CalculerDistributionLIFO();
                IsPreviewMode = false;
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur recherche: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void CalculerDistributionLIFO()
        {
            decimal remainingToReturn = TotalQuantityToReturn;
            LifoTotalAmount = 0;

            foreach (var item in LifoDistributions)
            {
                if (remainingToReturn > 0)
                {
                    decimal toTake = Math.Min(remainingToReturn, item.QuantiteDisponible);
                    item.QuantiteDistribuee = toTake;
                    remainingToReturn -= toTake;
                }
                else
                {
                    item.QuantiteDistribuee = 0;
                }

                LifoTotalAmount += item.TotalLigne;
            }

            // Warning if quantity is too high
            if (remainingToReturn > 0 && TotalQuantityToReturn > 0)
            {
                MessageBox.Show($"La quantité demandée ({TotalQuantityToReturn}) dépasse la quantité totale disponible dans l'historique ({TotalQuantityToReturn - remainingToReturn}).", "Quantité excessive", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }

        [RelayCommand]
        private void AjouterLignesAvoir()
        {
            if (SelectedTiers == null) return;
            var itemsToReturn = LifoDistributions.Where(x => x.QuantiteDistribuee > 0).ToList();
            if (itemsToReturn.Count == 0)
            {
                MessageBox.Show("Aucune quantité distribuée.", "Avertissement", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            foreach (var item in itemsToReturn)
            {
                var ai = new AvoirItem
                {
                    OriginalItemId = item.OriginalItem!.Id,
                    OriginalTransactionId = item.Facture!.Id,
                    OriginalTransactionNumber = item.NumeroFacture,
                    OriginalTransactionDate = item.DateFacture,
                    ProductId = item.OriginalItem.ProductId,
                    ProductName = item.OriginalItem.ProductName,
                    ProductBrand = item.OriginalItem.ProductBrand,
                    ProductReference = item.OriginalItem.ProductReference,
                    QuantityFacturee = item.OriginalItem.Quantity,
                    QuantityRetournee = item.OriginalItem.ReturnedQuantity,
                    QuantityARetourner = item.QuantiteDistribuee,
                    MaxUnitPrice = item.OriginalItem.UnitPrice,
                    UnitPrice = item.OriginalItem.UnitPrice,
                    OnQuantityOrPriceChanged = CalculerTotal
                };
                AvoirItems.Add(ai);
            }

            CalculerTotal();
            LifoDistributions.Clear();
            SearchProductQuery = string.Empty;
            SelectedFacture = null; // Clear facture so user knows it's multiple
            IsPreviewMode = false;
        }

        private void GestionErreur(string errorMessage)
        {
            MessageBox.Show(errorMessage, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
        }
        // ------------------------------

        private void CalculerTotal()
        {
            TotalAvoir = AvoirItems.Sum(ai => ai.TotalLigne);
        }

        [RelayCommand]
        private async Task SaveBrouillonAsync()
        {
            if (!ValidateAvoir()) return;

            IsLoading = true;
            try
            {
                var preOrder = _currentPreOrder ?? new PreOrder();
                preOrder.Type = IsClientContext ? "avoir_client" : "avoir_fournisseur";
                preOrder.PartyId = SelectedTiers!.Id;
                preOrder.PartyType = IsClientContext ? "customer" : "supplier";
                preOrder.Status = "Brouillon";
                preOrder.TotalAmount = TotalAvoir;
                preOrder.ConvertedTransactionId = SelectedFacture?.Id; // Null if multi-invoice
                preOrder.Notes = MotifRetour;
                
                if (_currentPreOrder == null)
                {
                    preOrder.CreatedAt = DateAvoir;
                }
                
                var items = AvoirItems.Where(ai => ai.QuantityARetourner > 0).Select(ai => new PreOrderItem
                {
                    OriginalTransactionId = ai.OriginalTransactionId,
                    OriginalTransactionNumber = ai.OriginalTransactionNumber,
                    OriginalTransactionDate = ai.OriginalTransactionDate,
                    ProductId = ai.ProductId,
                    ProductName = ai.ProductName,
                    ProductBrand = ai.ProductBrand,
                    ProductReference = ai.ProductReference,
                    Quantity = (int)ai.QuantityARetourner, // Assuming int for simplicity, though we use decimal in UI
                    UnitPrice = ai.UnitPrice,
                    TotalPrice = ai.TotalLigne
                }).ToList();

                if (_currentPreOrder == null)
                {
                    preOrder.CreatedBy = _supabaseService.Client.Auth.CurrentUser?.Id;
                    await _preOrderService.CreatePreOrderAsync(preOrder, items);
                    StatusMessage = "Brouillon sauvegardé.";
                }
                else
                {
                    await _preOrderService.UpdatePreOrderAsync(preOrder, items);
                    StatusMessage = "Brouillon mis à jour.";
                }
                
                ReloadRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                GestionErreur(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ValidateAvoirAsync()
        {
            if (!ValidateAvoir()) return;

            var confirm = MessageBox.Show(
                "Êtes-vous sûr de vouloir valider cet Avoir ? Cette action impactera le stock et les comptes.",
                "Confirmation de Validation",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);

            if (confirm != MessageBoxResult.Yes) return;

            IsLoading = true;
            try
            {
                // First save as brouillon to ensure PreOrder exists
                var preOrder = _currentPreOrder ?? new PreOrder();
                preOrder.Type = IsClientContext ? "avoir_client" : "avoir_fournisseur";
                preOrder.PartyId = SelectedTiers!.Id;
                preOrder.PartyType = IsClientContext ? "customer" : "supplier";
                preOrder.Status = "Brouillon";
                preOrder.TotalAmount = TotalAvoir;
                preOrder.ConvertedTransactionId = SelectedFacture?.Id;
                preOrder.Notes = MotifRetour;
                
                if (_currentPreOrder == null)
                {
                    preOrder.CreatedAt = DateAvoir;
                }
                
                var items = AvoirItems.Where(ai => ai.QuantityARetourner > 0).Select(ai => new PreOrderItem
                {
                    OriginalTransactionId = ai.OriginalTransactionId,
                    OriginalTransactionNumber = ai.OriginalTransactionNumber,
                    OriginalTransactionDate = ai.OriginalTransactionDate,
                    ProductId = ai.ProductId,
                    ProductName = ai.ProductName,
                    ProductBrand = ai.ProductBrand,
                    ProductReference = ai.ProductReference,
                    Quantity = (int)ai.QuantityARetourner,
                    UnitPrice = ai.UnitPrice,
                    TotalPrice = ai.TotalLigne
                }).ToList();

                if (_currentPreOrder == null)
                {
                    preOrder.CreatedBy = _supabaseService.Client.Auth.CurrentUser?.Id;
                    preOrder = await _preOrderService.CreatePreOrderAsync(preOrder, items);
                }
                else
                {
                    await _preOrderService.UpdatePreOrderAsync(preOrder, items);
                }

                // Check active register if Cash is selected
                string? activeRegisterId = null;
                if (ModeDeReglement == "Especes")
                {
                    // Call RPC or fetch active register
                    var res = await _supabaseService.Client.From<CashRegister>()
                        .Where(x => x.DriverId == _supabaseService.Client.Auth.CurrentUser.Id && x.IsClosed == false)
                        .Get();
                    
                    var activeReg = res.Models.FirstOrDefault();
                    if (activeReg == null)
                    {
                        MessageBox.Show("Aucune caisse n'est ouverte pour ce remboursement en espèces.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                        IsLoading = false;
                        return;
                    }
                    activeRegisterId = activeReg.Id;
                }

                bool applyToDebt = ModeDeReglement == "Dette";
                
                // Now validate
                var valRes = await _preOrderService.ConvertAvoirToTransactionAsync(
                    preOrder.Id!, 
                    _supabaseService.Client.Auth.CurrentUser!.Id,
                    activeRegisterId,
                    applyToDebt
                );

                if (valRes.Success)
                {
                    MessageBox.Show("Avoir validé avec succès.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    CloseRequested?.Invoke(this, EventArgs.Empty);
                }
                else
                {
                    GestionErreur(valRes.Message);
                }
            }
            catch (Exception ex)
            {
                GestionErreur(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ImprimerAsync()
        {
            if (_currentPreOrder == null || string.IsNullOrEmpty(_currentPreOrder.Id))
            {
                MessageBox.Show("Vous devez d'abord enregistrer l'avoir (Brouillon) ou le Valider avant de pouvoir l'imprimer.", "Action impossible", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            IsLoading = true;
            try
            {
                var items = await _preOrderService.GetPreOrderItemsAsync(_currentPreOrder.Id);
                await _pdfGenerationService.GenerateAvoirPdfAsync(_currentPreOrder, items, SelectedTiers!);
                StatusMessage = "Impression lancée.";
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de l'impression: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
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

        private bool ValidateAvoir()
        {
            if (SelectedTiers == null)
            {
                MessageBox.Show("Veuillez sélectionner un Tiers.", "Validation", MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
            if (SelectedFacture == null && !AvoirItems.Any(ai => !string.IsNullOrEmpty(ai.OriginalTransactionId)))
            {
                MessageBox.Show("Veuillez sélectionner la Facture d'Origine.", "Validation", MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
            if (!AvoirItems.Any(ai => ai.QuantityARetourner > 0))
            {
                MessageBox.Show("Au moins un produit doit avoir une Quantité à Retourner supérieure à zéro.", "Validation", MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }
            return true;
        }
    }
}
