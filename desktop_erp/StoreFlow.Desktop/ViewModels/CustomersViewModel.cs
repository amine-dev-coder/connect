using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Input;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CustomersViewModel : ObservableObject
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
        private ObservableCollection<PreOrder> _customerDevis = new();

        [ObservableProperty]
        private ObservableCollection<Order> _customerInvoices = new();

        [ObservableProperty]
        private string _searchQuery;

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
        private decimal _totalChecks;

        [ObservableProperty]
        private decimal _netExposure;

        private readonly SupabaseService _supabaseService;
        private readonly IPreOrderService _preOrderService;

        public CustomersViewModel(
            ICustomerService customerService, 
            SupabaseService supabaseService, 
            IPreOrderService preOrderService,
            CreatePreOrderViewModel createPreOrderVM,
            QuickAddClientViewModel quickAddClientVM)
        {
            _customerService = customerService;
            _supabaseService = supabaseService;
            _preOrderService = preOrderService;
            
            QuickAddClientVM = quickAddClientVM;
            QuickAddClientVM.OnClientAdded = async (newClient) =>
            {
                await LoadCustomers();
            };
            QuickAddClientVM.OnClientUpdated = async (updatedClient) =>
            {
                await LoadCustomers();
            };

            CollectionRemindersVM = new CollectionRemindersViewModel(customerService, supabaseService);
            CollectionRemindersVM.CloseRequested += (s, e) => 
            {
                IsCollectionRemindersVisible = false;
                _ = LoadPendingRemindersCountAsync(); // Refresh count on close
            };

            CreatePreOrderVM = createPreOrderVM;
            CreatePreOrderVM.CloseRequested += (s, e) => 
            {
                IsCreatePreOrderVisible = false;
                if (SelectedCustomer != null)
                {
                    _ = LoadCustomerStatsAsync(SelectedCustomer); // Refresh devis list
                }
            };

            LoadCustomersCommand.Execute(null);
            _ = LoadPendingRemindersCountAsync();
        }

        private async Task LoadPendingRemindersCountAsync()
        {
            try
            {
                var response = await _supabaseService.Client
                    .From<CollectionReminder>()
                    .Where(x => x.Status == "pending")
                    .Get();
                PendingRemindersCount = response.Models.Count;
            }
            catch
            {
                PendingRemindersCount = 0;
            }
        }

        [RelayCommand]
        private async Task OpenCollectionReminders()
        {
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
            try
            {
                if (Guid.TryParse(customer.Id, out Guid customerGuid))
                {
                    var response = await _supabaseService.Client.From<TransactionWithParty>()
                        .Where(x => x.PartyId == customerGuid)
                        .Get();

                    // Only consider sales or purchases (depending on role) for "Total purchases"
                    // If we want all transactions, we can just use response.Models.
                    // But typically "achats" means "sales" to this customer from the store's perspective.
                    var sales = response.Models.Where(t => t.Category == "sale" || t.Category == "sale_return").ToList();
                    var actualSales = response.Models.Where(t => t.Category == "sale").ToList();
                    var returns = response.Models.Where(t => t.Category == "sale_return").ToList();

                    if (sales.Any())
                    {
                        customer.PurchaseCount = actualSales.Count;
                        customer.TotalPurchasesAmount = actualSales.Sum(x => x.TotalAmount) - returns.Sum(x => x.TotalAmount);
                        customer.FirstPurchase = sales.Min(x => x.CreatedAt);
                        customer.LastPurchase = sales.Max(x => x.CreatedAt);
                    }
                    else
                    {
                        customer.PurchaseCount = 0;
                        customer.TotalPurchasesAmount = 0;
                        customer.FirstPurchase = null;
                        customer.LastPurchase = null;
                    }

                    var payments = response.Models
                        .Where(t => t.Category == "customer_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    CustomerPayments = new ObservableCollection<TransactionWithParty>(payments);
                    
                    var allTransactions = response.Models
                        .Where(t => t.Category == "sale" || t.Category == "sale_return" || t.Category == "customer_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    CustomerSales = new ObservableCollection<TransactionWithParty>(allTransactions);

                    var factures = response.Models
                        .Where(t => t.Category == "sale" || t.Category == "sale_return")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    ApplyFifoInvoiceCalculations(customer, factures);
                    CustomerFactures = new ObservableCollection<TransactionWithParty>(factures);

                    // Load Orders (Factures)
                    var ordersResponse = await _supabaseService.Client.From<Order>()
                        .Where(x => x.CustomerId == customer.Id)
                        .Get();
                    CustomerInvoices = new ObservableCollection<Order>(ordersResponse.Models.OrderByDescending(o => o.CreatedAt));
                }
                else
                {
                    // Fallback if ID is not a Guid
                    var response = await _supabaseService.Client.From<TransactionWithParty>()
                        .Filter("party_id", Postgrest.Constants.Operator.Equals, customer.Id)
                        .Get();
                    
                    var sales = response.Models.Where(t => t.Category == "sale" || t.Category == "sale_return").ToList();
                    var actualSales = response.Models.Where(t => t.Category == "sale").ToList();
                    var returns = response.Models.Where(t => t.Category == "sale_return").ToList();

                    if (sales.Any())
                    {
                        customer.PurchaseCount = actualSales.Count;
                        customer.TotalPurchasesAmount = actualSales.Sum(x => x.TotalAmount) - returns.Sum(x => x.TotalAmount);
                        customer.FirstPurchase = sales.Min(x => x.CreatedAt);
                        customer.LastPurchase = sales.Max(x => x.CreatedAt);
                    }
                    else
                    {
                        customer.PurchaseCount = 0;
                        customer.TotalPurchasesAmount = 0;
                        customer.FirstPurchase = null;
                        customer.LastPurchase = null;
                    }

                    var payments = response.Models
                        .Where(t => t.Category == "customer_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    CustomerPayments = new ObservableCollection<TransactionWithParty>(payments);
                    
                    var allTransactions = response.Models
                        .Where(t => t.Category == "sale" || t.Category == "sale_return" || t.Category == "customer_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    CustomerSales = new ObservableCollection<TransactionWithParty>(allTransactions);

                    var factures = response.Models
                        .Where(t => t.Category == "sale" || t.Category == "sale_return")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    ApplyFifoInvoiceCalculations(customer, factures);
                    CustomerFactures = new ObservableCollection<TransactionWithParty>(factures);

                    // Load Orders (Factures)
                    var ordersResponse = await _supabaseService.Client.From<Order>()
                        .Filter("customer_id", Postgrest.Constants.Operator.Equals, customer.Id)
                        .Get();
                    CustomerInvoices = new ObservableCollection<Order>(ordersResponse.Models.OrderByDescending(o => o.CreatedAt));
                }

                // Load Devis
                var devis = await _preOrderService.GetPreOrdersAsync("devis", customer.Id);
                CustomerDevis = new ObservableCollection<PreOrder>(devis);

                // Force UI update for the selected customer by raising PropertyChanged on SelectedCustomer
                OnPropertyChanged(nameof(SelectedCustomer));
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des statistiques : {ex.Message}";
            }
        }

        [RelayCommand]
        private async Task LoadCustomers()
        {
            if (IsLoading) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var data = await _customerService.GetCustomersAsync(SearchQuery);
                
                // Preserve selection if possible
                var oldSelectedId = SelectedCustomer?.Id;

                Customers = new ObservableCollection<Profile>(data);
                
                if (oldSelectedId != null)
                {
                    SelectedCustomer = Customers.FirstOrDefault(x => x.Id == oldSelectedId) ?? Customers.FirstOrDefault();
                }
                else if (Customers.Any())
                {
                    SelectedCustomer = Customers.First();
                }

                UpdateFinancialSummaries();
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors du chargement des clients. Vérifiez votre connexion.";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task Search()
        {
            await LoadCustomers();
        }

        [RelayCommand]
        private async Task RefreshData()
        {
            await LoadCustomers();
            StatusMessage = "Données actualisées";
            await Task.Delay(3000); // Show message for 3 seconds
            StatusMessage = string.Empty;
        }

        [RelayCommand]
        private void AddCustomer()
        {
            QuickAddClientVM.Open();
        }

        [RelayCommand]
        private void EditCustomer(Profile customer)
        {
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
            if (customer == null) return;
            // In a real app, show confirmation dialog first
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                await _customerService.DeleteCustomerAsync(customer.Id);
                await LoadCustomers();
            }
            catch (Exception ex)
            {
                // Specifically handle Foreign Key violations which contain "23503" or "foreign key" in Postgres
                if (ex.Message.Contains("23503") || ex.Message.ToLower().Contains("foreign key") || ex.Message.ToLower().Contains("violates foreign key"))
                {
                    ErrorMessage = "Impossible de supprimer ce client car il possède des transactions liées.";
                }
                else
                {
                    ErrorMessage = $"Erreur lors de la suppression : {ex.Message}";
                }
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void UpdateFinancialSummaries()
        {
            if (Customers == null) return;
            TotalBalance = Customers.Sum(c => c.TotalDebt ?? 0);
            TotalChecks = 0;
            NetExposure = TotalBalance;
        }

        [RelayCommand]
        private void OpenPaymentOverlay()
        {
            if (SelectedCustomer == null)
            {
                ErrorMessage = "Veuillez sélectionner un client.";
                return;
            }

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
            IsPaymentOverlayVisible = false;
            PaymentErrorMessage = string.Empty;
        }

        [RelayCommand]
        private async Task SavePayment()
        {
            if (SelectedCustomer == null) return;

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

            try
            {
                IsLoading = true;

                var transaction = new Transaction
                {
                    Id = Guid.NewGuid().ToString(),
                    Category = "customer_payment",
                    PartyId = SelectedCustomer.Id,
                    PartyType = "customer",
                    TotalAmount = PaymentAmount, // Positive amount to reduce debt correctly
                    AmountPaid = PaymentAmount,
                    DebtBefore = SelectedCustomer.TotalDebt ?? 0,
                    DebtAfter = (SelectedCustomer.TotalDebt ?? 0) - PaymentAmount,
                    PaymentMethod = PaymentMethod,
                    CreatedAt = PaymentDate.Date == DateTime.Today 
                        ? DateTime.UtcNow 
                        : DateTime.SpecifyKind(PaymentDate.Date, DateTimeKind.Local).Add(DateTime.Now.TimeOfDay).ToUniversalTime(),
                    Notes = PaymentNotes,
                    CreatedBy = _supabaseService.Client.Auth.CurrentUser?.Id // Satisfies RLS policy
                };

                var response = await _supabaseService.Client.From<Transaction>().Insert(transaction);

                // Success
                IsPaymentOverlayVisible = false;
                
                // Fetch fresh profile to fix the caching bug
                var freshCustomer = await _supabaseService.Client.From<Profile>().Filter("id", Postgrest.Constants.Operator.Equals, SelectedCustomer.Id).Single();
                if (freshCustomer != null)
                {
                    SelectedCustomer.TotalDebt = freshCustomer.TotalDebt;
                }

                StatusMessage = $"Paiement de {PaymentAmount:N2} DA enregistré. Nouveau solde: {((SelectedCustomer.TotalDebt ?? 0)):N2} DA";
                
                // Refresh customer stats to update UI
                await LoadCustomerStatsAsync(SelectedCustomer);
                
                // Clear message after delay
                _ = Task.Run(async () => 
                {
                    await Task.Delay(5000);
                    StatusMessage = string.Empty;
                });
            }
            catch (Exception ex)
            {
                PaymentErrorMessage = $"Erreur: Impossible d'enregistrer le paiement. Veuillez réessayer. Détails: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ImportCustomers()
        {
            StatusMessage = "Fonction d'import à venir.";
            await Task.Delay(3000);
            StatusMessage = string.Empty;
        }

        [RelayCommand]
        private async Task ExportCustomers()
        {
            StatusMessage = "Fonction d'export à venir.";
            await Task.Delay(3000);
            StatusMessage = string.Empty;
        }
        private void ApplyFifoInvoiceCalculations(Profile customer, List<TransactionWithParty> salesList)
        {
            foreach (var invoice in salesList.Where(t => t.Category == "sale"))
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

            foreach (var ret in salesList.Where(t => t.Category == "sale_return"))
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
            if (devis == null) return;
            
            // In a real UI, you might open a dialog to select the status.
            // For now, we will just cycle through a few or set it based on a parameter.
            // A common action is "Marquer comme Envoyé" or "Marquer comme Confirmé"
            if (devis.Status == "Brouillon") await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Envoyé");
            else if (devis.Status == "Envoyé") await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Confirmé");
            
            await LoadCustomerStatsAsync(SelectedCustomer);
        }

        [RelayCommand]
        private async Task MarkDevisRefused(PreOrder devis)
        {
            if (devis == null) return;
            await _preOrderService.UpdatePreOrderStatusAsync(devis.Id, "Refusé");
            await LoadCustomerStatsAsync(SelectedCustomer);
        }

        [RelayCommand]
        private async Task ConvertDevis(PreOrder devis)
        {
            if (devis == null) return;
            
            if (devis.Status != "Confirmé")
            {
                ErrorMessage = "Seul un devis Confirmé peut être converti en facture.";
                return;
            }

            // Verify stock (Warning only as requested)
            var items = await _preOrderService.GetPreOrderItemsAsync(devis.Id);
            bool stockWarning = false;
            foreach (var item in items)
            {
                if (Guid.TryParse(item.ProductId, out Guid productIdGuid))
                {
                    var productResp = await _supabaseService.Client.From<Product>().Where(p => p.Id == productIdGuid).Get();
                    var product = productResp.Models.FirstOrDefault();
                    if (product != null && (product.StockActuel ?? 0) < item.Quantity)
                    {
                        stockWarning = true;
                        break;
                    }
                }
            }

            if (stockWarning)
            {
                // In a real UI we would show a Yes/No dialog. WPF MessageBox is used here for simplicity.
                var result = System.Windows.MessageBox.Show(
                    "Attention : Le stock est insuffisant pour un ou plusieurs produits de ce devis.\nVoulez-vous quand même procéder à la conversion ?", 
                    "Stock Insuffisant", 
                    System.Windows.MessageBoxButton.YesNo, 
                    System.Windows.MessageBoxImage.Warning);
                    
                if (result == System.Windows.MessageBoxResult.No)
                    return;
            }

            IsLoading = true;
            try
            {
                var result = await _preOrderService.ConvertToTransactionAsync(devis.Id, _supabaseService.Client.Auth.CurrentUser?.Id);
                if (result.Success)
                {
                    System.Windows.MessageBox.Show(result.Message, "Succès", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    await LoadCustomerStatsAsync(SelectedCustomer);
                }
                else
                {
                    ErrorMessage = result.Message;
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
    }
}
