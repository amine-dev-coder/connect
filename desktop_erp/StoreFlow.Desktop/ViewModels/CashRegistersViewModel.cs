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

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CashRegistersViewModel : ObservableObject
    {
        private readonly ICashRegisterService _cashRegisterService;

        // Toutes les caisses récupérées depuis la base
        private List<CashRegister> _allRegisters = new();

        [ObservableProperty]
        private ObservableCollection<CashRegister> _employeeRegisters = new();

        [ObservableProperty]
        private string _registerFilter = "Toutes";
        public List<string> AvailableFilters { get; } = new List<string> { "Toutes", "Ouvertes", "Fermées" };

        [ObservableProperty]
        private CashRegister? _myOpenRegister;

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _recentTransactions = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatusMessage))]
        private string _statusMessage = string.Empty;

        public bool HasStatusMessage => !string.IsNullOrWhiteSpace(StatusMessage);

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasErrorMessage))]
        private string _errorMessage = string.Empty;

        public bool HasErrorMessage => !string.IsNullOrWhiteSpace(ErrorMessage);

        [ObservableProperty]
        private TreasuryDashboardData? _dashboardData;

        [ObservableProperty]
        private bool _isAdmin = true; // Pour les tests, on assume le rôle Admin

        [ObservableProperty]
        private CashRegister? _selectedEmployeeRegister;

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _selectedRegisterTransactions = new();

        // --- Modals State ---
        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isOpeningModalVisible;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isClosingModalVisible;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isTransferModalVisible;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsAnyModalVisible))]
        private bool _isDetailsModalVisible;

        public bool IsAnyModalVisible => IsOpeningModalVisible || IsClosingModalVisible || IsTransferModalVisible || IsDetailsModalVisible;

        // --- Form Properties ---
        [ObservableProperty]
        private decimal _openingBalanceForm;

        [ObservableProperty]
        private decimal _actualClosingBalanceForm;

        [ObservableProperty]
        private string _discrepancyReasonForm = string.Empty;

        public decimal ComputedDiscrepancy => MyOpenRegister != null ? ActualClosingBalanceForm - MyOpenRegister.CurrentBalance : 0;

        [ObservableProperty]
        private decimal _transferAmountForm;

        [ObservableProperty]
        private string _transferDescriptionForm = string.Empty;

        [ObservableProperty]
        private CashRegister? _selectedDestinationRegister;

        [ObservableProperty]
        private ObservableCollection<CashRegister> _availableDestinationRegisters = new();

        public CashRegistersViewModel(ICashRegisterService cashRegisterService)
        {
            _cashRegisterService = cashRegisterService;
        }

        public async Task InitializeAsync()
        {
            await LoadDashboardDataAsync();
        }

        [RelayCommand]
        public async Task LoadDashboardDataAsync()
        {
            IsLoading = true;
            ErrorMessage = string.Empty;
            
            try
            {
                MyOpenRegister = await _cashRegisterService.GetMyOpenRegisterAsync();
                
                _allRegisters = (await _cashRegisterService.GetAllRegistersAsync()).ToList();
                ApplyFilter();

                if (IsAdmin)
                {
                    DashboardData = await _cashRegisterService.GetTreasuryDashboardAsync();
                }

                if (MyOpenRegister != null)
                {
                    var trans = await _cashRegisterService.GetRegisterTransactionsAsync(MyOpenRegister.Id!);
                    RecentTransactions = new ObservableCollection<CashTransaction>(trans.Take(50));
                }
                else
                {
                    RecentTransactions.Clear();
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage($"Erreur lors du chargement du tableau de bord : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnRegisterFilterChanged(string value)
        {
            ApplyFilter();
        }

        private void ApplyFilter()
        {
            if (_allRegisters == null) return;
            
            IEnumerable<CashRegister> filtered = _allRegisters;
            
            if (RegisterFilter == "Ouvertes")
                filtered = filtered.Where(r => !r.IsClosed);
            else if (RegisterFilter == "Fermées")
                filtered = filtered.Where(r => r.IsClosed);
                
            EmployeeRegisters = new ObservableCollection<CashRegister>(filtered);
        }

        partial void OnActualClosingBalanceFormChanged(decimal value)
        {
            OnPropertyChanged(nameof(ComputedDiscrepancy));
        }

        // --- Opening ---
        [RelayCommand]
        private void ShowOpenModal()
        {
            OpeningBalanceForm = 0;
            IsOpeningModalVisible = true;
        }

        [RelayCommand]
        private async Task ConfirmOpenAsync()
        {
            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.OpenRegisterAsync(OpeningBalanceForm);
                if (success)
                {
                    ShowStatusMessage("Caisse ouverte avec succès.");
                    IsOpeningModalVisible = false;
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        // --- Closing ---
        [RelayCommand]
        private void ShowCloseModal()
        {
            if (MyOpenRegister == null) return;
            ActualClosingBalanceForm = MyOpenRegister.CurrentBalance; // Pre-fill with expected
            DiscrepancyReasonForm = string.Empty;
            IsClosingModalVisible = true;
        }

        [RelayCommand]
        private async Task ConfirmCloseAsync()
        {
            if (MyOpenRegister == null) return;

            if (ComputedDiscrepancy != 0 && string.IsNullOrWhiteSpace(DiscrepancyReasonForm))
            {
                MessageBox.Show("Vous avez un écart de caisse. Le motif est obligatoire.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var result = MessageBox.Show($"Êtes-vous sûr de vouloir clôturer cette caisse avec un solde réel de {ActualClosingBalanceForm} DZD ?", "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (result != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.CloseRegisterAsync(MyOpenRegister.Id!, ActualClosingBalanceForm, DiscrepancyReasonForm);
                if (success)
                {
                    ShowStatusMessage("Caisse clôturée.");
                    IsClosingModalVisible = false;
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        // --- Transfer ---
        [RelayCommand]
        private void ShowTransferModal()
        {
            if (MyOpenRegister == null) return;

            var others = _allRegisters.Where(r => r.IsClosed == false && r.Id != MyOpenRegister.Id).ToList();
            AvailableDestinationRegisters = new ObservableCollection<CashRegister>(others);
            SelectedDestinationRegister = AvailableDestinationRegisters.FirstOrDefault();
            
            TransferAmountForm = 0;
            TransferDescriptionForm = string.Empty;
            IsTransferModalVisible = true;
        }

        [RelayCommand]
        private async Task ConfirmTransferAsync()
        {
            if (MyOpenRegister == null) return;
            if (SelectedDestinationRegister == null)
            {
                MessageBox.Show("Veuillez sélectionner une caisse de destination.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            if (TransferAmountForm <= 0 || TransferAmountForm > MyOpenRegister.CurrentBalance)
            {
                MessageBox.Show("Montant invalide ou insuffisant.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var result = MessageBox.Show($"Confirmez-vous le transfert de {TransferAmountForm} vers la caisse de {SelectedDestinationRegister.DriverId} ?", "Transfert", MessageBoxButton.YesNo, MessageBoxImage.Question);
            if (result != MessageBoxResult.Yes) return;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                var (success, msg) = await _cashRegisterService.TransferFundsAsync(MyOpenRegister.Id!, SelectedDestinationRegister.Id!, TransferAmountForm, TransferDescriptionForm);
                if (success)
                {
                    ShowStatusMessage("Transfert réussi.");
                    IsTransferModalVisible = false;
                    await LoadDashboardDataAsync();
                }
                else
                {
                    ShowErrorMessage(msg);
                }
            }
            catch (Exception ex)
            {
                ShowErrorMessage(ex.Message);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void CancelModal()
        {
            IsOpeningModalVisible = false;
            IsClosingModalVisible = false;
            IsTransferModalVisible = false;
            IsDetailsModalVisible = false;
            OpeningBalanceForm = 0;
            ActualClosingBalanceForm = 0;
            DiscrepancyReasonForm = string.Empty;
            TransferAmountForm = 0;
            TransferDescriptionForm = string.Empty;
            SelectedDestinationRegister = null;
        }

        [RelayCommand]
        private async Task ShowRegisterDetailsAsync(CashRegister register)
        {
            if (register == null) return;
            
            SelectedEmployeeRegister = register;
            IsDetailsModalVisible = true;
            ErrorMessage = string.Empty;
            
            try
            {
                var trans = await _cashRegisterService.GetRegisterTransactionsAsync(register.Id!);
                SelectedRegisterTransactions = new ObservableCollection<CashTransaction>(trans);
            }
            catch (Exception ex)
            {
                ShowErrorMessage($"Erreur chargement transactions : {ex.Message}");
            }
        }

        private void ShowStatusMessage(string message)
        {
            StatusMessage = message;
            ClearMessageAfterDelay(true);
        }

        private void ShowErrorMessage(string message)
        {
            ErrorMessage = message;
            ClearMessageAfterDelay(false);
        }

        private void ClearMessageAfterDelay(bool isStatus)
        {
            var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            timer.Tick += (s, e) =>
            {
                if (isStatus) StatusMessage = string.Empty;
                else ErrorMessage = string.Empty;
                timer.Stop();
            };
            timer.Start();
        }
    }
}
