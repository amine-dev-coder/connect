using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using ClosedXML.Excel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CustomersViewModel : ObservableObject, IDisposable
    {
        private readonly ICustomerService _customerService;

        [ObservableProperty]
        private ObservableCollection<Profile> _customers = new();

        [ObservableProperty]
        private Profile _selectedCustomer;

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _customerPayments = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _customerSales = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _customerFactures = new();

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private bool _showOnlyWithDebt;

        [ObservableProperty]
        private string _historySearchQuery = string.Empty;

        [ObservableProperty]
        private string _historyTypeFilter = "Tout";

        [ObservableProperty]
        private bool _showCancelledTransactions;

        partial void OnSearchQueryChanged(string value)
        {
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            _searchDebounceCts = new CancellationTokenSource();
            var ct = _searchDebounceCts.Token;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(180, ct);
                    if (!ct.IsCancellationRequested)
                    {
                        Application.Current?.Dispatcher.Invoke(ApplyFiltersAndSort);
                    }
                }
                catch (TaskCanceledException) { }
            });
        }

        partial void OnShowOnlyWithDebtChanged(bool value)
        {
            ApplyFiltersAndSort();
        }

        [ObservableProperty]
        private int _sortOption = 0;

        partial void OnSortOptionChanged(int value)
        {
            ApplyFiltersAndSort();
        }

        partial void OnHistorySearchQueryChanged(string value) => ApplyHistoryFilters();
        partial void OnHistoryTypeFilterChanged(string value) => ApplyHistoryFilters();
        partial void OnShowCancelledTransactionsChanged(bool value) => ApplyHistoryFilters();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage;

        [ObservableProperty]
        private string _statusMessage;

        public QuickAddClientViewModel QuickAddClientVM { get; }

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
        private string _paymentMethod;

        [ObservableProperty]
        private DateTime _paymentDate = DateTime.Today;

        [ObservableProperty]
        private string _paymentNotes;

        [ObservableProperty]
        private ObservableCollection<string> _availablePaymentMethods = new() 
        { 
            "Espèces", 
            "Chèque", 
            "Carte bancaire", 
            "Virement bancaire", 
            "Autre" 
        };

        [ObservableProperty]
        private string _paymentErrorMessage;

        // Collection Reminders properties
        [ObservableProperty]
        private bool _isCollectionRemindersVisible;

        [ObservableProperty]
        private CollectionRemindersViewModel _collectionRemindersVM;

        [ObservableProperty]
        private bool _isCreatePreOrderVisible;

        [ObservableProperty]
        private CreatePreOrderViewModel _createPreOrderVM;

        [ObservableProperty]
        private int _pendingRemindersCount;

        // Invoice Details properties
        [ObservableProperty]
        private bool _isInvoiceDetailsVisible;

        [ObservableProperty]
        private TransactionWithParty _selectedInvoice;

        [ObservableProperty]
        private ObservableCollection<TransactionItem> _selectedInvoiceItems = new();

        // Financial Summary properties
        [ObservableProperty]
        private decimal _totalBalance;

        [ObservableProperty]
        private decimal _netExposure;

        private readonly SupabaseService _supabaseService;
        private readonly IPreOrderService _preOrderService;
        private readonly ILocationService _locationService;
        private readonly IDebtService _debtService;
        private readonly IPdfGenerationService _pdfGenerationService;

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanManageCustomers => _supabaseService.HasPermission(DriverPermissionKeys.CustomersManage);
        public bool CanCollectCustomerDebt => _supabaseService.HasPermission(DriverPermissionKeys.DebtsCollectCustomer);

        private List<Profile> _allCustomersCache = new();
        private List<TransactionWithParty> _allCustomerTransactionsCache = new();
        private DateTime _lastLoadedUtc = DateTime.MinValue;
        private CancellationTokenSource? _searchDebounceCts;
        private CancellationTokenSource? _statsCts;
        private int _statsSeq;
        private string? _pendingPaymentRequestId;
        private readonly EventHandler _onCollectionRemindersClosed;
        private readonly EventHandler _onCreatePreOrderClosed;

        public CustomersViewModel(
            ICustomerService customerService, 
            SupabaseService supabaseService, 
            IPreOrderService preOrderService,
            ILocationService locationService,
            IDebtService debtService,
            IPdfGenerationService pdfGenerationService,
            CreatePreOrderViewModel createPreOrderVM,
            QuickAddClientViewModel quickAddClientVM)
        {
            _customerService = customerService;
            _supabaseService = supabaseService;
            _preOrderService = preOrderService;
            _locationService = locationService;
            _debtService = debtService;
            _pdfGenerationService = pdfGenerationService;
            
            QuickAddClientVM = quickAddClientVM;
            QuickAddClientVM.OnClientAdded = async (newClient) =>
            {
                await LoadCustomersAsync(forceRefresh: true);
            };
            QuickAddClientVM.OnClientUpdated = async (updatedClient) =>
            {
                await LoadCustomersAsync(forceRefresh: true);
            };

            CollectionRemindersVM = new CollectionRemindersViewModel(customerService, supabaseService, debtService);
            _onCollectionRemindersClosed = async (s, e) =>
            {
                IsCollectionRemindersVisible = false;
                _ = LoadPendingRemindersCountAsync();
                if (CollectionRemindersVM.AnyPaymentCollected)
                {
                    await LoadCustomersAsync(forceRefresh: true);
                }
            };
            CollectionRemindersVM.CloseRequested += _onCollectionRemindersClosed;

            CreatePreOrderVM = createPreOrderVM;
            _onCreatePreOrderClosed = (s, e) =>
            {
                IsCreatePreOrderVisible = false;
                if (SelectedCustomer != null)
                {
                    _ = LoadCustomerStatsAsync(SelectedCustomer);
                }
            };
            CreatePreOrderVM.CloseRequested += _onCreatePreOrderClosed;

            _ = LoadCustomersAsync(forceRefresh: true);
            _ = LoadPendingRemindersCountAsync();
        }

        private async Task LoadPendingRemindersCountAsync()
        {
            if (!IsAdmin)
            {
                PendingRemindersCount = 0;
                return;
            }
            try
            {
                PendingRemindersCount = await _supabaseService.Client
                    .From<CollectionReminder>()
                    .Where(x => x.Status == StoreFlow.Desktop.Models.TransactionStatus.Pending)
                    .Count(Postgrest.Constants.CountType.Exact);
            }
            catch
            {
                PendingRemindersCount = 0;
            }
        }

        [RelayCommand]
        private async Task OpenCollectionReminders()
        {
            if (!IsAdmin) return;
            IsCollectionRemindersVisible = true;
            await CollectionRemindersVM.LoadDataAsync();
        }

        partial void OnSelectedCustomerChanged(Profile value)
        {
            if (value != null)
            {
                // Fetch stats asynchronously
                _ = LoadCustomerStatsAsync(value);
            }
        }

        partial void OnPaymentAmountChanged(decimal value)
        {
            if (SelectedCustomer != null)
            {
                NewDebt = (SelectedCustomer.TotalDebt ?? 0) - value;
                IsNewDebtCredit = NewDebt < 0;
            }
        }

        private async Task LoadCustomerStatsAsync(Profile customer)
        {
            if (customer == null || string.IsNullOrWhiteSpace(customer.Id)) return;

            _statsCts?.Cancel();
            _statsCts?.Dispose();
            _statsCts = new CancellationTokenSource();
            var ct = _statsCts.Token;
            var seq = Interlocked.Increment(ref _statsSeq);

            try
            {
                var response = await _supabaseService.Client.From<TransactionWithParty>()
                    .Filter("party_id", Postgrest.Constants.Operator.Equals, customer.Id)
                    .Get();

                if (ct.IsCancellationRequested || seq != _statsSeq) return;

                var allModels = response.Models ?? new List<TransactionWithParty>();
                _allCustomerTransactionsCache = allModels
                    .Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.Sale
                             || t.Category == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn
                             || t.Category == StoreFlow.Desktop.Models.TransactionCategory.CustomerPayment)
                    .OrderByDescending(t => t.CreatedAt)
                    .ToList();

                // Strictly exclude cancelled transactions from all customer stats, payments & active invoices
                var activeSales = allModels
                    .Where(t => !t.IsCancelled && t.Category == StoreFlow.Desktop.Models.TransactionCategory.Sale)
                    .ToList();
                var activeReturns = allModels
                    .Where(t => !t.IsCancelled && t.Category == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn)
                    .ToList();
                var activeSalesAndReturns = allModels
                    .Where(t => !t.IsCancelled && (t.Category == StoreFlow.Desktop.Models.TransactionCategory.Sale
                                                 || t.Category == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn))
                    .OrderByDescending(t => t.CreatedAt)
                    .ToList();

                if (activeSalesAndReturns.Any())
                {
                    customer.PurchaseCount = activeSales.Count;
                    customer.TotalPurchasesAmount = Math.Max(0m, activeSales.Sum(x => x.TotalAmount) - activeReturns.Sum(x => x.TotalAmount));
                    customer.FirstPurchase = activeSalesAndReturns.Min(x => x.CreatedAt);
                    customer.LastPurchase = activeSalesAndReturns.Max(x => x.CreatedAt);
                }
                else
                {
                    customer.PurchaseCount = 0;
                    customer.TotalPurchasesAmount = 0m;
                    customer.FirstPurchase = null;
                    customer.LastPurchase = null;
                }

                var payments = allModels
                    .Where(t => !t.IsCancelled && t.Category == StoreFlow.Desktop.Models.TransactionCategory.CustomerPayment)
                    .OrderByDescending(t => t.CreatedAt)
                    .ToList();
                CustomerPayments = new ObservableCollection<TransactionWithParty>(payments);

                ApplyFifoInvoiceCalculations(customer, activeSalesAndReturns);
                CustomerFactures = new ObservableCollection<TransactionWithParty>(activeSalesAndReturns);

                ApplyHistoryFilters();
                OnPropertyChanged(nameof(SelectedCustomer));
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
            IEnumerable<TransactionWithParty> query = _allCustomerTransactionsCache;

            if (!ShowCancelledTransactions)
            {
                query = query.Where(t => !t.IsCancelled);
            }

            query = HistoryTypeFilter switch
            {
                "Ventes" => query.Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.Sale),
                "Paiements" => query.Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.CustomerPayment),
                "Retours" => query.Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn),
                _ => query
            };

            if (!string.IsNullOrWhiteSpace(HistorySearchQuery))
            {
                var q = HistorySearchQuery.Trim();
                query = query.Where(t =>
                    t.ShortInvoiceCode.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || (t.DriverName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (t.PaymentMethod?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (t.Notes?.Contains(q, StringComparison.OrdinalIgnoreCase) == true));
            }

            CustomerSales = new ObservableCollection<TransactionWithParty>(query.ToList());
        }

        [RelayCommand]
        private void SetHistoryTypeFilter(string filter)
        {
            HistoryTypeFilter = string.IsNullOrWhiteSpace(filter) ? "Tout" : filter;
        }

        [RelayCommand]
        private void ClearSearch()
        {
            SearchQuery = string.Empty;
        }

        [RelayCommand]
        private Task LoadCustomers() => LoadCustomersAsync(forceRefresh: false);

        public async Task LoadCustomersAsync(bool forceRefresh = true)
        {
            if (IsLoading) return;

            if (!forceRefresh && _allCustomersCache.Count > 0 && (DateTime.UtcNow - _lastLoadedUtc) < TimeSpan.FromSeconds(20))
            {
                ApplyFiltersAndSort();
                return;
            }

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var dataTask = _customerService.GetCustomersAsync();
                var initLocTask = _locationService.InitializeCacheAsync();
                await Task.WhenAll(dataTask, initLocTask);

                var data = await dataTask;
                var wilayas = await _locationService.GetWilayasAsync();
                var wilayaMap = wilayas.ToDictionary(w => w.WilayaId, w => w.WilayaNameLatin);
                var communesByWilaya = new Dictionary<int, Dictionary<int, string?>>();

                foreach (var customer in data)
                {
                    if (customer.WilayaId.HasValue && wilayaMap.TryGetValue(customer.WilayaId.Value, out var wName))
                    {
                        customer.WilayaName = wName;
                        if (customer.CommuneId.HasValue)
                        {
                            if (!communesByWilaya.TryGetValue(customer.WilayaId.Value, out var cMap))
                            {
                                var wCommunes = await _locationService.GetCommunesAsync(customer.WilayaId.Value);
                                cMap = wCommunes.ToDictionary(c => c.CommuneId, c => c.CommuneNameLatin);
                                communesByWilaya[customer.WilayaId.Value] = cMap;
                            }
                            if (cMap.TryGetValue(customer.CommuneId.Value, out var cName))
                            {
                                customer.CommuneName = cName;
                            }
                        }
                    }
                }

                _allCustomersCache = data;
                _lastLoadedUtc = DateTime.UtcNow;
                ApplyFiltersAndSort();
            }
            catch (Exception)
            {
                ErrorMessage = "Erreur lors du chargement des clients. Vérifiez votre connexion.";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void ApplyFiltersAndSort()
        {
            IEnumerable<Profile> filtered = _allCustomersCache;

            if (!string.IsNullOrWhiteSpace(SearchQuery))
            {
                var q = SearchQuery.Trim();
                filtered = filtered.Where(c =>
                    (c.Name?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (c.Phone?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (c.Address?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (c.WilayaName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (c.CommuneName?.Contains(q, StringComparison.OrdinalIgnoreCase) == true)
                    || (c.HasRealEmail && c.Email!.Contains(q, StringComparison.OrdinalIgnoreCase)));
            }

            if (ShowOnlyWithDebt)
            {
                filtered = filtered.Where(c => c.TotalDebt.HasValue && Math.Abs(c.TotalDebt.Value) > 0m);
            }

            filtered = SortOption switch
            {
                1 => filtered.OrderBy(c => c.TotalDebt ?? 0m).ThenBy(c => c.Name),
                2 => filtered.OrderByDescending(c => c.TotalDebt ?? 0m).ThenBy(c => c.Name),
                _ => filtered.OrderBy(c => c.Name)
            };

            var list = filtered.ToList();
            var oldSelectedId = SelectedCustomer?.Id;

            Customers = new ObservableCollection<Profile>(list);

            if (oldSelectedId != null)
            {
                var matched = Customers.FirstOrDefault(x => x.Id == oldSelectedId) ?? Customers.FirstOrDefault();
                if (matched != null)
                {
                    bool sameRef = ReferenceEquals(SelectedCustomer, matched);
                    SelectedCustomer = matched;
                    if (sameRef) _ = LoadCustomerStatsAsync(matched);
                }
                else
                {
                    SelectedCustomer = null;
                }
            }
            else if (Customers.Any())
            {
                SelectedCustomer = Customers.First();
            }
            else
            {
                SelectedCustomer = null;
            }

            UpdateFinancialSummaries();
        }

        [RelayCommand]
        private void Search()
        {
            ApplyFiltersAndSort();
        }

        [RelayCommand]
        private async Task RefreshData()
        {
            await LoadCustomersAsync(forceRefresh: true);
            await LoadPendingRemindersCountAsync();
            await ShowStatusTemporaryAsync("Données actualisées");
        }

        [RelayCommand]
        private void AddCustomer()
        {
            if (!CanManageCustomers)
            {
                ErrorMessage = "Permission requise : ajout de clients non autorisé.";
                return;
            }
            QuickAddClientVM.Open();
        }

        [RelayCommand]
        private void EditCustomer(Profile customer)
        {
            if (!CanManageCustomers)
            {
                ErrorMessage = "Permission requise : modification de clients non autorisée.";
                return;
            }
            if (customer == null) return;
            QuickAddClientVM.OpenForEdit(customer);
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
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors du chargement des articles de la facture.";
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
        private async Task DeleteCustomer(Profile customer)
        {
            if (!IsAdmin || customer == null) return;

            if (Math.Abs(customer.TotalDebt ?? 0m) > 0.009m)
            {
                ErrorMessage = $"Impossible de supprimer « {customer.Name} » car son solde est de {customer.TotalDebt ?? 0m:N2} DA.";
                MessageBox.Show(ErrorMessage, "Suppression impossible", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var confirm = MessageBox.Show(
                $"Voulez-vous vraiment supprimer le client « {customer.Name} » ?\nCette action est irréversible.",
                "Confirmation de suppression",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);

            if (confirm != MessageBoxResult.Yes) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                await _customerService.DeleteCustomerAsync(customer.Id);
                IsLoading = false;
                await LoadCustomersAsync(forceRefresh: true);
                await ShowStatusTemporaryAsync($"Client « {customer.Name} » supprimé.");
            }
            catch (Exception ex)
            {
                var msg = Utils.TabularImportHelper.ExtractReadableError(ex);
                if (msg.Contains("23503") || msg.Contains("foreign key", StringComparison.OrdinalIgnoreCase))
                {
                    ErrorMessage = "Impossible de supprimer ce client car il possède des transactions ou bons liés.";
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
            if (Customers == null) return;
            TotalBalance = Customers.Sum(c => c.TotalDebt ?? 0m);
            NetExposure = TotalBalance;
        }

        [RelayCommand]
        private void OpenPaymentOverlay()
        {
            if (!CanCollectCustomerDebt)
            {
                ErrorMessage = "Permission requise : encaissement des créances clients non autorisé.";
                return;
            }
            if (SelectedCustomer == null)
            {
                ErrorMessage = "Veuillez sélectionner un client.";
                return;
            }

            _pendingPaymentRequestId = null;
            PaymentAmount = 0;
            PaymentMethod = "Espèces";
            PaymentDate = DateTime.Today;
            PaymentNotes = string.Empty;
            PaymentErrorMessage = string.Empty;
            NewDebt = SelectedCustomer.TotalDebt ?? 0;
            IsNewDebtCredit = NewDebt < 0;
            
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
            if (IsLoading || SelectedCustomer == null) return;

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
                var customerId = SelectedCustomer.Id;
                _pendingPaymentRequestId ??= Guid.NewGuid().ToString("N");

                var (success, message) = await _debtService.ProcessPaymentAllocationAsync(
                    customerId,
                    "customer",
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
                await LoadCustomersAsync(forceRefresh: true);

                var updatedDebt = SelectedCustomer?.TotalDebt ?? 0m;
                await ShowStatusTemporaryAsync($"Paiement de {amount:N2} DA enregistré. Nouveau solde : {updatedDebt:N2} DA");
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

        [RelayCommand]
        private async Task ExportCustomerStatementPdfAsync()
        {
            if (SelectedCustomer == null) return;
            ErrorMessage = string.Empty;

            try
            {
                IsLoading = true;
                var activeTx = _allCustomerTransactionsCache.Where(t => !t.IsCancelled).ToList();
                var activeInv = CustomerFactures.Where(t => !t.IsCancelled).ToList();
                var path = await _pdfGenerationService.GenerateCustomerStatementPdfAsync(SelectedCustomer, activeTx, activeInv);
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
        private async Task ExportCustomerStatementExcelAsync()
        {
            if (SelectedCustomer == null) return;
            ErrorMessage = string.Empty;

            try
            {
                var safeName = string.Join("_", (SelectedCustomer.Name ?? "Client").Split(Path.GetInvalidFileNameChars()));
                var dialog = new SaveFileDialog
                {
                    Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                    DefaultExt = ".xlsx",
                    FileName = $"Releve_{safeName}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                    Title = "Exporter le relevé de compte client (Excel)"
                };

                if (dialog.ShowDialog() != true) return;

                Utils.TabularImportHelper.ExportPartyStatementToExcel(dialog.FileName, isSupplier: false, SelectedCustomer, _allCustomerTransactionsCache);

                await ShowStatusTemporaryAsync($"Relevé Excel enregistré : {Path.GetFileName(dialog.FileName)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export du relevé Excel : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur Excel", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private async Task ImportCustomers()
        {
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            var dialog = new OpenFileDialog
            {
                Filter = "Fichiers Excel (*.xlsx;*.xlsm)|*.xlsx;*.xlsm|Fichiers CSV (*.csv)|*.csv|Tous les fichiers (*.*)|*.*",
                Title = "Importer des clients (Excel)"
            };

            if (dialog.ShowDialog() != true) return;

            try
            {
                IsLoading = true;
                var rows = Utils.TabularImportHelper.ReadTabularRows(dialog.FileName);

                if (rows.Count < 2)
                {
                    ErrorMessage = "Le fichier est vide ou ne contient aucune ligne client.";
                    MessageBox.Show(ErrorMessage, "Import Clients", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                // Locate the header row within the first few rows (handles Excel files with an optional title row)
                int headerRowIndex = -1;
                Dictionary<string, int> colMap = new(StringComparer.OrdinalIgnoreCase);
                for (int r = 0; r < Math.Min(5, rows.Count); r++)
                {
                    var candidate = MapCustomerCsvColumns(rows[r]);
                    if (candidate.ContainsKey("name"))
                    {
                        headerRowIndex = r;
                        colMap = candidate;
                        break;
                    }
                }

                if (headerRowIndex < 0)
                {
                    ErrorMessage = "Colonne 'Nom' introuvable. En-têtes attendus : Nom | Téléphone | Email | Adresse | Wilaya | Commune | Solde (DZD)";
                    MessageBox.Show(ErrorMessage, "Format Excel invalide", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                var existingCustomers = await _customerService.GetCustomersAsync();
                var wilayas = await _locationService.GetWilayasAsync();
                var communesByWilaya = new Dictionary<int, List<Commune>>();

                var existingNames = new HashSet<string>(
                    existingCustomers.Where(c => !string.IsNullOrWhiteSpace(c.Name))
                        .Select(c => c.Name!.Trim().ToLowerInvariant()));
                var existingPhones = new HashSet<string>(
                    existingCustomers.Select(c => NormalizePhone(c.Phone))
                        .Where(p => !string.IsNullOrEmpty(p)));

                var toInsert = new List<Profile>();
                int skippedDuplicates = 0;
                int invalidRows = 0;

                for (int i = headerRowIndex + 1; i < rows.Count; i++)
                {
                    var cols = rows[i];
                    if (cols.All(string.IsNullOrWhiteSpace)) continue;

                    string name = GetCsvCell(cols, colMap["name"]);
                    if (string.IsNullOrWhiteSpace(name))
                    {
                        invalidRows++;
                        continue;
                    }

                    string phone = colMap.TryGetValue("phone", out int phoneIdx) ? GetCsvCell(cols, phoneIdx) : string.Empty;
                    string normName = name.Trim().ToLowerInvariant();
                    string normPhone = NormalizePhone(phone);

                    if (existingNames.Contains(normName) || (!string.IsNullOrEmpty(normPhone) && existingPhones.Contains(normPhone)))
                    {
                        skippedDuplicates++;
                        continue;
                    }

                    string email = colMap.TryGetValue("email", out int emailIdx) ? GetCsvCell(cols, emailIdx) : string.Empty;
                    string address = colMap.TryGetValue("address", out int addrIdx) ? GetCsvCell(cols, addrIdx) : string.Empty;
                    string wilayaRaw = colMap.TryGetValue("wilaya", out int wilayaIdx) ? GetCsvCell(cols, wilayaIdx) : string.Empty;
                    string communeRaw = colMap.TryGetValue("commune", out int communeIdx) ? GetCsvCell(cols, communeIdx) : string.Empty;
                    string debtRaw = colMap.TryGetValue("debt", out int debtIdx) ? GetCsvCell(cols, debtIdx) : string.Empty;

                    int? wilayaId = ResolveWilayaId(wilayaRaw, wilayas);
                    int? communeId = null;
                    if (wilayaId.HasValue && !string.IsNullOrWhiteSpace(communeRaw))
                    {
                        if (!communesByWilaya.TryGetValue(wilayaId.Value, out var wCommunes))
                        {
                            wCommunes = await _locationService.GetCommunesAsync(wilayaId.Value);
                            communesByWilaya[wilayaId.Value] = wCommunes;
                        }
                        communeId = ResolveCommuneId(communeRaw, wCommunes);
                    }

                    decimal totalDebt = IsAdmin ? ParseFlexibleDecimal(debtRaw) : 0m;
                    string safeEmail = string.IsNullOrWhiteSpace(email)
                        ? $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int"
                        : email.Trim();

                    toInsert.Add(new Profile
                    {
                        Id = Guid.NewGuid().ToString(),
                        Name = name.Trim(),
                        Phone = string.IsNullOrWhiteSpace(phone) ? null : phone.Trim(),
                        Email = safeEmail,
                        Address = string.IsNullOrWhiteSpace(address) ? null : address.Trim(),
                        WilayaId = wilayaId,
                        CommuneId = communeId,
                        TotalDebt = totalDebt,
                        Role = "customer",
                        CreatedAt = DateTime.UtcNow
                    });

                    existingNames.Add(normName);
                    if (!string.IsNullOrEmpty(normPhone)) existingPhones.Add(normPhone);
                }

                if (toInsert.Count == 0)
                {
                    MessageBox.Show(
                        $"Aucun nouveau client à importer.\n• Doublons ignorés : {skippedDuplicates}\n• Lignes invalides (sans nom) : {invalidRows}",
                        "Import Clients",
                        MessageBoxButton.OK,
                        MessageBoxImage.Information);
                    return;
                }

                var confirm = MessageBox.Show(
                    $"Prêt à importer {toInsert.Count} nouveau(x) client(s) :\n" +
                    $"• Nouveaux clients : {toInsert.Count}\n" +
                    $"• Doublons ignorés : {skippedDuplicates}\n" +
                    $"• Lignes invalides ignorées : {invalidRows}\n\nConfirmer l'import ?",
                    "Confirmation Import Clients",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Question);

                if (confirm != MessageBoxResult.Yes) return;

                int inserted = await _customerService.BulkAddCustomersAsync(toInsert);
                IsLoading = false; // Allow LoadCustomers to run cleanly
                await LoadCustomersAsync(forceRefresh: true);

                await ShowStatusTemporaryAsync(
                    $"Import Excel terminé : {inserted} client(s) ajouté(s)" +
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
        private async Task ExportCustomers()
        {
            ErrorMessage = string.Empty;

            if (Customers == null || Customers.Count == 0)
            {
                ErrorMessage = "Aucun client à exporter.";
                return;
            }

            try
            {
                var dialog = new SaveFileDialog
                {
                    Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                    DefaultExt = ".xlsx",
                    FileName = $"Clients_StoreFlow_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                    Title = "Exporter la liste des clients (Excel)"
                };

                if (dialog.ShowDialog() != true) return;

                ExportCustomersToExcel(dialog.FileName, Customers);
                await ShowStatusTemporaryAsync($"Export Excel ({Customers.Count} client(s)) réussi : {Path.GetFileName(dialog.FileName)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export : {ex.Message}";
                MessageBox.Show(ErrorMessage, "Erreur Export", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        public static void ExportCustomersToExcel(string filePath, IEnumerable<Profile> customers)
        {
            using var workbook = new XLWorkbook();
            var ws = workbook.Worksheets.Add("Clients");

            string[] headers = { "Nom", "Téléphone", "Email", "Adresse", "Wilaya", "Commune", "Solde (DZD)" };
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
            foreach (var c in customers)
            {
                ws.Cell(row, 1).Value = c.Name ?? string.Empty;

                // Explicitly format Phone as text so leading zeros (0550...) are preserved in Excel
                var phoneCell = ws.Cell(row, 2);
                phoneCell.Style.NumberFormat.Format = "@";
                phoneCell.Value = c.Phone ?? string.Empty;

                ws.Cell(row, 3).Value = c.Email ?? string.Empty;
                ws.Cell(row, 4).Value = c.Address ?? string.Empty;
                ws.Cell(row, 5).Value = c.WilayaName ?? (c.WilayaId?.ToString(CultureInfo.InvariantCulture) ?? string.Empty);
                ws.Cell(row, 6).Value = c.CommuneName ?? (c.CommuneId?.ToString(CultureInfo.InvariantCulture) ?? string.Empty);

                decimal debt = c.TotalDebt ?? 0m;
                var debtCell = ws.Cell(row, 7);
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
            catch
            {
                ws.Column(1).Width = 28;
                ws.Column(2).Width = 18;
                ws.Column(3).Width = 30;
                ws.Column(4).Width = 32;
                ws.Column(5).Width = 18;
                ws.Column(6).Width = 20;
                ws.Column(7).Width = 16;
            }

            workbook.SaveAs(filePath);
        }

        public static List<List<string>> ReadTabularRows(string filePath)
            => Utils.TabularImportHelper.ReadTabularRows(filePath);

        private async Task ShowStatusTemporaryAsync(string message)
        {
            StatusMessage = message;
            await Task.Delay(4500);
            if (StatusMessage == message)
            {
                StatusMessage = string.Empty;
            }
        }

        public static string EscapeCsv(string value)
            => Utils.TabularImportHelper.EscapeCsv(value);

        public static char DetectCsvDelimiter(string headerLine)
            => Utils.TabularImportHelper.DetectCsvDelimiter(headerLine);

        public static List<string> ParseCsvLine(string line, char delimiter)
            => Utils.TabularImportHelper.ParseCsvLine(line, delimiter);

        public static Dictionary<string, int> MapCustomerCsvColumns(List<string> headers)
            => Utils.TabularImportHelper.MapPartyCsvColumns(headers);

        private static string GetCsvCell(List<string> cols, int index)
            => Utils.TabularImportHelper.GetCell(cols, index);

        private static string NormalizePhone(string? phone)
            => Utils.TabularImportHelper.NormalizePhone(phone);

        private static int? ResolveWilayaId(string raw, List<Wilaya> wilayas)
            => Utils.TabularImportHelper.ResolveWilayaId(raw, wilayas);

        private static int? ResolveCommuneId(string raw, List<Commune> communes)
            => Utils.TabularImportHelper.ResolveCommuneId(raw, communes);

        public static decimal ParseFlexibleDecimal(string raw)
            => Utils.TabularImportHelper.ParseFlexibleDecimal(raw);
        private void ApplyFifoInvoiceCalculations(Profile customer, List<TransactionWithParty> salesList)
        {
            foreach (var invoice in salesList.Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.Sale))
            {
                invoice.CalculatedPaidAmount = invoice.AmountPaid;
                
                if (invoice.CalculatedPaidAmount >= invoice.TotalAmount)
                {
                    invoice.CalculatedStatus = "Payée";
                }
                else if (invoice.CalculatedPaidAmount > 0)
                {
                    invoice.CalculatedStatus = "Partiellement payée";
                }
                else
                {
                    invoice.CalculatedStatus = "Non payée";
                }
            }

            foreach (var ret in salesList.Where(t => t.Category == StoreFlow.Desktop.Models.TransactionCategory.SaleReturn))
            {
                ret.CalculatedPaidAmount = 0;
                ret.CalculatedStatus = "Retour";
            }
        }

        [RelayCommand]
        private async Task OpenCreateDevis()
        {
            if (SelectedCustomer == null)
            {
                ErrorMessage = "Veuillez sélectionner un client d'abord.";
                return;
            }
            IsCreatePreOrderVisible = true;
            await CreatePreOrderVM.InitializeAsync("devis", SelectedCustomer);
        }

        [RelayCommand]
        private async Task ChangeDevisStatus(PreOrder devis)
        {
            if (IsLoading || devis == null) return;
            ErrorMessage = string.Empty;
            IsLoading = true;
            try
            {
                if (devis.Status == "Brouillon") await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Envoyé");
                else if (devis.Status == "Envoyé") await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Confirmé");

                await LoadCustomerStatsAsync(SelectedCustomer);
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
        private async Task MarkDevisRefused(PreOrder devis)
        {
            if (IsLoading || devis == null) return;
            ErrorMessage = string.Empty;
            IsLoading = true;
            try
            {
                await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Refusé");
                await LoadCustomerStatsAsync(SelectedCustomer);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du refus de la proforma : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ConvertDevis(PreOrder devis)
        {
            if (devis == null) return;

            if (devis.IsConverted)
            {
                ErrorMessage = "Cette facture proforma a déjà été convertie.";
                return;
            }

            IsLoading = true;
            try
            {
                var items = devis.Items != null && devis.Items.Count > 0
                    ? devis.Items
                    : await _preOrderService.GetPreOrderItemsAsync(devis.Id!);
                var ws = await _preOrderService.GetPreOrdersWorkspaceAsync("devis", "Tous", null, null, null, null, 1, 1);

                devis.PartyName ??= SelectedCustomer?.Name;
                devis.PartyDebt = SelectedCustomer?.TotalDebt ?? devis.PartyDebt;

                IsLoading = false;
                var dlgVm = new ViewModels.ConvertPreOrderViewModel(_preOrderService, devis, items, ws.Products, ws.OpenRegisters);
                var win = new Views.ConvertPreOrderWindow(dlgVm);
                if (System.Windows.Application.Current?.MainWindow != null && System.Windows.Application.Current.MainWindow.IsVisible)
                    win.Owner = System.Windows.Application.Current.MainWindow;

                if (win.ShowDialog() == true && win.ConversionResult != null)
                {
                    System.Windows.MessageBox.Show(
                        $"Facture Proforma {win.ConversionResult.DocRef} convertie en facture {win.ConversionResult.TxDocRef} avec succès.",
                        "Conversion réussie", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    await LoadCustomersAsync(forceRefresh: true);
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

        public void Dispose()
        {
            CollectionRemindersVM.CloseRequested -= _onCollectionRemindersClosed;
            CreatePreOrderVM.CloseRequested -= _onCreatePreOrderClosed;
            QuickAddClientVM.OnClientAdded = null;
            QuickAddClientVM.OnClientUpdated = null;
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            _statsCts?.Cancel();
            _statsCts?.Dispose();
        }
    }
}
