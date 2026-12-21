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
        public string DisplayReference => Transaction.DisplayReference;
        public DateTime Date => Transaction.LocalCreatedAt;
        public string PartyRoleLabel => Transaction.Category?.ToLowerInvariant() is
            TransactionCategory.Purchase or TransactionCategory.PurchaseReturn or TransactionCategory.SupplierPayment
            ? "Fournisseur"
            : "Client / Tiers";
        public string OperatorRoleLabel => Transaction.Category?.ToLowerInvariant() is
            TransactionCategory.Purchase or TransactionCategory.PurchaseReturn or TransactionCategory.SupplierPayment
            ? "Opérateur / Responsable"
            : "Livreur / Opérateur";
        public string PartyName => string.IsNullOrWhiteSpace(Transaction.PartyName)
            ? (Transaction.Category?.ToLowerInvariant() is TransactionCategory.Purchase or TransactionCategory.PurchaseReturn or TransactionCategory.SupplierPayment
                ? "Fournisseur N/A"
                : "Client Comptoir / N/A")
            : Transaction.PartyName.Trim();
        public string Category => GetLocalizedCategory(Transaction.Category);
        public string SourceLabel => Transaction.DisplaySourceLabel;
        public decimal TotalAmount => Transaction.TotalAmount;
        public decimal AmountPaid => Transaction.AmountPaid;
        public decimal RemainingBalanceDisplay => Transaction.RemainingAmount;
        public string DriverName =>
            !string.IsNullOrWhiteSpace(Transaction.DriverName) ? Transaction.DriverName
            : (!string.IsNullOrWhiteSpace(Transaction.CreatedByName) ? Transaction.CreatedByName
            : (!string.IsNullOrWhiteSpace(Transaction.SalespersonName) ? Transaction.SalespersonName : "Aucun"));

        // Footer properties
        public int TotalItemsCount => Items?.Count ?? 0;
        public decimal Subtotal => (Items != null && Items.Count > 0)
            ? Math.Round(Items.Sum(i => i.Quantity * i.UnitPrice), 2)
            : Math.Round(Transaction.TotalAmount + Transaction.Discount, 2);

        public decimal TotalDiscount => (Items != null && Items.Count > 0)
            ? Math.Max(0m, Math.Round(Subtotal - Transaction.TotalAmount, 2))
            : Math.Round(Transaction.Discount, 2);

        public decimal GrandTotal => Math.Round(Transaction.TotalAmount, 2);
        public string PaymentMethod => Transaction.DisplayPaymentMethod;
        public string Notes => string.IsNullOrWhiteSpace(Transaction.Notes) ? "Aucune note" : Transaction.Notes;

        public string Status => Transaction.DisplayStatus switch
        {
            "Partielle" => "Partiellement Payée",
            var s => s
        };

        public string StatusBackground => Transaction.StatusBadgeBackground;
        public string StatusForeground => Transaction.StatusBadgeForeground;
        public string StatusBorder => Transaction.StatusBadgeBorder;

        public string CancellationInfoText
        {
            get
            {
                if (!IsCancelled) return string.Empty;
                var parts = new List<string>();
                if (Transaction.CancelledAt.HasValue)
                    parts.Add($"le {Transaction.CancelledAt.Value.ToLocalTime():dd/MM/yyyy HH:mm}");
                if (!string.IsNullOrWhiteSpace(Transaction.CancellationReason))
                    parts.Add($"Motif : {Transaction.CancellationReason}");
                return string.Join(" — ", parts);
            }
        }

        // Visibility property for empty state
        public bool HasItems => Items != null && Items.Count > 0;
        public bool IsEmptyStateVisible => !HasItems;

        // Edit button condition
        public bool CanEdit => false; // Toujours false car une Transaction n'est jamais Brouillon
        public bool CanDelete => false; // Pareil
        public bool CanValidate => false; // Pareil

        [ObservableProperty]
        private string? _preOrderId;

        public bool IsReturnTransaction => Transaction.IsReturnTransaction;
        public bool IsPaymentTransaction => Transaction.IsPaymentTransaction;
        public bool IsStandardInvoice => Transaction.IsStandardInvoice;
        public string ReturnSettlementDisplay => Transaction.ReturnSettlementLabel;
        public string AllocationModeDisplay => Transaction.AllocationModeDetailLabel;
        public bool IsInventoryAdjustmentTransaction =>
            string.Equals(Transaction.Source, "inventory", StringComparison.OrdinalIgnoreCase) &&
            (Transaction.Category?.ToLowerInvariant() is "income" or "expense");
        public string CancelButtonLabel => IsReturnTransaction
            ? "Annuler l'Avoir"
            : (IsPaymentTransaction
                ? "Annuler le Paiement"
                : (IsInventoryAdjustmentTransaction ? "Annuler l'Ajustement" : "Annuler la Facture"));
        public string LinkedDocButtonLabel => IsReturnTransaction ? "Bon d'Avoir (PDF)" : "Voir doc lié";

        public bool IsAdmin => _supabaseService.IsAdmin;

        public bool CanReturnToDraft =>
            IsAdmin &&
            !string.IsNullOrEmpty(PreOrderId) &&
            !Transaction.IsCancelled &&
            (IsReturnTransaction || AmountPaid == 0);

        public bool CanExclusivePayment =>
            !Transaction.IsCancelled &&
            (
                (Transaction.Category?.ToLowerInvariant() == TransactionCategory.Sale && _supabaseService.HasPermission(DriverPermissionKeys.DebtsCollectCustomer)) ||
                (Transaction.Category?.ToLowerInvariant() == TransactionCategory.Purchase && _supabaseService.HasPermission(DriverPermissionKeys.DebtsPaySupplier))
            ) &&
            Math.Round(TotalAmount - AmountPaid, 2) > 0m;

        public bool CanViewLinkedDoc => !string.IsNullOrEmpty(PreOrderId);

        public bool CanCancelOwnSaleToday
        {
            get
            {
                if (IsAdmin || Transaction.IsCancelled) return false;
                if (!string.Equals(Transaction.Category, TransactionCategory.Sale, StringComparison.OrdinalIgnoreCase))
                    return false;
                if (!_supabaseService.HasPermission(DriverPermissionKeys.SalesCancelOwn))
                    return false;

                var myId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (!Guid.TryParse(myId, out var myGuid)) return false;

                bool isMine = Transaction.DriverId == myGuid || Transaction.CreatedBy == myGuid;
                bool isTodayAlgiers = Utils.AlgiersTimeHelper.ToAlgiersDate(Transaction.CreatedAt) == Utils.AlgiersTimeHelper.Now.Date;
                return isMine && isTodayAlgiers;
            }
        }

        public bool CanCancelTransaction =>
            !Transaction.IsCancelled &&
            ((IsAdmin &&
              (IsInventoryAdjustmentTransaction ||
               (Transaction.Category?.ToLowerInvariant() is
                  TransactionCategory.Sale or
                  TransactionCategory.Purchase or
                  TransactionCategory.SaleReturn or
                  TransactionCategory.PurchaseReturn or
                  TransactionCategory.CustomerPayment or
                  TransactionCategory.SupplierPayment)))
             || CanCancelOwnSaleToday);
        
        public bool IsCancelled => Transaction.IsCancelled;
        public Visibility CancelledBannerVisibility => IsCancelled ? Visibility.Visible : Visibility.Collapsed;

        // --- PE Properties ---
        [ObservableProperty]
        private bool _isPEOverlayVisible;

        [ObservableProperty]
        private decimal _pEAmount;

        [ObservableProperty]
        private string _pEPaymentMethod = "Espèces";

        partial void OnPEPaymentMethodChanged(string value)
        {
            OnPropertyChanged(nameof(IsCashPEMethod));
            ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();
        }

        public bool IsCashPEMethod => string.Equals(PEPaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);

        [ObservableProperty]
        private ObservableCollection<ExpenseRegisterOptionDto> _openRegisters = new();

        [ObservableProperty]
        private ExpenseRegisterOptionDto? _selectedPERegister;

        partial void OnSelectedPERegisterChanged(ExpenseRegisterOptionDto? value) => ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();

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
        private readonly IPreOrderService _preOrderService;
        private readonly ICashRegisterService _cashRegisterService;

        public TransactionDetailsViewModel(TransactionWithParty transaction)
        {
            _transaction = transaction;
            _supabaseService = App.AppHost!.Services.GetRequiredService<SupabaseService>();
            _transactionService = App.AppHost.Services.GetRequiredService<ITransactionService>();
            _pdfGenerationService = App.AppHost.Services.GetRequiredService<IPdfGenerationService>();
            _customerService = App.AppHost.Services.GetRequiredService<ICustomerService>();
            _preOrderService = App.AppHost.Services.GetRequiredService<IPreOrderService>();
            _cashRegisterService = App.AppHost.Services.GetRequiredService<ICashRegisterService>();

            _items = new ObservableCollection<TransactionItem>();

            if (!string.IsNullOrWhiteSpace(transaction.PreOrderId))
            {
                _preOrderId = transaction.PreOrderId;
            }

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
                var cat = transaction.Category?.ToLowerInvariant();
                if (cat != TransactionCategory.CustomerPayment && cat != TransactionCategory.SupplierPayment)
                {
                    _ = LoadItemsAsync();
                }
            }

            if (string.IsNullOrEmpty(_preOrderId))
            {
                _ = LoadPreOrderInfoAsync();
            }

            if (string.IsNullOrWhiteSpace(transaction.DriverName) &&
                string.IsNullOrWhiteSpace(transaction.CreatedByName) &&
                (transaction.DriverId.HasValue || transaction.CreatedBy.HasValue))
            {
                _ = HydrateStaffNameAsync();
            }
        }

        private async Task HydrateStaffNameAsync()
        {
            try
            {
                var targetId = Transaction.DriverId ?? Transaction.CreatedBy;
                if (!targetId.HasValue || targetId.Value == Guid.Empty) return;

                var profile = await _supabaseService.Client.From<Profile>()
                    .Select("id, name")
                    .Filter("id", Postgrest.Constants.Operator.Equals, targetId.Value.ToString())
                    .Single();

                if (profile != null && !string.IsNullOrWhiteSpace(profile.Name))
                {
                    System.Windows.Application.Current?.Dispatcher.Invoke(() =>
                    {
                        if (Transaction.DriverId.HasValue)
                            Transaction.DriverName = profile.Name;
                        else
                            Transaction.CreatedByName = profile.Name;
                        OnPropertyChanged(nameof(DriverName));
                    });
                }
            }
            catch { }
        }

        private async Task LoadItemsAsync()
        {
            try
            {
                var response = await _supabaseService.Client.From<TransactionItem>()
                    .Select(TransactionItem.SafeSelectColumns)
                    .Filter("transaction_id", Postgrest.Constants.Operator.Equals, Transaction.Id.ToString())
                    .Get();

                System.Windows.Application.Current?.Dispatcher.Invoke(() =>
                {
                    Items.Clear();
                    if (response?.Models != null)
                    {
                        foreach (var item in response.Models)
                        {
                            Items.Add(item);
                        }
                    }
                    UpdateFooter();
                });
            }
            catch (Exception ex)
            {
                System.Windows.Application.Current?.Dispatcher.Invoke(() =>
                {
                    System.Windows.MessageBox.Show($"Erreur lors du chargement des articles : {ex.Message}");
                });
            }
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
        private async Task PrintThermal80mmAsync()
        {
            if (Transaction == null) return;
            try
            {
                await _pdfGenerationService.GenerateThermalTicket80mmPdfAsync(Transaction, Items.ToList());
            }
            catch (Exception ex)
            {
                System.Windows.MessageBox.Show($"Erreur lors de la génération du ticket 80mm : {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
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

            if (!IsReturnTransaction && AmountPaid > 0)
            {
                System.Windows.MessageBox.Show($"Cette facture a déjà reçu un paiement de {AmountPaid:N2} DA.\n\nVous devez d'abord annuler ces paiements avant de pouvoir retourner cette facture proforma en brouillon.", "Paiement existant", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
                OpenPaymentsRequested?.Invoke(this, TransactionId);
                return;
            }

            string confirmMsg = IsReturnTransaction
                ? "Êtes-vous sûr de vouloir annuler la validation et retourner cet avoir en brouillon ?\n\nCette action inversera les mouvements de stock FIFO, restaurera les quantités retournables et annulera l'imputation comptable ou caisse."
                : "Êtes-vous sûr de vouloir retourner cette facture en brouillon ? Cette action annulera la transaction et restaurera les stocks.";

            var dialogResult = System.Windows.MessageBox.Show(
                confirmMsg,
                "Confirmation de retour en brouillon",
                System.Windows.MessageBoxButton.YesNo,
                System.Windows.MessageBoxImage.Warning);

            if (dialogResult != MessageBoxResult.Yes) return;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId))
                {
                    System.Windows.MessageBox.Show("Session utilisateur expirée ou introuvable. Veuillez vous reconnecter.", "Session requise", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
                    return;
                }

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
            catch (Exception ex)
            {
                System.Windows.MessageBox.Show($"Erreur lors du retour en brouillon : {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private async Task CancelTransactionAsync()
        {
            if (Transaction == null || !CanCancelTransaction) return;

            var catLower = Transaction.Category?.ToLowerInvariant();
            string verb = IsInventoryAdjustmentTransaction
                ? "cet Ajustement de Stock"
                : catLower switch
            {
                TransactionCategory.Sale => "cette Vente",
                TransactionCategory.Purchase => "cet Achat",
                TransactionCategory.SaleReturn => "cet Avoir Client",
                TransactionCategory.PurchaseReturn => "cet Avoir Fournisseur",
                TransactionCategory.CustomerPayment => "cet Encaissement Client",
                TransactionCategory.SupplierPayment => "ce Paiement Fournisseur",
                _ => "cette Transaction"
            };

            string detailMsg = IsInventoryAdjustmentTransaction
                ? $"Êtes-vous sûr de vouloir annuler définitivement {verb} ?\n\nCette action restaurera les lots FIFO et le stock physique (bloquée si un lot ajouté a déjà été vendu)."
                : (IsReturnTransaction
                    ? $"Êtes-vous sûr de vouloir annuler définitivement {verb} ?\n\nCette action inversera les mouvements FIFO, restaurera les quantités retournables sur la facture d'origine, annulera le mouvement de caisse/imputation et marquera l'avoir comme Annulé."
                    : (IsPaymentTransaction
                        ? $"Êtes-vous sûr de vouloir annuler {verb} de {TotalAmount:N2} DA ?\n\nCette action rétablira le solde/dette du tiers, désallouera les factures concernées et enregistrera une contre-passation en caisse si payé en espèces."
                        : $"Êtes-vous sûr de vouloir annuler définitivement {verb} ?\n\nCette action restaurera les stocks, remboursera les paiements associés, et marquera la transaction comme annulée.\n\nATTENTION : Cette action est IRREVERSIBLE."));

            var dialogResult = System.Windows.MessageBox.Show(
                detailMsg,
                "Confirmation d'annulation",
                System.Windows.MessageBoxButton.YesNo,
                System.Windows.MessageBoxImage.Warning);

            if (dialogResult != MessageBoxResult.Yes) return;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId))
                {
                    System.Windows.MessageBox.Show("Session utilisateur expirée ou introuvable. Veuillez vous reconnecter.", "Session requise", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
                    return;
                }

                var result = await _transactionService.CancelTransactionUnifiedAsync(
                    TransactionId, userId, "Annulation manuelle", Transaction.Category ?? "sale", Transaction.Source);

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
                System.Windows.MessageBox.Show($"Erreur lors de l'annulation : {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
            }
        }

        // --- PE Commands ---
        [RelayCommand]
        private async Task OpenExclusivePaymentAsync()
        {
            if (Transaction == null) return;

            RemainingBalance = Math.Max(0m, Math.Round(TotalAmount - AmountPaid, 2));
            PEAmount = RemainingBalance;
            PEPaymentMethod = "Espèces";

            try
            {
                var regs = await _cashRegisterService.GetOpenRegisterOptionsAsync();
                OpenRegisters = new ObservableCollection<ExpenseRegisterOptionDto>(regs);
                SelectedPERegister = regs.FirstOrDefault();
            }
            catch
            {
                OpenRegisters = new ObservableCollection<ExpenseRegisterOptionDto>();
                SelectedPERegister = null;
            }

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

            if (IsCashPEMethod && SelectedPERegister?.Id == null)
            {
                System.Windows.MessageBox.Show("Aucune caisse ouverte disponible pour un règlement en espèces.", "Caisse requise", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
                return;
            }

            IsPEOverlayVisible = false;

            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var regId = IsCashPEMethod ? SelectedPERegister?.Id : null;
                (bool Success, string Message) result;

                if (Transaction.Category == TransactionCategory.Purchase)
                {
                    result = await _transactionService.ExecuteSupplierExclusivePaymentAsync(
                        TransactionId, PEAmount, PEPaymentMethod, "Non spécifié", userId, regId);
                }
                else
                {
                    result = await _transactionService.ExecuteExclusivePaymentAsync(
                        TransactionId, PEAmount, PEPaymentMethod, "Non spécifié", userId, regId);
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

        [RelayCommand]
        private async Task ViewInvoiceAsync()
        {
            if (string.IsNullOrEmpty(PreOrderId)) return;
            try
            {
                var preOrder = await _preOrderService.GetPreOrderByIdAsync(PreOrderId);
                if (preOrder == null)
                {
                    System.Windows.MessageBox.Show("Document lié introuvable.", "Information", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Information);
                    return;
                }

                var docType = preOrder.Type?.ToLowerInvariant();
                if (docType is "avoir_client" or "avoir_fournisseur")
                {
                    var items = await _preOrderService.GetPreOrderItemsAsync(PreOrderId);
                    var party = new Profile
                    {
                        Id = preOrder.PartyId ?? string.Empty,
                        Name = preOrder.PartyName ?? PartyName,
                        Phone = preOrder.PartyPhone ?? Transaction.PartyPhone
                    };
                    await _pdfGenerationService.GenerateAvoirPdfAsync(preOrder, items, party);
                    return;
                }

                if (docType == "bon_commande")
                {
                    var bcVm = App.AppHost!.Services.GetRequiredService<BonsDeCommandeDetailViewModel>();
                    await bcVm.InitializeAsync(preOrder);

                    var bcWindow = new Window
                    {
                        Title = $"Bon de Commande Lié — {preOrder.ShortId}",
                        Width = 940,
                        Height = 720,
                        MinWidth = 820,
                        MinHeight = 600,
                        WindowStartupLocation = WindowStartupLocation.CenterOwner,
                        ShowInTaskbar = false,
                        Content = new Views.BonsDeCommandeDetailView { DataContext = bcVm }
                    };

                    if (System.Windows.Application.Current?.MainWindow != null && System.Windows.Application.Current.MainWindow.IsVisible)
                    {
                        bcWindow.Owner = System.Windows.Application.Current.MainWindow;
                    }

                    bcVm.CloseRequested += (_, _) => bcWindow.Close();
                    bcVm.ReloadRequested += (_, _) => ReloadRequested?.Invoke(this, EventArgs.Empty);
                    bcWindow.ShowDialog();
                    return;
                }

                var devisVm = App.AppHost!.Services.GetRequiredService<DevisDetailViewModel>();
                await devisVm.InitializeAsync(preOrder);

                var docWindow = new Window
                {
                    Title = $"Document Lié — {preOrder.ShortId}",
                    Width = 940,
                    Height = 720,
                    MinWidth = 820,
                    MinHeight = 600,
                    WindowStartupLocation = WindowStartupLocation.CenterOwner,
                    ShowInTaskbar = false,
                    Content = new Views.DevisDetailView { DataContext = devisVm }
                };

                if (System.Windows.Application.Current?.MainWindow != null && System.Windows.Application.Current.MainWindow.IsVisible)
                {
                    docWindow.Owner = System.Windows.Application.Current.MainWindow;
                }

                devisVm.CloseRequested += (_, _) => docWindow.Close();
                devisVm.ReloadRequested += (_, _) => ReloadRequested?.Invoke(this, EventArgs.Empty);
                docWindow.ShowDialog();
            }
            catch (Exception ex)
            {
                System.Windows.MessageBox.Show($"Impossible d'ouvrir le document lié : {ex.Message}", "Erreur", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Error);
            }
        }

        private async Task LoadPreOrderInfoAsync()
        {
            try
            {
                var preOrderId = await _transactionService.GetPreOrderIdFromTransactionAsync(TransactionId);
                if (!string.IsNullOrEmpty(preOrderId))
                {
                    System.Windows.Application.Current?.Dispatcher?.Invoke(() =>
                    {
                        PreOrderId = preOrderId;
                        OnPropertyChanged(nameof(CanReturnToDraft));
                        OnPropertyChanged(nameof(CanViewLinkedDoc));
                    });
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"LoadPreOrderInfoAsync error: {ex.Message}");
            }
        }
    }
}
