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
    public partial class BonsDeCommandeDetailViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ISupplierService _supplierService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ITransactionService _transactionService;

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested; // To refresh main grid if status changes
        public event EventHandler<string>? OpenPaymentsRequested;
        public event EventHandler<PreOrder>? EditRequested;

        [ObservableProperty]
        private PreOrder? _selectedBon;

        [ObservableProperty]
        private Profile? _supplier;

        [ObservableProperty]
        private ObservableCollection<PreOrderItem> _items = new();

        [ObservableProperty]
        private string _status = string.Empty;

        [ObservableProperty]
        private ObservableCollection<TransactionLogWithDetails> _transactionLogs = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private decimal _subTotal;

        [ObservableProperty]
        private decimal _globalDiscount;

        [ObservableProperty]
        private decimal _netTotal;



        // --- PE Properties ---
        [ObservableProperty]
        private bool _isPEOverlayVisible;

        [ObservableProperty]
        private decimal _pEAmount;

        [ObservableProperty]
        private string _pEPaymentMethod = "Espèces";

        [ObservableProperty]
        private decimal _remainingBalance;

        private TransactionWithParty? _targetPETransaction;

        public ObservableCollection<string> PaymentMethods { get; } = new() { "Espèces", "Chèque", "Virement" };
        // ---------------------

        public BonsDeCommandeDetailViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            ISupplierService supplierService,
            IPdfGenerationService pdfGenerationService,
            ITransactionService transactionService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _supplierService = supplierService;
            _pdfGenerationService = pdfGenerationService;
            _transactionService = transactionService;
        }

        public async Task InitializeAsync(PreOrder bon)
        {
            IsLoading = true;
            try
            {
                SelectedBon = bon;
                Status = bon.Status ?? "Brouillon";
                
                // Fetch Items
                var fetchedItems = await _preOrderService.GetPreOrderItemsAsync(bon.Id!);
                Items = new ObservableCollection<PreOrderItem>(fetchedItems ?? Enumerable.Empty<PreOrderItem>());
                
                // Calculate Totals
                SubTotal = Items.Sum(i => i.Quantity * i.UnitPrice);
                GlobalDiscount = bon.Discount;
                NetTotal = bon.TotalAmount;

                // Fetch Supplier
                if (!string.IsNullOrEmpty(bon.PartyId))
                {
                    var allSuppliers = await _supplierService.GetSuppliersAsync();
                    Supplier = allSuppliers.FirstOrDefault(c => c.Id == bon.PartyId);
                }

                // Fetch Transaction Logs
                var logs = await _transactionService.GetTransactionLogsAsync(bon.Id!, bon.ConvertedTransactionId);
                TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors du chargement des détails: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void Close()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }

        [RelayCommand]
        private async Task ConvertToPurchase()
        {
            if (SelectedBon == null) return;
            if (Status != "Brouillon")
            {
                MessageBox.Show("Seul un bon de commande au statut Brouillon peut être converti en bon d'achat.", "Attention", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var result = await _preOrderService.ConvertToTransactionAsync(SelectedBon.Id!, _supabaseService.Client.Auth.CurrentUser?.Id!);
            if (result.Success)
            {
                MessageBox.Show("Bon de commande converti en bon d'achat avec succès.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
                Close();
            }
            else
            {
                MessageBox.Show(result.Message, "Erreur de conversion", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private async Task Print()
        {
            if (SelectedBon == null || Supplier == null) return;
            try
            {
                await _pdfGenerationService.GenerateBonDeCommandePdfAsync(SelectedBon, Items.ToList(), Supplier);
                MessageBox.Show("Le PDF du bon de commande a été généré avec succès.", "Impression", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la génération du PDF: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private void Edit()
        {
            if (SelectedBon == null) return;

            if (Status != "Brouillon")
            {
                MessageBox.Show("Ce bon de commande ne peut être modifié que s'il est au statut Brouillon. Veuillez utiliser le bouton 'Retour en Brouillon' d'abord.", "Modification Interdite", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            EditRequested?.Invoke(this, SelectedBon);
        }

        [RelayCommand]
        private async Task Delete()
        {
            if (SelectedBon == null) return;
            var result = MessageBox.Show("Voulez-vous vraiment supprimer ce bon de commande ?", "Confirmation de suppression", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (result == MessageBoxResult.Yes)
            {
                try
                {
                    await _preOrderService.DeletePreOrderAsync(SelectedBon.Id!);
                    MessageBox.Show("Bon de commande supprimé.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    Close();
                }
                catch (Exception ex)
                {
                    MessageBox.Show($"Erreur: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                }
            }
        }

        [RelayCommand]
        private void ViewPurchase()
        {
            if (SelectedBon == null || string.IsNullOrEmpty(SelectedBon.ConvertedTransactionId)) return;
            MessageBox.Show($"Ouvrir le bon d'achat ID: {SelectedBon.ConvertedTransactionId}", "Information", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        [RelayCommand]
        private async Task ReturnToBrouillon()
        {
            if (SelectedBon == null || string.IsNullOrEmpty(SelectedBon.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var transaction = await _transactionService.GetTransactionByIdAsync(SelectedBon.ConvertedTransactionId);
                if (transaction != null && transaction.AmountPaid > 0)
                {
                    MessageBox.Show($"Cet achat a déjà reçu un paiement de {transaction.AmountPaid} DA.\n\nVous devez d'abord annuler ces paiements avant de pouvoir retourner ce bon en brouillon.", "Paiement existant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    OpenPaymentsRequested?.Invoke(this, SelectedBon.ConvertedTransactionId);
                    return;
                }

                // If no payment, show a simple confirmation
                var dialogResult = MessageBox.Show(
                    "Êtes-vous sûr de vouloir retourner ce bon de commande en brouillon ? Cette action annulera la transaction et restaurera les stocks.", 
                    "Confirmation de retour", 
                    MessageBoxButton.YesNo, 
                    MessageBoxImage.Warning);
                    
                if (dialogResult == MessageBoxResult.Yes)
                {
                    var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                    if (string.IsNullOrEmpty(userId)) return;

                    var result = await _transactionService.ExecuteRetourEnBrouillonAsync(SelectedBon.Id!, userId, "Non spécifié");

                    if (result.Success)
                    {
                        MessageBox.Show(result.Message, "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                        ReloadRequested?.Invoke(this, EventArgs.Empty);
                        Close();
                    }
                    else
                    {
                        MessageBox.Show(result.Message, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                    }
                }
            }
            finally
            {
                IsLoading = false;
            }
        }

        // --- PE Commands ---
        [RelayCommand]
        private async Task OpenExclusivePayment()
        {
            if (SelectedBon == null || string.IsNullOrEmpty(SelectedBon.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                _targetPETransaction = await _transactionService.GetTransactionByIdAsync(SelectedBon.ConvertedTransactionId);
                if (_targetPETransaction == null)
                {
                    MessageBox.Show("Transaction introuvable.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                    return;
                }

                RemainingBalance = _targetPETransaction.TotalAmount - _targetPETransaction.AmountPaid;
                PEAmount = 0;
                PEPaymentMethod = "Espèces";
                
                IsPEOverlayVisible = true;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void CancelExclusivePayment()
        {
            IsPEOverlayVisible = false;
        }

        [RelayCommand(CanExecute = nameof(CanConfirmPE))]
        private async Task ConfirmExclusivePayment()
        {
            if (_targetPETransaction == null || SelectedBon == null) return;

            IsPEOverlayVisible = false;
            IsLoading = true;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var result = await _transactionService.ExecuteSupplierExclusivePaymentAsync(
                    _targetPETransaction.Id.ToString(),
                    PEAmount,
                    PEPaymentMethod,
                    "Non spécifié",
                    userId
                );

                if (result.Success)
                {
                    MessageBox.Show(result.Message, "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    Close(); 
                }
                else
                {
                    MessageBox.Show(result.Message, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                }
            }
            finally
            {
                IsLoading = false;
            }
        }

        private bool CanConfirmPE()
        {
            if (PEAmount <= 0) return false;
            if (PEAmount > RemainingBalance) return false;
            return true;
        }

        partial void OnPEAmountChanged(decimal value) => ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();
    }
}
