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
    public partial class DevisDetailViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ICustomerService _customerService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ITransactionService _transactionService;

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested; // To refresh main grid if status changes
        public event EventHandler<string>? OpenPaymentsRequested;
        public event EventHandler<PreOrder>? EditRequested;

        [ObservableProperty]
        private PreOrder? _selectedDevis;

        [ObservableProperty]
        private Profile? _client;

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

        public DevisDetailViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            ICustomerService customerService,
            IPdfGenerationService pdfGenerationService,
            ITransactionService transactionService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _customerService = customerService;
            _pdfGenerationService = pdfGenerationService;
            _transactionService = transactionService;
        }

        public async Task InitializeAsync(PreOrder devis)
        {
            IsLoading = true;
            try
            {
                SelectedDevis = devis;
                Status = devis.Status ?? "Brouillon";
                
                // Fetch Items
                var fetchedItems = await _preOrderService.GetPreOrderItemsAsync(devis.Id!);
                Items = new ObservableCollection<PreOrderItem>(fetchedItems ?? Enumerable.Empty<PreOrderItem>());
                
                // Calculate Totals
                SubTotal = Items.Sum(i => i.Quantity * i.UnitPrice);
                GlobalDiscount = devis.Discount;
                NetTotal = devis.TotalAmount;

                // Fetch Client
                if (!string.IsNullOrEmpty(devis.PartyId))
                {
                    var allCustomers = await _customerService.GetCustomersAsync();
                    Client = allCustomers.FirstOrDefault(c => c.Id == devis.PartyId);
                }

                // Fetch Transaction Logs
                var logs = await _transactionService.GetTransactionLogsAsync(devis.Id!, devis.ConvertedTransactionId);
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
        private async Task ConvertToInvoice()
        {
            if (SelectedDevis == null) return;
            if (Status != "Brouillon")
            {
                MessageBox.Show("Seule une facture proforma au statut Brouillon peut être convertie en facture.", "Attention", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var result = await _preOrderService.ConvertToTransactionAsync(SelectedDevis.Id!, _supabaseService.Client.Auth.CurrentUser?.Id!);
            if (result.Success)
            {
                MessageBox.Show("Facture proforma convertie en facture avec succès.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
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
            if (SelectedDevis == null || Client == null) return;
            try
            {
                await _pdfGenerationService.GenerateDevisPdfAsync(SelectedDevis, Items.ToList(), Client);
                MessageBox.Show("Le PDF de la facture proforma a été généré avec succès.", "Impression", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la génération du PDF: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private void Edit()
        {
            if (SelectedDevis == null) return;

            if (Status != "Brouillon")
            {
                MessageBox.Show("Cette facture proforma ne peut être modifiée que si elle est au statut Brouillon. Veuillez utiliser le bouton 'Retour en Brouillon' d'abord.", "Modification Interdite", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            EditRequested?.Invoke(this, SelectedDevis);
        }

        [RelayCommand]
        private async Task Delete()
        {
            if (SelectedDevis == null) return;
            var result = MessageBox.Show("Voulez-vous vraiment supprimer cette facture proforma ?", "Confirmation de suppression", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (result == MessageBoxResult.Yes)
            {
                try
                {
                    await _preOrderService.DeletePreOrderAsync(SelectedDevis.Id!);
                    MessageBox.Show("Facture proforma supprimée.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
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
        private void ViewInvoice()
        {
            if (SelectedDevis == null || string.IsNullOrEmpty(SelectedDevis.ConvertedTransactionId)) return;
            MessageBox.Show($"Ouvrir la facture ID: {SelectedDevis.ConvertedTransactionId}", "Information", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        [RelayCommand]
        private async Task ReturnToBrouillon()
        {
            if (SelectedDevis == null || string.IsNullOrEmpty(SelectedDevis.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var transaction = await _transactionService.GetTransactionByIdAsync(SelectedDevis.ConvertedTransactionId);
                if (transaction != null && transaction.AmountPaid > 0)
                {
                    MessageBox.Show($"Cette facture a déjà reçu un paiement de {transaction.AmountPaid} DA.\n\nVous devez d'abord annuler ces paiements avant de pouvoir retourner cette facture proforma en brouillon.", "Paiement existant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    OpenPaymentsRequested?.Invoke(this, SelectedDevis.ConvertedTransactionId);
                    return;
                }

                // If no payment, show a simple confirmation
                var dialogResult = MessageBox.Show(
                    "Êtes-vous sûr de vouloir retourner cette facture proforma en brouillon ? Cette action annulera la transaction et restaurera les stocks.", 
                    "Confirmation de retour", 
                    MessageBoxButton.YesNo, 
                    MessageBoxImage.Warning);
                    
                if (dialogResult == MessageBoxResult.Yes)
                {
                    var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                    if (string.IsNullOrEmpty(userId)) return;

                    var result = await _transactionService.ExecuteRetourEnBrouillonAsync(SelectedDevis.Id!, userId, "Non spécifié");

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
            if (SelectedDevis == null || string.IsNullOrEmpty(SelectedDevis.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                _targetPETransaction = await _transactionService.GetTransactionByIdAsync(SelectedDevis.ConvertedTransactionId);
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
            if (_targetPETransaction == null || SelectedDevis == null) return;

            IsPEOverlayVisible = false;
            IsLoading = true;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var result = await _transactionService.ExecuteExclusivePaymentAsync(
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
                    Close(); // Optionally we could just reload the detail view instead of closing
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
