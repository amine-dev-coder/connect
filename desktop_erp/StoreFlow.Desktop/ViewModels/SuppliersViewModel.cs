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
    public partial class SuppliersViewModel : ObservableObject
    {
        private readonly ISupplierService _supplierService;

        [ObservableProperty]
        private ObservableCollection<Profile> _suppliers = new();

        [ObservableProperty]
        private Profile _selectedSupplier;

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierPayments = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierTransactions = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierInvoices = new();

        [ObservableProperty]
        private ObservableCollection<PreOrder> _supplierBonsDeCommande = new();

        [ObservableProperty]
        private string _searchQuery;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage;

        [ObservableProperty]
        private string _statusMessage;

        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }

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
        private string _paymentErrorMessage;

        // Exclusive Payment properties
        [ObservableProperty]
        private bool _isExclusivePaymentVisible;

        [ObservableProperty]
        private decimal _exclusivePaymentAmount;

        [ObservableProperty]
        private string _exclusivePaymentMethod;

        [ObservableProperty]
        private string _exclusivePaymentErrorMessage;

        // Financial Summary properties
        [ObservableProperty]
        private decimal _totalBalance;

        private readonly SupabaseService _supabaseService;
        private readonly IPreOrderService _preOrderService;
        private readonly ITransactionService _transactionService;

        public SuppliersViewModel(
            ISupplierService supplierService, 
            SupabaseService supabaseService, 
            IPreOrderService preOrderService, 
            ITransactionService transactionService,
            CreatePreOrderViewModel createPreOrderVM,
            QuickAddSupplierViewModel quickAddSupplierVM)
        {
            _supplierService = supplierService;
            _supabaseService = supabaseService;
            _preOrderService = preOrderService;
            _transactionService = transactionService;
            
            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = async (newSupplier) =>
            {
                await LoadSuppliers();
            };
            QuickAddSupplierVM.OnSupplierUpdated = async (updatedSupplier) =>
            {
                await LoadSuppliers();
            };

            // Note: We need ICustomerService for CollectionRemindersVM. 
            // In a real app we'd inject it into SuppliersViewModel, but we can resolve it from the Host.
            var customerService = App.AppHost.Services.GetRequiredService<ICustomerService>();
            CollectionRemindersVM = new CollectionRemindersViewModel(customerService, supabaseService);
            CollectionRemindersVM.CloseRequested += (s, e) => 
            {
                IsCollectionRemindersVisible = false;
                _ = LoadPendingRemindersCountAsync();
            };

            CreatePreOrderVM = createPreOrderVM;
            CreatePreOrderVM.CloseRequested += (s, e) => 
            {
                IsCreatePreOrderVisible = false;
                if (SelectedSupplier != null)
                {
                    _ = LoadSupplierStatsAsync(SelectedSupplier);
                }
            };

            LoadSuppliersCommand.Execute(null);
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

        partial void OnSelectedSupplierChanged(Profile value)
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
                NewDebt = (SelectedSupplier.TotalDebt ?? 0) - value;
                IsNewDebtCredit = NewDebt < 0;
            }
        }

        private async Task LoadSupplierStatsAsync(Profile supplier)
        {
            try
            {
                if (Guid.TryParse(supplier.Id, out Guid supplierGuid))
                {
                    var response = await _supabaseService.Client.From<TransactionWithParty>()
                        .Where(x => x.PartyId == supplierGuid)
                        .Get();

                    var purchases = response.Models.Where(t => t.Category == "purchase" || t.Category == "purchase_return").ToList();

                    if (purchases.Any())
                    {
                        supplier.PurchaseCount = purchases.Count;
                        supplier.TotalPurchasesAmount = purchases.Sum(x => x.TotalAmount);
                        supplier.FirstPurchase = purchases.Min(x => x.CreatedAt);
                        supplier.LastPurchase = purchases.Max(x => x.CreatedAt);
                    }
                    else
                    {
                        supplier.PurchaseCount = 0;
                        supplier.TotalPurchasesAmount = 0;
                        supplier.FirstPurchase = null;
                        supplier.LastPurchase = null;
                    }

                    var payments = response.Models
                        .Where(t => t.Category == "supplier_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();

                    SupplierPayments = new ObservableCollection<TransactionWithParty>(payments);
                    
                    var allTransactions = response.Models
                        .Where(t => t.Category == "purchase" || t.Category == "purchase_return" || t.Category == "supplier_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                    
                    SupplierTransactions = new ObservableCollection<TransactionWithParty>(allTransactions);
                    
                    // Apply FIFO allocation logic for invoice statuses
                    ApplyFifoInvoiceCalculations(supplier, purchases);
                    
                    // Invoices can be a subset of purchases if no specific order model exists for suppliers
                    SupplierInvoices = new ObservableCollection<TransactionWithParty>(purchases.OrderByDescending(t => t.CreatedAt));
                }
                else
                {
                    var response = await _supabaseService.Client.From<TransactionWithParty>()
                        .Filter("party_id", Postgrest.Constants.Operator.Equals, supplier.Id)
                        .Get();
                    
                    var purchases = response.Models.Where(t => t.Category == "purchase" || t.Category == "purchase_return").ToList();

                    if (purchases.Any())
                    {
                        supplier.PurchaseCount = purchases.Count;
                        supplier.TotalPurchasesAmount = purchases.Sum(x => x.TotalAmount);
                        supplier.FirstPurchase = purchases.Min(x => x.CreatedAt);
                        supplier.LastPurchase = purchases.Max(x => x.CreatedAt);
                    }
                    else
                    {
                        supplier.PurchaseCount = 0;
                        supplier.TotalPurchasesAmount = 0;
                        supplier.FirstPurchase = null;
                        supplier.LastPurchase = null;
                    }

                    var payments = response.Models
                        .Where(t => t.Category == "supplier_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();

                    SupplierPayments = new ObservableCollection<TransactionWithParty>(payments);
                    
                    var allTransactions = response.Models
                        .Where(t => t.Category == "purchase" || t.Category == "purchase_return" || t.Category == "supplier_payment")
                        .OrderByDescending(t => t.CreatedAt)
                        .ToList();
                        
                    SupplierTransactions = new ObservableCollection<TransactionWithParty>(allTransactions);
                    
                    // Apply FIFO allocation logic for invoice statuses
                    ApplyFifoInvoiceCalculations(supplier, purchases);

                    SupplierInvoices = new ObservableCollection<TransactionWithParty>(purchases.OrderByDescending(t => t.CreatedAt));
                }

                var bons = await _preOrderService.GetPreOrdersAsync("bon_commande", supplier.Id);
                SupplierBonsDeCommande = new ObservableCollection<PreOrder>(bons);

                OnPropertyChanged(nameof(SelectedSupplier));
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des statistiques : {ex.Message}";
            }
        }

        [RelayCommand]
        private async Task LoadSuppliers()
        {
            if (IsLoading) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var data = await _supplierService.GetSuppliersAsync(SearchQuery);
                
                var oldSelectedId = SelectedSupplier?.Id;

                Suppliers = new ObservableCollection<Profile>(data);
                
                if (oldSelectedId != null)
                {
                    SelectedSupplier = Suppliers.FirstOrDefault(x => x.Id == oldSelectedId) ?? Suppliers.FirstOrDefault();
                }
                else if (Suppliers.Any())
                {
                    SelectedSupplier = Suppliers.First();
                }

                UpdateFinancialSummaries();
            }
            catch (Exception ex)
            {
                ErrorMessage = "Erreur lors du chargement des fournisseurs. Vérifiez votre connexion.";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task Search()
        {
            await LoadSuppliers();
        }

        [RelayCommand]
        private async Task RefreshData()
        {
            await LoadSuppliers();
            StatusMessage = "Données actualisées";
            await Task.Delay(3000);
            StatusMessage = string.Empty;
        }

        [RelayCommand]
        private void AddSupplier()
        {
            QuickAddSupplierVM.Open();
        }

        [RelayCommand]
        private void EditSupplier(Profile supplier)
        {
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
            if (supplier == null) return;
            try
            {
                IsLoading = true;
                await _supplierService.DeleteSupplierAsync(supplier.Id);
                await LoadSuppliers();
            }
            catch (Exception)
            {
                ErrorMessage = "Erreur lors de la suppression.";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void UpdateFinancialSummaries()
        {
            if (Suppliers == null) return;
            TotalBalance = Suppliers.Sum(c => c.TotalDebt ?? 0);
        }

        [RelayCommand]
        private void OpenPaymentOverlay()
        {
            if (SelectedSupplier == null)
            {
                ErrorMessage = "Veuillez sélectionner un fournisseur.";
                return;
            }

            PaymentAmount = 0;
            PaymentMethod = "Espèces";
            PaymentDate = DateTime.Today;
            PaymentNotes = string.Empty;
            PaymentErrorMessage = string.Empty;
            NewDebt = SelectedSupplier.TotalDebt ?? 0;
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
            if (SelectedSupplier == null) return;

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

                var result = await _transactionService.RegisterSupplierPaymentAsync(
                    SelectedSupplier.Id,
                    PaymentAmount,
                    PaymentMethod,
                    PaymentNotes ?? string.Empty,
                    _supabaseService.Client.Auth.CurrentUser?.Id!
                );

                if (result.Success)
                {
                    // Success
                    IsPaymentOverlayVisible = false;
                    
                    // Fetch fresh profile to fix the caching bug
                    var freshSupplier = await _supabaseService.Client.From<Profile>().Filter("id", Postgrest.Constants.Operator.Equals, SelectedSupplier.Id).Single();
                    if (freshSupplier != null)
                    {
                        SelectedSupplier.TotalDebt = freshSupplier.TotalDebt;
                    }

                    StatusMessage = $"Paiement de {PaymentAmount:N2} DA enregistré. Nouveau solde: {((SelectedSupplier.TotalDebt ?? 0)):N2} DA";
                    
                    // Refresh supplier stats to update UI
                    await LoadSupplierStatsAsync(SelectedSupplier);
                    
                    // Clear message after delay using WPF DispatcherTimer to avoid memory leaks
                    ClearStatusMessageAfterDelay();
                }
                else
                {
                    PaymentErrorMessage = result.Message;
                }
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

        private void ClearStatusMessageAfterDelay()
        {
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            timer.Tick += (s, e) =>
            {
                StatusMessage = string.Empty;
                timer.Stop();
            };
            timer.Start();
        }

        private void ApplyFifoInvoiceCalculations(Profile supplier, List<TransactionWithParty> purchases)
        {
            foreach (var invoice in purchases.Where(t => t.Category == "purchase"))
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

            foreach (var ret in purchases.Where(t => t.Category == "purchase_return"))
            {
                ret.CalculatedPaidAmount = 0;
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
            if (bon == null) return;
            if (bon.Status == "Brouillon") await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Envoyé");
            else if (bon.Status == "Envoyé") await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Confirmé");
            await LoadSupplierStatsAsync(SelectedSupplier);
        }

        [RelayCommand]
        private async Task MarkBonDeCommandeRefused(PreOrder bon)
        {
            if (bon == null) return;
            await _preOrderService.UpdatePreOrderStatusAsync(bon.Id, "Refusé");
            await LoadSupplierStatsAsync(SelectedSupplier);
        }

        [RelayCommand]
        private async Task ConvertBonDeCommande(PreOrder bon)
        {
            if (bon == null) return;
            
            if (bon.Status != "Confirmé")
            {
                ErrorMessage = "Seul un bon de commande Confirmé peut être converti.";
                return;
            }

            IsLoading = true;
            try
            {
                var result = await _preOrderService.ConvertToTransactionAsync(bon.Id, _supabaseService.Client.Auth.CurrentUser?.Id);
                if (result.Success)
                {
                    System.Windows.MessageBox.Show(result.Message, "Succès", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    await LoadSupplierStatsAsync(SelectedSupplier);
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
        [RelayCommand]
        private void OpenExclusivePayment(TransactionWithParty invoice)
        {
            if (invoice == null) return;
            
            SelectedInvoice = invoice;
            ExclusivePaymentAmount = 0;
            ExclusivePaymentMethod = "Espèces";
            ExclusivePaymentErrorMessage = string.Empty;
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
            if (SelectedInvoice == null) return;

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

            try
            {
                IsLoading = true;
                ExclusivePaymentErrorMessage = string.Empty;

                var result = await _transactionService.ExecuteSupplierExclusivePaymentAsync(
                    SelectedInvoice.Id.ToString(), 
                    ExclusivePaymentAmount, 
                    ExclusivePaymentMethod, 
                    "Paiement exclusif", // No reason required based on user request
                    _supabaseService.Client.Auth.CurrentUser?.Id!
                );

                if (result.Success)
                {
                    IsExclusivePaymentVisible = false;
                    
                    // Fetch fresh profile to fix the caching bug
                    var freshSupplier = await _supabaseService.Client.From<Profile>().Filter("id", Postgrest.Constants.Operator.Equals, SelectedSupplier.Id).Single();
                    if (freshSupplier != null)
                    {
                        SelectedSupplier.TotalDebt = freshSupplier.TotalDebt;
                    }

                    StatusMessage = $"Paiement exclusif de {ExclusivePaymentAmount:N2} DA enregistré.";
                    await LoadSupplierStatsAsync(SelectedSupplier);
                    
                    _ = Task.Run(async () => 
                    {
                        await Task.Delay(5000);
                        StatusMessage = string.Empty;
                    });
                }
                else
                {
                    ExclusivePaymentErrorMessage = result.Message;
                }
            }
            catch (Exception ex)
            {
                ExclusivePaymentErrorMessage = $"Erreur: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }
    }
}
