using System.Windows.Input;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class MainViewModel : ObservableObject
    {
        [ObservableProperty]
        private string _title = "StoreFlow ERP - Dashboard";

        [ObservableProperty]
        private object _currentView;

        [ObservableProperty]
        private string _adminName = "Administrateur";

        [ObservableProperty]
        private bool _isVentesExpanded;

        [ObservableProperty]
        private bool _isAchatsExpanded;

        [ObservableProperty]
        private bool _isSidebarExpanded;

        private readonly System.IServiceProvider _serviceProvider;

        public MainViewModel(System.IServiceProvider serviceProvider)
        {
            _serviceProvider = serviceProvider;
            // Set initial view
            NavigateToDashboard();
        }

        [RelayCommand]
        private void NavigateToDashboard()
        {
            Title = "StoreFlow ERP - Dashboard";
            CurrentView = _serviceProvider.GetService(typeof(DashboardViewModel));
        }

        [RelayCommand]
        private void NavigateToProducts()
        {
            Title = "StoreFlow ERP - Gestion des Produits";
            var vm = (ProductsViewModel)_serviceProvider.GetService(typeof(ProductsViewModel));
            if (vm != null)
            {
                vm.LoadProductsCommand.Execute(null);
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToCustomers()
        {
            Title = "StoreFlow ERP - Gestion des Clients";
            CurrentView = _serviceProvider.GetService(typeof(CustomersViewModel));
        }

        [RelayCommand]
        private void NavigateToSuppliers()
        {
            Title = "StoreFlow ERP - Gestion des Fournisseurs";
            CurrentView = _serviceProvider.GetService(typeof(SuppliersViewModel));
        }

        [RelayCommand]
        private void NavigateToDevis()
        {
            Title = "StoreFlow ERP - Factures Proforma (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(DevisViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsClient()
        {
            Title = "StoreFlow ERP - Avoirs (Clients)";
            var vm = _serviceProvider.GetService(typeof(AvoirsViewModel)) as AvoirsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = true;
                vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToCustomerDebts()
        {
            Title = "StoreFlow ERP - Créances Clients";
            var vm = _serviceProvider.GetService(typeof(DebtsViewModel)) as DebtsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = true;
                vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToBonsDeCommande()
        {
            Title = "StoreFlow ERP - Bons de Commande (Fournisseurs)";
            CurrentView = _serviceProvider.GetService(typeof(BonsDeCommandeViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsFournisseur()
        {
            Title = "StoreFlow ERP - Avoirs (Fournisseurs)";
            var vm = _serviceProvider.GetService(typeof(AvoirsViewModel)) as AvoirsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = false;
                vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToSupplierDebts()
        {
            Title = "StoreFlow ERP - Dettes Fournisseurs";
            var vm = _serviceProvider.GetService(typeof(DebtsViewModel)) as DebtsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = false;
                vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToSales()
        {
            Title = "StoreFlow ERP - Ventes (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(SalesViewModel));
        }

        [RelayCommand]
        private void NavigateToPurchases()
        {
            Title = "StoreFlow ERP - Achats (Entrée de stock)";
            CurrentView = _serviceProvider.GetService(typeof(PurchasesViewModel));
        }

        [RelayCommand]
        private void NavigateToVentesHistorique()
        {
            Title = "StoreFlow ERP - Historique des Ventes";
            CurrentView = _serviceProvider.GetService(typeof(VentesHistoriqueViewModel));
        }

        [RelayCommand]
        private void NavigateToAchatsHistorique()
        {
            Title = "StoreFlow ERP - Historique des Achats";
            CurrentView = _serviceProvider.GetService(typeof(AchatsHistoriqueViewModel));
        }

        [RelayCommand]
        private void NavigateToJournalPE()
        {
            Title = "StoreFlow ERP - Journal des Paiements Exclusifs";
            CurrentView = _serviceProvider.GetService(typeof(JournalPEViewModel));
        }

        [RelayCommand]
        private void NavigateToExpenses()
        {
            Title = "StoreFlow ERP - Gestion des Dépenses";
            var vm = (ExpensesViewModel)_serviceProvider.GetService(typeof(ExpensesViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private void NavigateToCashRegisters()
        {
            Title = "StoreFlow ERP - Trésorerie (Caisses)";
            var vm = (CashRegistersViewModel)_serviceProvider.GetService(typeof(CashRegistersViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToSettingsAsync()
        {
            Title = "StoreFlow ERP - Configuration";
            var vm = (CompanySettingsViewModel)_serviceProvider.GetService(typeof(CompanySettingsViewModel));
            await vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private void NavigateToInventory()
        {
            Title = "StoreFlow ERP - Gestion des Stocks (FIFO)";
            CurrentView = _serviceProvider.GetService(typeof(InventoryViewModel));
        }

        [RelayCommand]
        private void NavigateToFinancialReport()
        {
            Title = "StoreFlow ERP - Analytique & Rapports Financiers";
            var vm = (AnalyticsViewModel)_serviceProvider.GetService(typeof(AnalyticsViewModel));
            CurrentView = vm;
        }

        [RelayCommand]
        private void Logout()
        {
            var supabaseService = (SupabaseService)_serviceProvider.GetService(typeof(SupabaseService));
            supabaseService?.Logout();
            
            // Re-open Login Window
            MainWindow loginWindow = (MainWindow)_serviceProvider.GetService(typeof(MainWindow));
            loginWindow.Show();
            
            // Close main window
            System.Windows.Application.Current.MainWindow.Close();
            System.Windows.Application.Current.MainWindow = loginWindow;
        }
    }
}
