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
    public partial class DevisDetailViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly ICustomerService _customerService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ITransactionService _transactionService;
        private readonly ICashRegisterService _cashRegisterService;

        private List<Product> _cachedProducts = new();
        private List<ExpenseRegisterOptionDto> _cachedRegisters = new();

        public event EventHandler? CloseRequested;
        public event EventHandler? ReloadRequested;
        public event EventHandler<string>? OpenPaymentsRequested;
        public event EventHandler<PreOrder>? EditRequested;

        [ObservableProperty] private PreOrder? _selectedDevis;
        [ObservableProperty] private Profile? _client;
        [ObservableProperty] private ObservableCollection<PreOrderItem> _items = new();
        [ObservableProperty] private string _status = string.Empty;
        [ObservableProperty] private ObservableCollection<TransactionLogWithDetails> _transactionLogs = new();
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private decimal _subTotal;
        [ObservableProperty] private decimal _globalDiscount;
        [ObservableProperty] private decimal _netTotal;
        [ObservableProperty] private bool _visibleToDrivers;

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
        public bool CanCollectCustomerDebt => _supabaseService.HasPermission(DriverPermissionKeys.DebtsCollectCustomer);
        public bool CanManageDevis => _supabaseService.HasPermission(DriverPermissionKeys.SalesDevis);

        public bool IsConverted => SelectedDevis?.IsConverted ?? false;
        public bool CanConvertOrModify => CanManageDevis && SelectedDevis != null && SelectedDevis.CanEdit && !IsConverted;
        public bool IsExpired => SelectedDevis?.IsExpired ?? false;
        public bool CanMarkSent => CanConvertOrModify && Status == "Brouillon";
        public bool CanMarkConfirmed => CanConvertOrModify && Status is "Brouillon" or "Envoyé";
        public bool CanMarkRefusedOrCancelled => CanConvertOrModify && Status is "Brouillon" or "Envoyé" or "Confirmé";

        public DevisDetailViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            ICustomerService customerService,
            IPdfGenerationService pdfGenerationService,
            ITransactionService transactionService,
            ICashRegisterService cashRegisterService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _customerService = customerService;
            _pdfGenerationService = pdfGenerationService;
            _transactionService = transactionService;
            _cashRegisterService = cashRegisterService;
        }

        public async Task InitializeAsync(
            PreOrder devis,
            List<Product>? preloadedProducts = null,
            List<ExpenseRegisterOptionDto>? preloadedRegisters = null)
        {
            IsLoading = true;
            try
            {
                _cachedProducts = preloadedProducts ?? new List<Product>();
                _cachedRegisters = preloadedRegisters ?? new List<ExpenseRegisterOptionDto>();

                SelectedDevis = devis;
                Status = devis.Status ?? "Brouillon";
                VisibleToDrivers = devis.VisibleToDrivers;

                var fetchedItems = devis.Items != null && devis.Items.Count > 0
                    ? devis.Items
                    : await _preOrderService.GetPreOrderItemsAsync(devis.Id!);

                Items = new ObservableCollection<PreOrderItem>(fetchedItems ?? Enumerable.Empty<PreOrderItem>());
                SubTotal = Math.Round(Items.Sum(i => i.TotalPrice), 2);
                GlobalDiscount = Math.Round(devis.Discount, 2);
                NetTotal = Math.Round(devis.TotalAmount, 2);

                if (!string.IsNullOrEmpty(devis.PartyId))
                {
                    Client = await _customerService.GetCustomerByIdAsync(devis.PartyId);
                    if (Client != null && SelectedDevis != null)
                    {
                        SelectedDevis.PartyDebt = Client.TotalDebt ?? SelectedDevis.PartyDebt;
                    }
                }

                var logs = await _transactionService.GetTransactionLogsAsync(devis.Id!, devis.ConvertedTransactionId);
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
            if (SelectedDevis == null) return;
            var logs = await _transactionService.GetTransactionLogsAsync(SelectedDevis.Id!, SelectedDevis.ConvertedTransactionId);
            TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
        }

        private void NotifyActionFlags()
        {
            OnPropertyChanged(nameof(IsConverted));
            OnPropertyChanged(nameof(CanConvertOrModify));
            OnPropertyChanged(nameof(CanCollectCustomerDebt));
            OnPropertyChanged(nameof(CanManageDevis));
            OnPropertyChanged(nameof(IsExpired));
            OnPropertyChanged(nameof(CanMarkSent));
            OnPropertyChanged(nameof(CanMarkConfirmed));
            OnPropertyChanged(nameof(CanMarkRefusedOrCancelled));
        }

        [RelayCommand]
        private void Close() => CloseRequested?.Invoke(this, EventArgs.Empty);

        [RelayCommand]
        private async Task ToggleDriverVisibilityAsync()
        {
            if (!IsAdmin || SelectedDevis == null || !Guid.TryParse(SelectedDevis.Id, out var docGuid)) return;

            IsLoading = true;
            try
            {
                bool next = !VisibleToDrivers;
                var applied = await _preOrderService.SetPreOrderDriverVisibilityAsync(docGuid, next);
                VisibleToDrivers = applied;
                SelectedDevis.VisibleToDrivers = applied;
                var logs = await _transactionService.GetTransactionLogsAsync(SelectedDevis.Id!, SelectedDevis.ConvertedTransactionId);
                TransactionLogs = new ObservableCollection<TransactionLogWithDetails>(logs);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur visibilité Mobile : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally { IsLoading = false; }
        }

        [RelayCommand]
        private async Task ChangeStatusAsync(string? newStatus)
        {
            if (SelectedDevis == null || string.IsNullOrWhiteSpace(newStatus) || IsConverted) return;

            IsLoading = true;
            try
            {
                await _preOrderService.UpdatePreOrderStatusAsync(SelectedDevis.Id!, newStatus);
                SelectedDevis.Status = newStatus;
                Status = newStatus;
                NotifyActionFlags();
                var logs = await _transactionService.GetTransactionLogsAsync(SelectedDevis.Id!, SelectedDevis.ConvertedTransactionId);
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
        private async Task ConvertToInvoice()
        {
            if (!CanManageDevis)
            {
                MessageBox.Show("Permission requise : conversion de proforma non autorisée.", "Permission requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            if (SelectedDevis == null || IsConverted) return;

            if (_cachedProducts.Count == 0 || _cachedRegisters.Count == 0)
            {
                IsLoading = true;
                try
                {
                    var ws = await _preOrderService.GetPreOrdersWorkspaceAsync("devis", "Tous", null, null, null, null, 1, 1);
                    if (_cachedProducts.Count == 0) _cachedProducts = ws.Products;
                    if (_cachedRegisters.Count == 0) _cachedRegisters = ws.OpenRegisters;
                }
                finally { IsLoading = false; }
            }

            var dlgVm = new ConvertPreOrderViewModel(_preOrderService, SelectedDevis, Items.ToList(), _cachedProducts, _cachedRegisters);
            var win = new ConvertPreOrderWindow(dlgVm);
            if (Application.Current?.MainWindow != null && Application.Current.MainWindow.IsVisible)
                win.Owner = Application.Current.MainWindow;

            if (win.ShowDialog() == true && win.ConversionResult != null)
            {
                MessageBox.Show(
                    $"Facture Proforma {win.ConversionResult.DocRef} convertie en facture {win.ConversionResult.TxDocRef} avec succès.",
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
            if (SelectedDevis == null || Client == null) return;
            try
            {
                await _pdfGenerationService.GenerateDevisPdfAsync(SelectedDevis, Items.ToList(), Client);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la génération du PDF : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private void Edit()
        {
            if (SelectedDevis == null) return;
            if (IsConverted)
            {
                MessageBox.Show("Une facture proforma convertie ne peut pas être modifiée. Utilisez « Retour en Brouillon » d'abord.", "Modification interdite", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            EditRequested?.Invoke(this, SelectedDevis);
        }

        [RelayCommand]
        private async Task Delete()
        {
            if (SelectedDevis == null || IsConverted) return;
            var result = MessageBox.Show($"Voulez-vous vraiment supprimer la facture proforma {SelectedDevis.ShortId} ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            if (result != MessageBoxResult.Yes) return;

            try
            {
                await _preOrderService.DeletePreOrderAsync(SelectedDevis.Id!);
                ReloadRequested?.Invoke(this, EventArgs.Empty);
                Close();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        [RelayCommand]
        private async Task ViewInvoice()
        {
            if (SelectedDevis == null || string.IsNullOrEmpty(SelectedDevis.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var tx = await _transactionService.GetTransactionByIdAsync(SelectedDevis.ConvertedTransactionId);
                if (tx == null)
                {
                    MessageBox.Show("Facture liée introuvable.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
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
                MessageBox.Show($"Erreur lors de l'ouverture de la facture : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task ReturnToBrouillon()
        {
            if (!IsAdmin || SelectedDevis == null || string.IsNullOrEmpty(SelectedDevis.ConvertedTransactionId)) return;

            IsLoading = true;
            try
            {
                var transaction = await _transactionService.GetTransactionByIdAsync(SelectedDevis.ConvertedTransactionId);
                if (transaction != null && transaction.AmountPaid > 0)
                {
                    MessageBox.Show(
                        $"Cette facture a déjà reçu un paiement de {transaction.AmountPaid:N2} DA.\n\nAnnulez d'abord les paiements avant de retourner cette facture proforma en brouillon.",
                        "Paiement existant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    OpenPaymentsRequested?.Invoke(this, SelectedDevis.ConvertedTransactionId);
                    return;
                }

                var dialogResult = MessageBox.Show(
                    "Êtes-vous sûr de vouloir retourner cette facture proforma en brouillon ?\nCela annulera la facture générée et restaurera les stocks.",
                    "Confirmation de retour en brouillon",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);

                if (dialogResult != MessageBoxResult.Yes) return;

                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (string.IsNullOrEmpty(userId)) return;

                var result = await _transactionService.ExecuteRetourEnBrouillonAsync(SelectedDevis.Id!, userId, "Retour en brouillon depuis Proforma");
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
            if (!CanCollectCustomerDebt)
            {
                MessageBox.Show("Permission requise : encaissement des créances non autorisé.", "Permission requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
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
            if (_targetPETransaction == null || SelectedDevis == null) return;
            if (IsCashPEMethod && SelectedPERegister?.Id == null)
            {
                MessageBox.Show("Veuillez sélectionner une caisse ouverte pour un encaissement en espèces.", "Caisse requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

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
                    "Paiement exclusif Proforma",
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
