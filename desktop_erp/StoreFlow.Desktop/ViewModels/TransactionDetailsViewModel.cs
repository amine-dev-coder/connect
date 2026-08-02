using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Net.Http;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using System.Collections.Generic;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class TransactionDetailsViewModel : ObservableObject
    {
        [ObservableProperty]
        private TransactionWithParty _transaction;

        [ObservableProperty]
        private ObservableCollection<TransactionItem> _items;

        public string TransactionId => Transaction.Id.ToString();
        public DateTime Date => Transaction.CreatedAt;
        public string PartyName => Transaction.PartyName ?? "N/A";
        public string Category => GetLocalizedCategory(Transaction.Category);
        public decimal TotalAmount => Transaction.TotalAmount;
        public decimal AmountPaid => Transaction.AmountPaid;
        public string DriverName => Transaction.DriverName ?? "Aucun";

        // Footer properties
        public int TotalItemsCount => Items?.Count ?? 0;
        public decimal Subtotal => Items?.Sum(i => i.Quantity * i.UnitPrice) ?? 0;
        public decimal TotalDiscount => Items?.Sum(i => (i.Quantity * i.UnitPrice) * (i.DiscountPercent / 100m)) ?? Transaction.Discount;
        public decimal GrandTotal => Transaction.TotalAmount;
        public string PaymentMethod => Transaction.PaymentMethod ?? "cash";
        public string Notes => string.IsNullOrWhiteSpace(Transaction.Notes) ? "Aucune note" : Transaction.Notes;

        // Computed Status (since transactions table doesn't have an explicit status field)
        public string Status => (AmountPaid >= TotalAmount) ? "Complété" : (AmountPaid > 0 ? "Partiellement Payé" : "En Attente");

        // Visibility property for empty state
        public bool HasItems => Items != null && Items.Count > 0;
        public bool IsEmptyStateVisible => !HasItems;

        // Edit button condition
        public bool CanEdit => false; // Toujours false car une Transaction n'est jamais Brouillon
        public bool CanDelete => false; // Pareil
        public bool CanValidate => false; // Pareil

        [ObservableProperty]
        private string? _preOrderId;

        public bool CanReturnToDraft => !string.IsNullOrEmpty(PreOrderId) && AmountPaid == 0 && !Transaction.IsCancelled;
        public bool CanExclusivePayment => AmountPaid == 0 && !Transaction.IsCancelled && (Transaction.Category?.ToLower() == "sale" || Transaction.Category?.ToLower() == "purchase");
        public bool CanViewLinkedDoc => !string.IsNullOrEmpty(PreOrderId);
        public bool CanCancelTransaction => !Transaction.IsCancelled && (Transaction.Category?.ToLower() == "sale" || Transaction.Category?.ToLower() == "purchase");
        
        public bool IsCancelled => Transaction.IsCancelled;
        public Visibility CancelledBannerVisibility => IsCancelled ? Visibility.Visible : Visibility.Collapsed;

        // --- PE Properties ---
        [ObservableProperty]
        private bool _isPEOverlayVisible;

        [ObservableProperty]
        private decimal _pEAmount;

        [ObservableProperty]
        private string _pEPaymentMethod = "Espèces";

        [ObservableProperty]
        private decimal _remainingBalance;

        public ObservableCollection<string> PaymentMethods { get; } = new() { "Espèces", "Chèque", "Virement" };
        // ---------------------

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested;
        public event EventHandler<string>? OpenPaymentsRequested;

        private readonly SupabaseService _supabaseService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ICustomerService _customerService;

        public TransactionDetailsViewModel(TransactionWithParty transaction)
        {
            _transaction = transaction;
            _supabaseService = App.AppHost.Services.GetRequiredService<SupabaseService>();
            _transactionService = App.AppHost.Services.GetRequiredService<ITransactionService>();
            _pdfGenerationService = App.AppHost.Services.GetRequiredService<IPdfGenerationService>();
            _customerService = App.AppHost.Services.GetRequiredService<ICustomerService>();
            
            _items = new ObservableCollection<TransactionItem>();
            
            // Try to use pre-loaded items if they exist
            if (transaction.Items != null && transaction.Items.Count > 0)
            {
                foreach (var item in transaction.Items)
                {
                    _items.Add(item);
                }
                UpdateFooter();
            }
            else
            {
                // Otherwise fetch dynamically
                _ = LoadItemsAsync();
            }
        }

        private async System.Threading.Tasks.Task LoadItemsAsync()
        {
            try
            {
                var token = _supabaseService.Client.Auth.CurrentSession?.AccessToken;
                bool hasToken = !string.IsNullOrEmpty(token);

                // Bypass postgrest-csharp to ensure no silent deserialization drops
                using var client = new System.Net.Http.HttpClient();
                client.DefaultRequestHeaders.Add("apikey", StoreFlow.Desktop.Utils.Constants.SupabaseAnonKey);
                client.DefaultRequestHeaders.Add("Authorization", $"Bearer {token ?? StoreFlow.Desktop.Utils.Constants.SupabaseAnonKey}");
                
                var url = $"{StoreFlow.Desktop.Utils.Constants.SupabaseUrl}/rest/v1/transaction_items?transaction_id=eq.{Transaction.Id}";
                
                var httpResponse = await client.GetAsync(url);
                var json = await httpResponse.Content.ReadAsStringAsync();



                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    var isJsonEmptyArray = json != null && json.Trim() == "[]";

                    if (isJsonEmptyArray || string.IsNullOrWhiteSpace(json))
                    {
                        Items.Clear();
                        UpdateFooter();
                    }
                    else
                    {
                        var items = Newtonsoft.Json.JsonConvert.DeserializeObject<System.Collections.Generic.List<TransactionItem>>(json, new Newtonsoft.Json.JsonSerializerSettings 
                        {
                            NullValueHandling = Newtonsoft.Json.NullValueHandling.Ignore,
                            Error = (sender, args) => { args.ErrorContext.Handled = true; } // Ignore mapping errors
                        });

                        Items.Clear();
                        if (items != null)
                        {
                            foreach (var item in items)
                            {
                                Items.Add(item);
                            }
                        }
                        UpdateFooter();
                    }
                });
            }
            catch (Exception ex)
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    System.Windows.MessageBox.Show($"Erreur HttpClient: {ex.Message}");
                });
            }

            // Also load PreOrder info in background
            _ = LoadPreOrderInfoAsync();
        }

        private void UpdateFooter()
        {
            OnPropertyChanged(nameof(TotalItemsCount));
            OnPropertyChanged(nameof(Subtotal));
            OnPropertyChanged(nameof(TotalDiscount));
            OnPropertyChanged(nameof(HasItems));
            OnPropertyChanged(nameof(IsEmptyStateVisible));
        }

        private string GetLocalizedCategory(string? category)
        {
            return category?.ToLower() switch
            {
                "sale" => "Vente",
                "purchase" => "Achat",
                "customer_payment" => "Paiement Client",
                "supplier_payment" => "Paiement Fournisseur",
                "sale_return" => "Retour de Vente",
                "purchase_return" => "Retour d'Achat",
                "expense" => "Dépense",
                "income" => "Revenu",
                "reconciliation" => "Réconciliation",
                _ => category ?? "Inconnu"
            };
        }

        [RelayCommand]
        private void Close()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }

        [RelayCommand]
        private async Task PrintAsync()
        {
            if (Transaction == null) return;
            try
            {
                await _pdfGenerationService.GenerateTransactionPdfAsync(Transaction, Items.ToList());
            }
            catch (Exception ex)
            {
                System.Windows.MessageBox.Show($"Erreur lors de la génération du PDF: {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private void Edit()
        {
            System.Windows.MessageBox.Show("Une facture validée ne peut pas être modifiée.", "Interdit", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
        }

        [RelayCommand]
        private async Task ReturnToDraftAsync()
        {
            if (string.IsNullOrEmpty(PreOrderId)) return;

            if (AmountPaid > 0)
            {
                System.Windows.MessageBox.Show($"Cette facture a déjà reçu un paiement de {AmountPaid} DA.\n\nVous devez d'abord annuler ces paiements avant de pouvoir retourner cette facture proforma en brouillon.", "Paiement existant", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
                OpenPaymentsRequested?.Invoke(this, TransactionId);
                return;
            }

            var dialogResult = System.Windows.MessageBox.Show(
                "Êtes-vous sûr de vouloir retourner cette facture en brouillon ? Cette action annulera la transaction et restaurera les stocks.", 
                "Confirmation de retour", 
                System.Windows.MessageBoxButton.YesNo, 
                System.Windows.MessageBoxImage.Warning);
                
            if (dialogResult == MessageBoxResult.Yes)
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var result = await _transactionService.ExecuteRetourEnBrouillonAsync(PreOrderId, userId, "Retourné en brouillon manuellement");

                if (result.Success)
                {
                    System.Windows.MessageBox.Show(result.Message, "Succès", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    Close();
                }
                else
                {
                    System.Windows.MessageBox.Show(result.Message, "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
                }
            }
        }

        [RelayCommand]
        private async Task CancelTransactionAsync()
        {
            if (Transaction == null) return;

            string verb = Transaction.Category == "sale" ? "cette Vente" : "cet Achat";

            var dialogResult = System.Windows.MessageBox.Show(
                $"Êtes-vous sûr de vouloir annuler définitivement {verb} ?\n\nCette action restaurera les stocks, remboursera les paiements associés, et marquera la transaction comme annulée.\n\nATTENTION : Cette action est IRREVERSIBLE.", 
                "Confirmation d'annulation", 
                System.Windows.MessageBoxButton.YesNo, 
                System.Windows.MessageBoxImage.Warning);
                
            if (dialogResult == MessageBoxResult.Yes)
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                // On utilise la nouvelle fonction unifiée
                var result = await _transactionService.CancelTransactionUnifiedAsync(TransactionId, userId, "Annulation manuelle", Transaction.Category ?? "sale");

                if (result.Success)
                {
                    System.Windows.MessageBox.Show(result.Message, "Succès", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    Close();
                }
                else
                {
                    System.Windows.MessageBox.Show(result.Message, "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
                }
            }
        }

        // --- PE Commands ---
        [RelayCommand]
        private void OpenExclusivePayment()
        {
            if (Transaction == null) return;

            RemainingBalance = TotalAmount - AmountPaid;
            PEAmount = 0;
            PEPaymentMethod = "Espèces";
            
            IsPEOverlayVisible = true;
        }

        [RelayCommand]
        private void CancelExclusivePayment()
        {
            IsPEOverlayVisible = false;
        }

        [RelayCommand(CanExecute = nameof(CanConfirmPE))]
        private async Task ConfirmExclusivePaymentAsync()
        {
            if (Transaction == null) return;

            IsPEOverlayVisible = false;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                (bool Success, string Message) result;

                if (Transaction.Category == "purchase")
                {
                    result = await _transactionService.ExecuteSupplierExclusivePaymentAsync(
                        TransactionId, PEAmount, PEPaymentMethod, "Non spécifié", userId);
                }
                else
                {
                    result = await _transactionService.ExecuteExclusivePaymentAsync(
                        TransactionId, PEAmount, PEPaymentMethod, "Non spécifié", userId);
                }

                if (result.Success)
                {
                    System.Windows.MessageBox.Show(result.Message, "Succès", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                    Close();
                }
                else
                {
                    System.Windows.MessageBox.Show(result.Message, "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
                }
            }
            catch (Exception ex)
            {
                System.Windows.MessageBox.Show($"Erreur inattendue: {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
            }
        }

        private bool CanConfirmPE()
        {
            if (PEAmount <= 0) return false;
            if (PEAmount > RemainingBalance) return false;
            return true;
        }

        partial void OnPEAmountChanged(decimal value) => ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();

        private async Task LoadPreOrderInfoAsync()
        {
            var preOrderId = await _transactionService.GetPreOrderIdFromTransactionAsync(TransactionId);
            if (!string.IsNullOrEmpty(preOrderId))
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    PreOrderId = preOrderId;
                    OnPropertyChanged(nameof(CanReturnToDraft));
                    OnPropertyChanged(nameof(CanViewLinkedDoc));
                });
            }
        }
    }
}
