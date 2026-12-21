using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class BonsDeCommandeDetailViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ISupplierService _supplierService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ITransactionService _transactionService;
        private readonly ICashRegisterService _cashRegisterService;

        private List<Product> _cachedProducts = new();
        private List<ExpenseRegisterOptionDto> _cachedRegisters = new();

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested;
        public event EventHandler<string>? OpenPaymentsRequested;
        public event EventHandler<PreOrder>? EditRequested;

        [ObservableProperty] private PreOrder? _selectedBon;
        [ObservableProperty] private Profile? _supplier;
        [ObservableProperty] private ObservableCollection<PreOrderItem> _items = new();
        [ObservableProperty] private string _status = string.Empty;
        [ObservableProperty] private ObservableCollection<TransactionLogWithDetails> _transactionLogs = new();
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private decimal _subTotal;
        [ObservableProperty] private decimal _globalDiscount;
        [ObservableProperty] private decimal _netTotal;

        // PE Properties
        [ObservableProperty] private bool _isPEOverlayVisible;
        [ObservableProperty] private decimal _pEAmount;
        [ObservableProperty] private string _pEPaymentMethod = "Espèces";
        partial void OnPEPaymentMethodChanged(string value)
        {
            OnPropertyChanged(nameof(IsCashPEMethod));
            ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();
        }
        public bool IsCashPEMethod => string.Equals(PEPaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);
        [ObservableProperty] private ObservableCollection<ExpenseRegisterOptionDto> _openPERegisters = new();
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedPERegister;
        [ObservableProperty] private decimal _remainingBalance;
        private TransactionWithParty? _targetPETransaction;

        public ObservableCollection<string> PaymentMethods { get; } = new() { "Espèces", "Chèque", "Virement" };

        public bool IsAdmin => _supabaseService.IsAdmin;
        public bool CanPaySupplierDebt => _supabaseService.HasPermission(DriverPermissionKeys.DebtsPaySupplier);
        public bool CanManageBonDeCommande => _supabaseService.HasPermission(DriverPermissionKeys.PurchasesBonCommande);
        public bool IsConverted => SelectedBon?.IsConverted ?? false;
        public bool CanConvertOrModify => CanManageBonDeCommande && SelectedBon != null && SelectedBon.CanEdit && !IsConverted;
        public bool IsExpired => SelectedBon?.IsExpired ?? false;
        public bool CanMarkSent => CanConvertOrModify && Status == "Brouillon";
        public bool CanMarkConfirmed => CanConvertOrModify && Status is "Brouillon" or "Envoyé";
        public bool CanMarkRefusedOrCancelled => CanConvertOrModify && Status is "Brouillon" or "Envoyé" or "Confirmé";

        public BonsDeCommandeDetailViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            ISupplierService supplierService,
            IPdfGenerationService pdfGenerationService,
            ITransactionService transactionService,
            ICashRegisterService cashRegisterService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _supplierService = supplierService;
            _pdfGenerationService = pdfGenerationService;
            _transactionService = transactionService;
            _cashRegisterService = cashRegisterService;
        }

        public async Task InitializeAsync(
            PreOrder bon,
            List<Product>? preloadedProducts = null,
            List<ExpenseRegisterOptionDto>? preloadedRegisters = null)
        {
            IsLoading = true;
            try
            {
                _cachedProducts = preloadedProducts ?? new List<Product>();
                _cachedRegisters = preloadedRegisters ?? new List<ExpenseRegisterOptionDto>();

                SelectedBon = bon;
                Status = bon.Status ?? "Brouillon";

                var fetchedItems = bon.Items != null && bon.Items.Count > 0
                    ? bon.Items
                    : await _preOrderService.GetPreOrderItemsAsync(bon.Id!);

                Items = new ObservableCollection<PreOrderItem>(fetchedItems ?? Enumerable.Empty<PreOrderItem>());
                SubTotal = Math.Round(Items.Sum(i => i.TotalPrice), 2);
                GlobalDiscount = Math.Round(bon.Discount, 2);
                NetTotal = Math.Round(bon.TotalAmount, 2);

                if (!string.IsNullOrEmpty(bon.PartyId))
                {
                    Supplier = await _supplierService.GetSupplierByIdAsync(bon.PartyId);
                    if (Supplier != null && SelectedBon != null)
                    {
                        SelectedBon.PartyDebt = Supplier.TotalDebt ?? SelectedBon.PartyDebt;
                    }
                }

                var logs = await _transactionService.GetTransactionLogsAsync(bon.Id!, bon.ConvertedTransactionId);
                TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
                NotifyActionFlags();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors du chargement des détails : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        public async Task RefreshAfterPaymentsChangedAsync()
        {
            if (SelectedBon == null) return;
            var logs = await _transactionService.GetTransactionLogsAsync(SelectedBon.Id!, SelectedBon.ConvertedTransactionId);
            TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
        }

        private void NotifyActionFlags()
        {
            OnPropertyChanged(nameof(IsConverted));
            OnPropertyChanged(nameof(CanConvertOrModify));
            OnPropertyChanged(nameof(CanPaySupplierDebt));
            OnPropertyChanged(nameof(CanManageBonDeCommande));
            OnPropertyChanged(nameof(IsExpired));
            OnPropertyChanged(nameof(CanMarkSent));
            OnPropertyChanged(nameof(CanMarkConfirmed));
            OnPropertyChanged(nameof(CanMarkRefusedOrCancelled));
        }

        [RelayCommand]
        private void Close() => CloseRequested?.Invoke(this, EventArgs.Empty);

        [RelayCommand]
        private async Task ChangeStatusAsync(string? newStatus)
        {
            if (SelectedBon == null || string.IsNullOrWhiteSpace(newStatus) || IsConverted) return;

            IsLoading = true;
            try
            {
                await _preOrderService.UpdatePreOrderStatusAsync(SelectedBon.Id!, newStatus);
                SelectedBon.Status = newStatus;
                Status = newStatus;
                NotifyActionFlags();
                var logs = await _transactionService.GetTransactionLogsAsync(SelectedBon.Id!, SelectedBon.ConvertedTransactionId);
                TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Impossible de changer le statut : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ConvertToPurchase()
        {
            if (!CanManageBonDeCommande)
            {
                MessageBox.Show("Permission requise : conversion de bon de commande non autorisée.", "Permission requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            if (SelectedBon == null || IsConverted) return;

            if (_cachedRegisters.Count == 0)
            {
                IsLoading = true;
                try
                {
                    var ws = await _preOrderService.GetPreOrdersWorkspaceAsync("bon_commande", "Tous", null, null, null, null, 1, 1);
                    _cachedRegisters = ws.OpenRegisters;
                }
                finally { IsLoading = false; }
            }

            var dlgVm = new ConvertPreOrderViewModel(_preOrderService, SelectedBon, Items.ToList(), _cachedProducts, _cachedRegisters);
            var win = new ConvertPreOrderWindow(dlgVm);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                win.Owner = Application.Current.MainWindow;

            if (win.ShowDialog() == true && win.ConversionResult != null)
            {
                MessageBox.Show(
                    $"Bon de Commande {win.ConversionResult.DocRef} converti en achat {win.ConversionResult.TxDocRef} avec succès.",
                    "Conversion réussie",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
                Close();
            }
        }

        [RelayCommand]
        private async Task Print()
        {
            if (SelectedBon == null || Supplier == null) return;
            try
            {
                await _pdfGenerationService.GenerateBonDeCommandePdfAsync(SelectedBon, Items.ToList(), Supplier);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la génération du PDF : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private void Edit()
        {
            if (SelectedBon == null) return;
            if (IsConverted)
            {
                MessageBox.Show("Un bon de commande converti ne peut pas être modifié. Utilisez « Retour en Brouillon » d'abord.", "Modification interdite", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            EditRequested?.Invoke(this, SelectedBon);
        }

        [RelayCommand]
        private async Task Delete()
        {
            if (SelectedBon == null || IsConverted) return;
            var result = MessageBox.Show($"Voulez-vous vraiment supprimer le bon de commande {SelectedBon.ShortId} ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (result != MessageBoxResult.Yes) return;

            try
            {
                await _preOrderService.DeletePreOrderAsync(SelectedBon.Id!);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
                Close();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private async Task ViewPurchase()
        {
            if (SelectedBon == null || string.IsNullOrEmpty(SelectedBon.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var tx = await _transactionService.GetTransactionByIdAsync(SelectedBon.ConvertedTransactionId);
                if (tx == null)
                {
                    MessageBox.Show("Bon d'achat lié introuvable.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                    return;
                }

                var detailsVm = new TransactionDetailsViewModel(tx);
                var win = new TransactionDetailsWindow { DataContext = detailsVm };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += (_, _) =>
                {
                    ReloadRequested?.Invoke(this, EventArgs.Empty);
                };

                if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                    win.Owner = Application.Current.MainWindow;

                win.ShowDialog();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de l'ouverture du bon d'achat : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ReturnToBrouillon()
        {
            if (!IsAdmin || SelectedBon == null || string.IsNullOrEmpty(SelectedBon.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var transaction = await _transactionService.GetTransactionByIdAsync(SelectedBon.ConvertedTransactionId);
                if (transaction != null && transaction.AmountPaid > 0)
                {
                    MessageBox.Show(
                        $"Cet achat a déjà reçu un paiement de {transaction.AmountPaid:N2} DA.\n\nAnnulez d'abord les paiements avant de retourner ce bon de commande en brouillon.",
                        "Paiement existant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    OpenPaymentsRequested?.Invoke(this, SelectedBon.ConvertedTransactionId);
                    return;
                }

                var dialogResult = MessageBox.Show(
                    "Êtes-vous sûr de vouloir retourner ce bon de commande en brouillon ?\nCela annulera le bon d'achat généré et retirera les lots FIFO non consommés.",
                    "Confirmation de retour en brouillon",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);

                if (dialogResult != MessageBoxResult.Yes) return;

                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var result = await _transactionService.ExecuteRetourEnBrouillonAsync(SelectedBon.Id!, userId, "Retour en brouillon depuis Bon de Commande");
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

        [RelayCommand]
        private async Task OpenExclusivePayment()
        {
            if (!CanPaySupplierDebt)
            {
                MessageBox.Show("Permission requise : règlement fournisseur non autorisé.", "Permission requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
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

                RemainingBalance = Math.Round(_targetPETransaction.TotalAmount - _targetPETransaction.AmountPaid, 2);
                PEAmount = 0m;
                PEPaymentMethod = "Espèces";

                var regs = (_cachedRegisters != null && _cachedRegisters.Count > 0)
                    ? _cachedRegisters.Where(r => !r.IsClosed).ToList()
                    : await _cashRegisterService.GetOpenRegisterOptionsAsync();
                OpenPERegisters = new ObservableCollection<ExpenseRegisterOptionDto>(regs);
                SelectedPERegister = regs.FirstOrDefault();

                IsPEOverlayVisible = true;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void CancelExclusivePayment() => IsPEOverlayVisible = false;

        [RelayCommand(CanExecute = nameof(CanConfirmPE))]
        private async Task ConfirmExclusivePayment()
        {
            if (_targetPETransaction == null || SelectedBon == null) return;
            if (IsCashPEMethod && SelectedPERegister?.Id == null)
            {
                MessageBox.Show("Veuillez sélectionner une caisse ouverte pour un règlement en espèces.", "Caisse requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            if (IsCashPEMethod && SelectedPERegister!.CurrentBalance < PEAmount)
            {
                MessageBox.Show(
                    $"Solde insuffisant dans « {SelectedPERegister.ShortLabel} » ({SelectedPERegister.CurrentBalance:N2} DA disponibles).",
                    "Solde Caisse Insuffisant", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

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
                    "Paiement exclusif Bon de Commande",
                    userId,
                    IsCashPEMethod ? SelectedPERegister?.Id : null);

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

        private bool CanConfirmPE() => PEAmount > 0m && PEAmount <= RemainingBalance && (!IsCashPEMethod || SelectedPERegister?.Id != null);
        partial void OnPEAmountChanged(decimal value) => ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();
        partial void OnSelectedPERegisterChanged(ExpenseRegisterOptionDto? value) => ConfirmExclusivePaymentCommand.NotifyCanExecuteChanged();
    }
}
