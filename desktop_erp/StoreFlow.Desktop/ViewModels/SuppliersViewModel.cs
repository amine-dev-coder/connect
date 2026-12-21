using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using ClosedXML.Excel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class SuppliersViewModel : ObservableObject, IDisposable
    {
        private readonly ISupplierService _supplierService;
        private readonly SupabaseService _supabaseService;
        private readonly IPreOrderService _preOrderService;
        private readonly ITransactionService _transactionService;
        private readonly ILocationService _locationService;
        private readonly IDebtService _debtService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ICashRegisterService _cashRegisterService;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanManageSuppliers => _supabaseService.HasPermission(DriverPermissionKeys.SuppliersManage);
        public bool CanPaySupplierDebt => _supabaseService.HasPermission(DriverPermissionKeys.DebtsPaySupplier);

        private List<Profile> _allSuppliersCache = new();
        private DateTime _lastLoadedUtc = DateTime.MinValue;
        private CancellationTokenSource? _searchCts;
        private CancellationTokenSource? _statsCts;
        private int _statsSeq;
        private string? _pendingPaymentRequestId;
        private readonly EventHandler _onCreatePreOrderClosed;

        [ObservableProperty]
        private ObservableCollection<Profile> _suppliers = new();

        [ObservableProperty]
        private Profile? _selectedSupplier;

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierPayments = new();

        private List<TransactionWithParty> _allSupplierTransactionsCache = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierTransactions = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierInvoices = new();

        [ObservableProperty]
        private ObservableCollection<PreOrder> _supplierBonsDeCommande = new();

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        partial void OnSearchQueryChanged(string value)
        {
            _searchCts?.Cancel();
            _searchCts?.Dispose();
            var cts = new CancellationTokenSource();
            _searchCts = cts;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(180, cts.Token);
                    if (!cts.Token.IsCancellationRequested)
                    {
                        var dispatcher = Application.Current?.Dispatcher;
                        if (dispatcher != null)
                        {
                            await dispatcher.InvokeAsync(ApplyFiltersAndSort);
                        }
                    }
                }
                catch (TaskCanceledException) { }
            });
        }

        [ObservableProperty]
        private bool _showOnlyWithDebt;

        partial void OnShowOnlyWithDebtChanged(bool value) => ApplyFiltersAndSort();

        [ObservableProperty]
        private int _sortOption = 0;

        partial void OnSortOptionChanged(int value) => ApplyFiltersAndSort();

        // History Filters
        [ObservableProperty]
        private string _historySearchQuery = string.Empty;

        [ObservableProperty]
        private string _historyTypeFilter = "Tout";

        [ObservableProperty]
        private bool _showCancelledTransactions;

        partial void OnHistorySearchQueryChanged(string value) => ApplyHistoryFilters();
        partial void OnHistoryTypeFilterChanged(string value) => ApplyHistoryFilters();
        partial void OnShowCancelledTransactionsChanged(bool value) => ApplyHistoryFilters();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        private string _statusMessage = string.Empty;

        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }

        [ObservableProperty]
        private bool _isCreatePreOrderVisible;

        [ObservableProperty]
        private CreatePreOrderViewModel _createPreOrderVM;

        // Invoice Details overlay
        [ObservableProperty]
        private bool _isInvoiceDetailsVisible;

        [ObservableProperty]
        private TransactionWithParty? _selectedInvoice;

        [ObservableProperty]
        private ObservableCollection<TransactionItem> _selectedInvoiceItems = new();

        // Payment Overlay properties
        [ObservableProperty]
        private bool _isPaymentOverlayVisible;

        [ObservableProperty]
        private decimal _paymentAmount;

        [ObservableProperty]
        private decimal _newDebt;

        [ObservableProperty]
        private bool _isNewDebtCredit;

        [ObservableProperty]
        private string _paymentMethod = "Espèces";

        [ObservableProperty]
        private DateTime _paymentDate = DateTime.Today;

        [ObservableProperty]
        private string _paymentNotes = string.Empty;

        public List<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement",
            "Carte Bancaire",
            "Versement",
            "BaridiMob",
            "Autre"
        };

        [ObservableProperty]
        private string _paymentErrorMessage = string.Empty;

        // Exclusive Payment properties
        [ObservableProperty]
        private bool _isExclusivePaymentVisible;

        [ObservableProperty]
        private decimal _exclusivePaymentAmount;

        [ObservableProperty]
        private string _exclusivePaymentMethod = "Espèces";

        partial void OnExclusivePaymentMethodChanged(string value) => OnPropertyChanged(nameof(IsCashExclusiveMethod));

        public bool IsCashExclusiveMethod => string.Equals(ExclusivePaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);

        [ObservableProperty]
        private ObservableCollection<ExpenseRegisterOptionDto> _openExclusiveRegisters = new();

        [ObservableProperty]
        private ExpenseRegisterOptionDto? _selectedExclusiveRegister;

        [ObservableProperty]
        private string _exclusivePaymentErrorMessage = string.Empty;

        // Financial Summary properties
        [ObservableProperty]
        private decimal _totalBalance;

        public SuppliersViewModel(
            ISupplierService supplierService,
            SupabaseService supabaseService,
            IPreOrderService preOrderService,
            ITransactionService transactionService,
            ILocationService locationService,
            IDebtService debtService,
            IPdfGenerationService pdfGenerationService,
            ICashRegisterService cashRegisterService,
            CreatePreOrderViewModel createPreOrderVM,
            QuickAddSupplierViewModel quickAddSupplierVM)
        {
            _supplierService = supplierService;
            _supabaseService = supabaseService;
            _preOrderService = preOrderService;
            _transactionService = transactionService;
            _locationService = locationService;
            _debtService = debtService;
            _pdfGenerationService = pdfGenerationService;
            _cashRegisterService = cashRegisterService;

            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = async (newSupplier) =>
            {
                await LoadSuppliersAsync(forceRefresh: true);
                if (newSupplier != null)
                {
                    SelectedSupplier = Suppliers.FirstOrDefault(s => s.Id == newSupplier.Id) ?? SelectedSupplier;
                }
            };
            QuickAddSupplierVM.OnSupplierUpdated = async (updatedSupplier) =>
            {
                await LoadSuppliersAsync(forceRefresh: true);
                if (updatedSupplier != null)
                {
                    SelectedSupplier = Suppliers.FirstOrDefault(s => s.Id == updatedSupplier.Id) ?? SelectedSupplier;
                }
            };

            CreatePreOrderVM = createPreOrderVM;
            _onCreatePreOrderClosed = (s, e) =>
            {
                IsCreatePreOrderVisible = false;
                if (SelectedSupplier != null)
                {
                    _ = LoadSupplierStatsAsync(SelectedSupplier);
                }
            };
            CreatePreOrderVM.CloseRequested += _onCreatePreOrderClosed;

            _ = LoadSuppliersAsync(forceRefresh: true);
        }

        partial void OnSelectedSupplierChanged(Profile? value)
        {
            if (value != null)
            {
                _ = LoadSupplierStatsAsync(value);
            }
        }

        partial void OnPaymentAmountChanged(decimal value)
        {
            if (SelectedSupplier != null)
            {
                NewDebt = (SelectedSupplier.TotalDebt ?? 0m) - value;
                IsNewDebtCredit = NewDebt < 0m;
            }
        }

        private async Task LoadSupplierStatsAsync(Profile supplier)
        {
            if (supplier == null || string.IsNullOrWhiteSpace(supplier.Id)) return;

            _statsCts?.Cancel();
            _statsCts?.Dispose();
            _statsCts = new CancellationTokenSource();
            var ct = _statsCts.Token;
            var seq = Interlocked.Increment(ref _statsSeq);

            try
            {
                var txTask = _supabaseService.Client.From<TransactionWithParty>()
                    .Filter("party_id", Postgrest.Constants.Operator.Equals, supplier.Id)
                    .Get();
                var bonsTask = _preOrderService.GetPreOrdersAsync("bon_commande", supplier.Id);

                await Task.WhenAll(txTask, bonsTask);

                if (ct.IsCancellationRequested || seq != _statsSeq) return;

                var allModels = (await txTask).Models ?? new List<TransactionWithParty>();
                _allSupplierTransactionsCache = allModels
                    .Where(t => t.Category == TransactionCategory.Purchase
                             || t.Category == TransactionCategory.PurchaseReturn
                             || t.Category == TransactionCategory.SupplierPayment)
                    .OrderByDescending(t => t.CreatedAt)
                    .ToList();

                // Strictly exclude cancelled transactions from supplier metrics, payments & active invoices
                var activePurchases = allModels
                    .Where(t => !t.IsCancelled && t.Category == TransactionCategory.Purchase)
                    .ToList();
                var activeReturns = allModels
                    .Where(t => !t.IsCancelled && t.Category == TransactionCategory.PurchaseReturn)
                    .ToList();
                var activePurchasesAndReturns = allModels
                    .Where(t => !t.IsCancelled && (t.Category == TransactionCategory.Purchase
                                                 || t.Category == TransactionCategory.PurchaseReturn))
                    .OrderByDescending(t => t.CreatedAt)
                    .ToList();

                if (activePurchasesAndReturns.Any())
                {
                    supplier.PurchaseCount = activePurchases.Count;
                    supplier.TotalPurchasesAmount = Math.Round(
                        activePurchases.Sum(x => x.TotalAmount) - activeReturns.Sum(x => x.TotalAmount),
                        2);
                    supplier.FirstPurchase = activePurchasesAndReturns.Min(x => x.CreatedAt);
                    supplier.LastPurchase = activePurchasesAndReturns.Max(x => x.CreatedAt);
                }
                else
                {
                    supplier.PurchaseCount = 0;
                    supplier.TotalPurchasesAmount = 0m;
                    supplier.FirstPurchase = null;
                    supplier.LastPurchase = null;
                }

                var payments = _allSupplierTransactionsCache
                    .Where(t => !t.IsCancelled && t.Category == TransactionCategory.SupplierPayment)
                    .ToList();

                SupplierPayments = new ObservableCollection<TransactionWithParty>(payments);

                ApplyFifoInvoiceCalculations(activePurchasesAndReturns);
                SupplierInvoices = new ObservableCollection<TransactionWithParty>(activePurchasesAndReturns);

                SupplierBonsDeCommande = new ObservableCollection<PreOrder>(await bonsTask);

                ApplyHistoryFilters();
                OnPropertyChanged(nameof(SelectedSupplier));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (seq == _statsSeq)
                {
                    ErrorMessage = $"Erreur lors du chargement des statistiques : {ex.Message}";
                }
            }
        }

        private void ApplyHistoryFilters()
        {
            IEnumerable<TransactionWithParty> rows = _allSupplierTransactionsCache;

            if (!ShowCancelledTransactions)
            {
                rows = rows.Where(t => !t.IsCancelled);
            }

            if (HistoryTypeFilter == "Achats")
            {
                rows = rows.Where(t => t.Category == TransactionCategory.Purchase);
            }
            else if (HistoryTypeFilter == "Paiements")
            {
                rows = rows.Where(t => t.Category == TransactionCategory.SupplierPayment);
            }
            else if (HistoryTypeFilter == "Retours")
            {
                rows = rows.Where(t => t.Category == TransactionCategory.PurchaseReturn);
            }

            if (!string.IsNullOrWhiteSpace(HistorySearchQuery))
            {
                var q = HistorySearchQuery.Trim();
                rows = rows.Where(t =>
                    t.ShortInvoiceCode.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || t.DisplayReference.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || (t.Notes?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (t.PaymentMethod?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || t.DisplayDriverOrCreator.Contains(q, StringComparison.OrdinalIgnoreCase));
            }

            SupplierTransactions = new ObservableCollection<TransactionWithParty>(rows.ToList());
        }

        [RelayCommand]
        private void SetHistoryTypeFilter(string filter)
        {
            if (!string.IsNullOrWhiteSpace(filter))
                HistoryTypeFilter = filter;
        }

        [RelayCommand]
        private void ClearSearch() => SearchQuery = string.Empty;

        [RelayCommand]
        private Task LoadSuppliers() => LoadSuppliersAsync(forceRefresh: false);

        public async Task LoadSuppliersAsync(bool forceRefresh = true)
        {
            if (IsLoading) return;

            if (!forceRefresh && _allSuppliersCache.Count > 0 && (DateTime.UtcNow - _lastLoadedUtc) < TimeSpan.FromSeconds(20))
            {
                ApplyFiltersAndSort();
                return;
            }

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var dataTask = _supplierService.GetSuppliersAsync();
                var initLocTask = _locationService.InitializeCacheAsync();
                await Task.WhenAll(dataTask, initLocTask);

                var data = await dataTask;
                var wilayas = await _locationService.GetWilayasAsync();
                var wilayaMap = wilayas.ToDictionary(w => w.WilayaId, w => w.WilayaNameLatin);
                var communesByWilaya = new Dictionary<int, Dictionary<int, string?>>();

                foreach (var supplier in data)
                {
                    if (supplier.WilayaId.HasValue && wilayaMap.TryGetValue(supplier.WilayaId.Value, out var wName))
                    {
                        supplier.WilayaName = wName;
                        if (supplier.CommuneId.HasValue)
                        {
                            if (!communesByWilaya.TryGetValue(supplier.WilayaId.Value, out var cMap))
                            {
                                var wCommunes = await _locationService.GetCommunesAsync(supplier.WilayaId.Value);
                                cMap = wCommunes.ToDictionary(c => c.CommuneId, c => c.CommuneNameLatin);
                                communesByWilaya[supplier.WilayaId.Value] = cMap;
                            }
                            if (cMap.TryGetValue(supplier.CommuneId.Value, out var cName))
                            {
                                supplier.CommuneName = cName;
                            }
                        }
                    }
                }

                _allSuppliersCache = data;
                _lastLoadedUtc = DateTime.UtcNow;
                ApplyFiltersAndSort();
            }
            catch (Exception)
            {
                ErrorMessage = "Erreur lors du chargement des fournisseurs. Vérifiez votre connexion.";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void ApplyFiltersAndSort()
        {
            IEnumerable<Profile> filtered = _allSuppliersCache;

            if (!string.IsNullOrWhiteSpace(SearchQuery))
            {
                var q = SearchQuery.Trim();
                filtered = filtered.Where(s =>
                    (s.Name?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.ContactName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.Phone?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.Address?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.WilayaName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.CommuneName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.RC?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.NIF?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (s.HasRealEmail && s.Email?.Contains(q, StringComparison.OrdinalIgnoreCase) == true));
            }

            if (ShowOnlyWithDebt)
            {
                filtered = filtered.Where(s => s.TotalDebt.HasValue && Math.Abs(s.TotalDebt.Value) > 0m);
            }

            filtered = SortOption switch
            {
                1 => filtered.OrderBy(s => s.TotalDebt ?? 0m).ThenBy(s => s.Name),
                2 => filtered.OrderByDescending(s => s.TotalDebt ?? 0m).ThenBy(s => s.Name),
                _ => filtered.OrderBy(s => s.Name)
            };

            var list = filtered.ToList();
            var oldSelectedId = SelectedSupplier?.Id;

            Suppliers = new ObservableCollection<Profile>(list);

            if (oldSelectedId != null)
            {
                SelectedSupplier = Suppliers.FirstOrDefault(x => x.Id == oldSelectedId) ?? Suppliers.FirstOrDefault();
            }
            else if (Suppliers.Any())
            {
                SelectedSupplier = Suppliers.First();
            }
            else
            {
                SelectedSupplier = null;
            }

            UpdateFinancialSummaries();
        }

        [RelayCommand]
        private void Search() => ApplyFiltersAndSort();

        [RelayCommand]
        private async Task RefreshData()
        {
            await LoadSuppliersAsync(forceRefresh: true);
            await ShowStatusTemporaryAsync("Données actualisées");
        }

        [RelayCommand]
        private void AddSupplier()
        {
            if (!CanManageSuppliers)
            {
                ErrorMessage = "Permission requise : ajout de fournisseurs non autorisé.";
                return;
            }
            QuickAddSupplierVM.Open();
        }

        [RelayCommand]
        private void EditSupplier(Profile supplier)
        {
            if (!CanManageSuppliers)
            {
                ErrorMessage = "Permission requise : modification de fournisseurs non autorisée.";
                return;
            }
            if (supplier == null) return;
            QuickAddSupplierVM.OpenForEdit(supplier);
        }

        [RelayCommand]
        private async Task ViewInvoiceDetails(TransactionWithParty invoice)
        {
            if (invoice == null) return;

            SelectedInvoice = invoice;
            IsInvoiceDetailsVisible = true;
            SelectedInvoiceItems.Clear();

            try
            {
                var invoiceIdStr = invoice.Id.ToString();
                var response = await _supabaseService.Client.From<TransactionItem>()
                    .Select(TransactionItem.SafeSelectColumns)
                    .Where(x => x.TransactionId == invoiceIdStr)
                    .Get();

                SelectedInvoiceItems = new ObservableCollection<TransactionItem>(response.Models);
            }
            catch (Exception)
            {
                ErrorMessage = "Erreur lors du chargement des articles.";
            }
        }

        [RelayCommand]
        private void CloseInvoiceDetails()
        {
            IsInvoiceDetailsVisible = false;
            SelectedInvoice = null;
            SelectedInvoiceItems.Clear();
        }

        [RelayCommand]
        private async Task DeleteSupplier(Profile supplier)
        {
            if (!IsAdmin || supplier == null) return;

            if (Math.Abs(supplier.TotalDebt ?? 0m) > 0.009m)
            {
                ErrorMessage = $"Impossible de supprimer « {supplier.Name} » car son solde est de {supplier.TotalDebt ?? 0m:N2} DA.";
                MessageBox.Show(ErrorMessage, "Suppression impossible", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var confirm = MessageBox.Show(
                $"Voulez-vous vraiment supprimer le fournisseur « {supplier.Name} » ?\nCette action est irréversible.",
                "Confirmation de suppression",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);

            if (confirm != MessageBoxResult.Yes) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                await _supplierService.DeleteSupplierAsync(supplier.Id);
                IsLoading = false;
                await LoadSuppliersAsync(forceRefresh: true);
                await ShowStatusTemporaryAsync($"Fournisseur « {supplier.Name} » supprimé.");
            }
            catch (Exception ex)
            {
                var msg = TabularImportHelper.ExtractReadableError(ex);
                if (msg.Contains("23503") || msg.Contains("foreign key", StringComparison.OrdinalIgnoreCase))
                {
                    ErrorMessage = "Impossible de supprimer ce fournisseur car il possède des transactions ou bons liés.";
                }
                else
                {
                    ErrorMessage = msg;
                }
                MessageBox.Show(ErrorMessage, "Suppression impossible", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void UpdateFinancialSummaries()
        {
            if (Suppliers == null) return;
            TotalBalance = Suppliers.Sum(s => s.TotalDebt ?? 0m);
        }

        [RelayCommand]
        private void OpenPaymentOverlay()
        {
            if (!CanPaySupplierDebt)
            {
                ErrorMessage = "Permission requise : règlement des dettes fournisseurs non autorisé.";
                return;
            }
            if (SelectedSupplier == null)
            {
                ErrorMessage = "Veuillez sélectionner un fournisseur.";
                return;
            }

            _pendingPaymentRequestId = null;
            PaymentAmount = 0m;
            PaymentMethod = "Espèces";
            PaymentDate = DateTime.Today;
            PaymentNotes = string.Empty;
            PaymentErrorMessage = string.Empty;
            NewDebt = SelectedSupplier.TotalDebt ?? 0m;
            IsNewDebtCredit = NewDebt < 0m;

            IsPaymentOverlayVisible = true;
        }

        [RelayCommand]
        private void CancelPayment()
        {
            _pendingPaymentRequestId = null;
            IsPaymentOverlayVisible = false;
            PaymentErrorMessage = string.Empty;
        }

        [RelayCommand]
        private async Task SavePayment()
        {
            if (IsLoading || SelectedSupplier == null) return;

            PaymentErrorMessage = string.Empty;

            if (PaymentAmount <= 0)
            {
                PaymentErrorMessage = "Le montant du paiement doit être supérieur à 0.";
                return;
            }

            if (string.IsNullOrWhiteSpace(PaymentMethod))
            {
                PaymentErrorMessage = "Veuillez sélectionner un mode de paiement.";
                return;
            }

            var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id;
            if (string.IsNullOrWhiteSpace(currentUserId))
            {
                PaymentErrorMessage = "Utilisateur non authentifié. Reconnectez-vous avant d'enregistrer un paiement.";
                return;
            }

            try
            {
                IsLoading = true;
                var amount = Math.Round(PaymentAmount, 2);
                var supplierId = SelectedSupplier.Id;
                _pendingPaymentRequestId ??= Guid.NewGuid().ToString("N");

                var (success, message) = await _debtService.ProcessPaymentAllocationAsync(
                    supplierId,
                    "supplier",
                    amount,
                    PaymentMethod,
                    PaymentNotes ?? string.Empty,
                    currentUserId,
                    clientRequestId: _pendingPaymentRequestId);

                if (!success)
                {
                    PaymentErrorMessage = message;
                    return;
                }

                _pendingPaymentRequestId = null;
                IsPaymentOverlayVisible = false;
                IsLoading = false;
                await LoadSuppliersAsync(forceRefresh: true);

                var updatedDebt = SelectedSupplier?.TotalDebt ?? 0m;
                await ShowStatusTemporaryAsync($"Règlement de {amount:N2} DA enregistré. Nouveau solde : {updatedDebt:N2} DA");
            }
            catch (Exception ex)
            {
                PaymentErrorMessage = $"Erreur : Impossible d'enregistrer le paiement. Détails : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        // ============================================================
        // Supplier Account Statements (PDF & Excel)
        // ============================================================

        [RelayCommand]
        private async Task ExportSupplierStatementPdfAsync()
        {
            if (SelectedSupplier == null) return;
            ErrorMessage = string.Empty;

            try
            {
                IsLoading = true;
                var activeTx = _allSupplierTransactionsCache.Where(t => !t.IsCancelled).ToList();
                var activeInv = SupplierInvoices.Where(t => !t.IsCancelled).ToList();
                var path = await _pdfGenerationService.GenerateSupplierStatementPdfAsync(SelectedSupplier, activeTx, activeInv);
                await ShowStatusTemporaryAsync($"Relevé PDF généré : {Path.GetFileName(path)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la génération du relevé PDF : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur PDF", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ExportSupplierStatementExcelAsync()
        {
            if (SelectedSupplier == null) return;
            ErrorMessage = string.Empty;

            try
            {
                var safeName = string.Join("_", (SelectedSupplier.Name ?? "Fournisseur").Split(Path.GetInvalidFileNameChars()));
                var dialog = new SaveFileDialog
                {
                    Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                    DefaultExt = ".xlsx",
                    FileName = $"Releve_Fournisseur_{safeName}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                    Title = "Exporter le relevé de compte fournisseur (Excel)"
                };

                if (dialog.ShowDialog() != true) return;

                TabularImportHelper.ExportPartyStatementToExcel(
                    dialog.FileName,
                    isSupplier: true,
                    SelectedSupplier,
                    _allSupplierTransactionsCache);

                await ShowStatusTemporaryAsync($"Relevé Excel enregistré : {Path.GetFileName(dialog.FileName)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export du relevé Excel : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur Excel", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        // ============================================================
        // Bulk Import / Export (Excel & CSV)
        // ============================================================

        [RelayCommand]
        private async Task ImportSuppliers()
        {
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            var dialog = new OpenFileDialog
            {
                Filter = "Fichiers Excel (*.xlsx;*.xlsm)|*.xlsx;*.xlsm|Fichiers CSV (*.csv)|*.csv|Tous les fichiers (*.*)|*.*",
                Title = "Importer des fournisseurs (Excel)"
            };

            if (dialog.ShowDialog() != true) return;

            try
            {
                IsLoading = true;
                var rows = TabularImportHelper.ReadTabularRows(dialog.FileName);

                if (rows.Count < 2)
                {
                    ErrorMessage = "Le fichier est vide ou ne contient aucune ligne fournisseur.";
                    MessageBox.Show(ErrorMessage, "Import Fournisseurs", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                int headerRowIndex = -1;
                Dictionary<string, int> colMap = new(StringComparer.OrdinalIgnoreCase);
                for (int r = 0; r < Math.Min(5, rows.Count); r++)
                {
                    var candidate = TabularImportHelper.MapPartyCsvColumns(rows[r]);
                    if (candidate.ContainsKey("name"))
                    {
                        headerRowIndex = r;
                        colMap = candidate;
                        break;
                    }
                }

                if (headerRowIndex < 0)
                {
                    ErrorMessage = "Colonne 'Nom' introuvable. En-têtes attendus : Nom | Contact | Téléphone | Email | RC | NIF | Adresse | Wilaya | Commune | Solde (DZD)";
                    MessageBox.Show(ErrorMessage, "Format Excel invalide", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                var existingSuppliers = await _supplierService.GetSuppliersAsync();
                var wilayas = await _locationService.GetWilayasAsync();
                var communesByWilaya = new Dictionary<int, List<Commune>>();

                var existingNames = new HashSet<string>(
                    existingSuppliers.Where(s => !string.IsNullOrWhiteSpace(s.Name))
                        .Select(s => s.Name!.Trim().ToLowerInvariant()));
                var existingPhones = new HashSet<string>(
                    existingSuppliers.Select(s => TabularImportHelper.NormalizePhone(s.Phone))
                        .Where(p => !string.IsNullOrEmpty(p)));

                var toInsert = new List<Profile>();
                int skippedDuplicates = 0;
                int invalidRows = 0;

                for (int i = headerRowIndex + 1; i < rows.Count; i++)
                {
                    var cols = rows[i];
                    if (cols.All(string.IsNullOrWhiteSpace)) continue;

                    string name = TabularImportHelper.GetCell(cols, colMap["name"]);
                    if (string.IsNullOrWhiteSpace(name))
                    {
                        invalidRows++;
                        continue;
                    }

                    string phone = colMap.TryGetValue("phone", out int phoneIdx) ? TabularImportHelper.GetCell(cols, phoneIdx) : string.Empty;
                    string normName = name.Trim().ToLowerInvariant();
                    string normPhone = TabularImportHelper.NormalizePhone(phone);

                    if (existingNames.Contains(normName) || (!string.IsNullOrEmpty(normPhone) && existingPhones.Contains(normPhone)))
                    {
                        skippedDuplicates++;
                        continue;
                    }

                    string contact = colMap.TryGetValue("contact", out int contactIdx) ? TabularImportHelper.GetCell(cols, contactIdx) : string.Empty;
                    string email = colMap.TryGetValue("email", out int emailIdx) ? TabularImportHelper.GetCell(cols, emailIdx) : string.Empty;
                    string rc = colMap.TryGetValue("rc", out int rcIdx) ? TabularImportHelper.GetCell(cols, rcIdx) : string.Empty;
                    string nif = colMap.TryGetValue("nif", out int nifIdx) ? TabularImportHelper.GetCell(cols, nifIdx) : string.Empty;
                    string address = colMap.TryGetValue("address", out int addrIdx) ? TabularImportHelper.GetCell(cols, addrIdx) : string.Empty;
                    string wilayaRaw = colMap.TryGetValue("wilaya", out int wilayaIdx) ? TabularImportHelper.GetCell(cols, wilayaIdx) : string.Empty;
                    string communeRaw = colMap.TryGetValue("commune", out int communeIdx) ? TabularImportHelper.GetCell(cols, communeIdx) : string.Empty;
                    string debtRaw = colMap.TryGetValue("debt", out int debtIdx) ? TabularImportHelper.GetCell(cols, debtIdx) : string.Empty;

                    int? wilayaId = TabularImportHelper.ResolveWilayaId(wilayaRaw, wilayas);
                    int? communeId = null;
                    if (wilayaId.HasValue && !string.IsNullOrWhiteSpace(communeRaw))
                    {
                        if (!communesByWilaya.TryGetValue(wilayaId.Value, out var wCommunes))
                        {
                            wCommunes = await _locationService.GetCommunesAsync(wilayaId.Value);
                            communesByWilaya[wilayaId.Value] = wCommunes;
                        }
                        communeId = TabularImportHelper.ResolveCommuneId(communeRaw, wCommunes);
                    }

                    decimal totalDebt = IsAdmin ? TabularImportHelper.ParseFlexibleDecimal(debtRaw) : 0m;
                    string safeEmail = string.IsNullOrWhiteSpace(email)
                        ? $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int"
                        : email.Trim();

                    toInsert.Add(new Profile
                    {
                        Id = Guid.NewGuid().ToString(),
                        Name = name.Trim(),
                        ContactName = string.IsNullOrWhiteSpace(contact) ? null : contact.Trim(),
                        Phone = string.IsNullOrWhiteSpace(phone) ? null : phone.Trim(),
                        Email = safeEmail,
                        RC = string.IsNullOrWhiteSpace(rc) ? null : rc.Trim(),
                        NIF = string.IsNullOrWhiteSpace(nif) ? null : nif.Trim(),
                        Address = string.IsNullOrWhiteSpace(address) ? null : address.Trim(),
                        WilayaId = wilayaId,
                        CommuneId = communeId,
                        TotalDebt = totalDebt,
                        Role = "supplier",
                        CreatedAt = DateTime.UtcNow
                    });

                    existingNames.Add(normName);
                    if (!string.IsNullOrEmpty(normPhone)) existingPhones.Add(normPhone);
                }

                if (toInsert.Count == 0)
                {
                    MessageBox.Show(
                        $"Aucun nouveau fournisseur à importer.\n• Doublons ignorés : {skippedDuplicates}\n• Lignes invalides (sans nom) : {invalidRows}",
                        "Import Fournisseurs",
                        MessageBoxButton.OK,
                        MessageBoxImage.Information);
                    return;
                }

                var confirm = MessageBox.Show(
                    $"Prêt à importer {toInsert.Count} nouveau(x) fournisseur(s) :\n" +
                    $"• Nouveaux fournisseurs : {toInsert.Count}\n" +
                    $"• Doublons ignorés : {skippedDuplicates}\n" +
                    $"• Lignes invalides ignorées : {invalidRows}\n\nConfirmer l'import ?",
                    "Confirmation Import Fournisseurs",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Question);

                if (confirm != MessageBoxResult.Yes) return;

                int inserted = await _supplierService.BulkAddSuppliersAsync(toInsert);
                IsLoading = false;
                await LoadSuppliersAsync(forceRefresh: true);

                await ShowStatusTemporaryAsync(
                    $"Import Excel terminé : {inserted} fournisseur(s) ajouté(s)" +
                    (skippedDuplicates > 0 ? $", {skippedDuplicates} doublon(s) ignoré(s)." : "."));
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'import : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur Import", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ExportSuppliers()
        {
            ErrorMessage = string.Empty;

            if (Suppliers == null || Suppliers.Count == 0)
            {
                ErrorMessage = "Aucun fournisseur à exporter.";
                return;
            }

            try
            {
                var dialog = new SaveFileDialog
                {
                    Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                    DefaultExt = ".xlsx",
                    FileName = $"Fournisseurs_StoreFlow_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                    Title = "Exporter la liste des fournisseurs (Excel)"
                };

                if (dialog.ShowDialog() != true) return;

                ExportSuppliersToExcel(dialog.FileName, Suppliers);
                await ShowStatusTemporaryAsync($"Export Excel ({Suppliers.Count} fournisseur(s)) réussi : {Path.GetFileName(dialog.FileName)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur Export", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        public static void ExportSuppliersToExcel(string filePath, IEnumerable<Profile> suppliers)
        {
            using var workbook = new XLWorkbook();
            var ws = workbook.Worksheets.Add("Fournisseurs");

            string[] headers = { "Nom", "Contact", "Téléphone", "Email", "RC", "NIF", "Adresse", "Wilaya", "Commune", "Solde (DZD)" };
            for (int col = 1; col <= headers.Length; col++)
            {
                var cell = ws.Cell(1, col);
                cell.Value = headers[col - 1];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Vertical = XLAlignmentVerticalValues.Center;
            }
            ws.Row(1).Height = 24;

            int row = 2;
            foreach (var s in suppliers)
            {
                ws.Cell(row, 1).Value = s.Name ?? string.Empty;
                ws.Cell(row, 2).Value = s.ContactName ?? string.Empty;

                var phoneCell = ws.Cell(row, 3);
                phoneCell.Style.NumberFormat.Format = "@";
                phoneCell.Value = s.Phone ?? string.Empty;

                ws.Cell(row, 4).Value = s.HasRealEmail ? (s.Email ?? string.Empty) : string.Empty;
                ws.Cell(row, 5).Value = s.RC ?? string.Empty;
                ws.Cell(row, 6).Value = s.NIF ?? string.Empty;
                ws.Cell(row, 7).Value = s.Address ?? string.Empty;
                ws.Cell(row, 8).Value = s.WilayaName ?? (s.WilayaId?.ToString(CultureInfo.InvariantCulture) ?? string.Empty);
                ws.Cell(row, 9).Value = s.CommuneName ?? (s.CommuneId?.ToString(CultureInfo.InvariantCulture) ?? string.Empty);

                decimal debt = s.TotalDebt ?? 0m;
                var debtCell = ws.Cell(row, 10);
                debtCell.Value = debt;
                debtCell.Style.NumberFormat.Format = "#,##0.00";
                debtCell.Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Right;
                if (debt > 0m)
                {
                    debtCell.Style.Font.Bold = true;
                    debtCell.Style.Font.FontColor = XLColor.FromHtml("#DC2626");
                }
                row++;
            }

            ws.SheetView.FreezeRows(1);
            if (row > 2)
            {
                ws.Range(1, 1, row - 1, headers.Length).SetAutoFilter();
            }

            try
            {
                ws.Columns(1, headers.Length).AdjustToContents(1, 55);
                for (int col = 1; col <= headers.Length; col++)
                {
                    if (ws.Column(col).Width < 14) ws.Column(col).Width = 14;
                }
            }
            catch { }

            workbook.SaveAs(filePath);
        }

        private async Task ShowStatusTemporaryAsync(string message)
        {
            StatusMessage = message;
            await Task.Delay(4500);
            if (StatusMessage == message)
            {
                StatusMessage = string.Empty;
            }
        }

        private void ApplyFifoInvoiceCalculations(List<TransactionWithParty> purchases)
        {
            foreach (var invoice in purchases.Where(t => t.Category == TransactionCategory.Purchase))
            {
                invoice.CalculatedPaidAmount = invoice.AmountPaid;

                if (invoice.CalculatedPaidAmount >= invoice.TotalAmount)
                {
                    invoice.CalculatedStatus = "Payée";
                }
                else if (invoice.CalculatedPaidAmount > 0m)
                {
                    invoice.CalculatedStatus = "Partiellement payée";
                }
                else
                {
                    invoice.CalculatedStatus = "Non payée";
                }
            }

            foreach (var ret in purchases.Where(t => t.Category == TransactionCategory.PurchaseReturn))
            {
                ret.CalculatedPaidAmount = 0m;
                ret.CalculatedStatus = "Retour";
            }
        }

        [RelayCommand]
        private async Task OpenCreateBonDeCommande()
        {
            if (SelectedSupplier == null)
            {
                ErrorMessage = "Veuillez sélectionner un fournisseur d'abord.";
                return;
            }
            IsCreatePreOrderVisible = true;
            await CreatePreOrderVM.InitializeAsync("bon_commande", SelectedSupplier);
        }

        [RelayCommand]
        private async Task ChangeBonDeCommandeStatus(PreOrder bon)
        {
            if (IsLoading || bon == null || SelectedSupplier == null) return;
            ErrorMessage = string.Empty;
            IsLoading = true;
            try
            {
                if (bon.Status == "Brouillon") await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Envoyé");
                else if (bon.Status == "Envoyé") await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Confirmé");
                await LoadSupplierStatsAsync(SelectedSupplier);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du changement de statut : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task MarkBonDeCommandeRefused(PreOrder bon)
        {
            if (IsLoading || bon == null || SelectedSupplier == null) return;
            ErrorMessage = string.Empty;
            IsLoading = true;
            try
            {
                await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Refusé");
                await LoadSupplierStatsAsync(SelectedSupplier);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du refus du bon de commande : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ConvertBonDeCommande(PreOrder bon)
        {
            if (bon == null || SelectedSupplier == null) return;

            if (bon.IsConverted)
            {
                ErrorMessage = "Ce bon de commande a déjà été converti.";
                return;
            }

            IsLoading = true;
            try
            {
                var items = bon.Items != null && bon.Items.Count > 0
                    ? bon.Items
                    : await _preOrderService.GetPreOrderItemsAsync(bon.Id!);
                var ws = await _preOrderService.GetPreOrdersWorkspaceAsync("bon_commande", "Tous", null, null, null, null, 1, 1);

                bon.PartyName ??= SelectedSupplier.Name;
                bon.PartyDebt = SelectedSupplier.TotalDebt ?? bon.PartyDebt;

                IsLoading = false;
                var dlgVm = new ViewModels.ConvertPreOrderViewModel(_preOrderService, bon, items, ws.Products, ws.OpenRegisters);
                var win = new Views.ConvertPreOrderWindow(dlgVm);
                if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                    win.Owner = Application.Current.MainWindow;

                if (win.ShowDialog() == true && win.ConversionResult != null)
                {
                    MessageBox.Show(
                        $"Bon de Commande {win.ConversionResult.DocRef} converti en achat {win.ConversionResult.TxDocRef} avec succès.",
                        "Conversion réussie", MessageBoxButton.OK, MessageBoxImage.Information);
                    await LoadSuppliersAsync(forceRefresh: true);
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la conversion : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenExclusivePaymentAsync(TransactionWithParty invoice)
        {
            if (!CanPaySupplierDebt)
            {
                ErrorMessage = "Permission requise : règlement fournisseur non autorisé.";
                return;
            }
            if (invoice == null) return;
            if (invoice.IsCancelled || invoice.Category != TransactionCategory.Purchase || invoice.CalculatedRemainingAmount <= 0m)
            {
                ErrorMessage = "Le paiement exclusif s'applique uniquement à une facture d'achat active non soldée.";
                return;
            }

            SelectedInvoice = invoice;
            ExclusivePaymentAmount = invoice.CalculatedRemainingAmount;
            ExclusivePaymentMethod = "Espèces";
            ExclusivePaymentErrorMessage = string.Empty;

            try
            {
                var regs = await _cashRegisterService.GetOpenRegisterOptionsAsync();
                OpenExclusiveRegisters = new ObservableCollection<ExpenseRegisterOptionDto>(regs);
                SelectedExclusiveRegister = regs.FirstOrDefault();
            }
            catch
            {
                OpenExclusiveRegisters = new ObservableCollection<ExpenseRegisterOptionDto>();
                SelectedExclusiveRegister = null;
            }

            IsExclusivePaymentVisible = true;
        }

        [RelayCommand]
        private void CancelExclusivePayment()
        {
            IsExclusivePaymentVisible = false;
            ExclusivePaymentErrorMessage = string.Empty;
        }

        [RelayCommand]
        private async Task ConfirmExclusivePayment()
        {
            if (IsLoading || SelectedInvoice == null || SelectedSupplier == null) return;

            if (ExclusivePaymentAmount <= 0)
            {
                ExclusivePaymentErrorMessage = "Le montant doit être supérieur à 0.";
                return;
            }

            if (string.IsNullOrWhiteSpace(ExclusivePaymentMethod))
            {
                ExclusivePaymentErrorMessage = "Veuillez sélectionner une méthode de paiement.";
                return;
            }

            if (IsCashExclusiveMethod && SelectedExclusiveRegister?.Id == null)
            {
                ExclusivePaymentErrorMessage = "Aucune caisse ouverte disponible pour ce décaissement en espèces.";
                return;
            }

            var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id;
            if (string.IsNullOrWhiteSpace(currentUserId))
            {
                ExclusivePaymentErrorMessage = "Utilisateur non authentifié.";
                return;
            }

            try
            {
                IsLoading = true;
                ExclusivePaymentErrorMessage = string.Empty;
                var amount = Math.Round(ExclusivePaymentAmount, 2);

                var result = await _transactionService.ExecuteSupplierExclusivePaymentAsync(
                    SelectedInvoice.Id.ToString(),
                    amount,
                    ExclusivePaymentMethod,
                    "Paiement exclusif",
                    currentUserId,
                    IsCashExclusiveMethod ? SelectedExclusiveRegister?.Id : null,
                    Guid.NewGuid().ToString("N"));

                if (result.Success)
                {
                    IsExclusivePaymentVisible = false;
                    IsLoading = false;
                    await LoadSuppliersAsync(forceRefresh: true);
                    await ShowStatusTemporaryAsync($"Paiement exclusif de {amount:N2} DA enregistré.");
                }
                else
                {
                    ExclusivePaymentErrorMessage = result.Message;
                }
            }
            catch (Exception ex)
            {
                ExclusivePaymentErrorMessage = $"Erreur : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        public void Dispose()
        {
            CreatePreOrderVM.CloseRequested -= _onCreatePreOrderClosed;
            QuickAddSupplierVM.OnSupplierAdded = null;
            QuickAddSupplierVM.OnSupplierUpdated = null;
            _searchCts?.Cancel();
            _searchCts?.Dispose();
            _statsCts?.Cancel();
            _statsCts?.Dispose();
        }
    }
}
