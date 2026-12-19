using System;
using System.Threading.Tasks;
using System.Windows.Input;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class MainViewModel : ObservableObject
    {
        [ObservableProperty]
        private string _title = "CONNECT - Dashboard";

        [ObservableProperty]
        private object _currentView;

        [ObservableProperty]
        private string _adminName = "Administrateur";

        [ObservableProperty]
        private string _adminInitials = "A";

        [ObservableProperty]
        private bool _isVentesExpanded;

        [ObservableProperty]
        private bool _isAchatsExpanded;

        [ObservableProperty]
        private bool _isSidebarExpanded;

        [ObservableProperty]
        private bool _isAdminUser;

        [ObservableProperty]
        private bool _isDriverUser;

        [ObservableProperty]
        private string _roleSubtitle = "Admin Panel";

        [ObservableProperty]
        private string _roleBadgeText = "Admin";

        partial void OnCurrentViewChanging(object oldValue, object newValue)
        {
            if (oldValue is IDisposable disposable && !ReferenceEquals(oldValue, newValue))
            {
                disposable.Dispose();
            }
        }

        private readonly System.IServiceProvider _serviceProvider;
        private readonly SupabaseService? _supabaseService;

        public MainViewModel(System.IServiceProvider serviceProvider)
        {
            _serviceProvider = serviceProvider;
            _supabaseService = serviceProvider.GetService(typeof(SupabaseService)) as SupabaseService;

            ApplyAdminProfile(_supabaseService?.CurrentUserProfile);
            _ = RefreshAdminProfileAsync();

            // Set initial view based on role
            if (IsDriverUser && !IsAdminUser)
                NavigateToDriverDashboard();
            else
                NavigateToDashboard();
        }

        public async Task RefreshAdminProfileAsync(bool forceRefresh = false)
        {
            if (_supabaseService == null) return;

            var profile = await _supabaseService.GetCurrentUserProfileAsync(forceRefresh);
            bool wasDriver = IsDriverUser;
            ApplyAdminProfile(profile);
            if (!wasDriver && IsDriverUser && CurrentView is DashboardViewModel)
            {
                NavigateToDriverDashboard();
            }
        }

        private void ApplyAdminProfile(Profile? profile)
        {
            var displayName = _supabaseService?.GetCurrentUserDisplayName(profile) ?? "Utilisateur";
            AdminName = displayName;
            AdminInitials = ComputeInitials(displayName);
            var role = profile?.Role?.Trim().ToLowerInvariant();
            IsAdminUser = role == "admin";
            IsDriverUser = role == "driver";
            RoleSubtitle = IsAdminUser ? "Admin Panel" : (IsDriverUser ? "Espace Vendeur" : "Session");
            RoleBadgeText = IsAdminUser ? "Admin" : (IsDriverUser ? "Vendeur" : "");
        }

        private bool RequireAdmin(string featureName)
        {
            if (IsAdminUser) return true;
            System.Windows.MessageBox.Show(
                $"Accès refusé : le module « {featureName} » est réservé aux administrateurs.",
                "Accès restreint",
                System.Windows.MessageBoxButton.OK,
                System.Windows.MessageBoxImage.Warning);
            return false;
        }

        private static string ComputeInitials(string name)
        {
            if (string.IsNullOrWhiteSpace(name))
                return "A";

            var parts = name.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length >= 2)
            {
                return $"{char.ToUpperInvariant(parts[0][0])}{char.ToUpperInvariant(parts[1][0])}";
            }

            return char.ToUpperInvariant(parts[0][0]).ToString();
        }

        [RelayCommand]
        private void NavigateToDashboard()
        {
            if (!IsAdminUser)
            {
                NavigateToDriverDashboard();
                return;
            }
            Title = "CONNECT - Dashboard";
            var vm = _serviceProvider.GetService(typeof(DashboardViewModel)) as DashboardViewModel;
            if (vm != null)
            {
                _ = vm.EnsureInitializedAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToDriverDashboard()
        {
            Title = "CONNECT - Espace Vendeur";
            var vm = _serviceProvider.GetService(typeof(DriverDashboardViewModel)) as DriverDashboardViewModel;
            if (vm != null)
            {
                vm.SetNavigator(target =>
                {
                    switch (target)
                    {
                        case "sales": NavigateToSales(); break;
                        case "debts": NavigateToCustomerDebts(); break;
                        case "cash": NavigateToCashRegisters(); break;
                    }
                });
                _ = vm.InitializeAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToProducts()
        {
            Title = "CONNECT - Gestion des Produits";
            CurrentView = _serviceProvider.GetService(typeof(ProductsViewModel));
        }

        [RelayCommand]
        private void NavigateToCustomers()
        {
            Title = "CONNECT - Gestion des Clients";
            CurrentView = _serviceProvider.GetService(typeof(CustomersViewModel));
        }

        [RelayCommand]
        private void NavigateToSuppliers()
        {
            Title = "CONNECT - Gestion des Fournisseurs";
            CurrentView = _serviceProvider.GetService(typeof(SuppliersViewModel));
        }

        [RelayCommand]
        private void NavigateToDevis()
        {
            Title = "CONNECT - Factures Proforma (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(DevisViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsClient()
        {
            Title = "CONNECT - Avoirs (Clients)";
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
            Title = "CONNECT - Créances Clients";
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
            Title = "CONNECT - Bons de Commande (Fournisseurs)";
            CurrentView = _serviceProvider.GetService(typeof(BonsDeCommandeViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsFournisseur()
        {
            Title = "CONNECT - Avoirs (Fournisseurs)";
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
            Title = "CONNECT - Dettes Fournisseurs";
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
            Title = "CONNECT - Ventes (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(SalesViewModel));
        }

        [RelayCommand]
        private void NavigateToPurchases()
        {
            Title = "CONNECT - Achats (Entrée de stock)";
            CurrentView = _serviceProvider.GetService(typeof(PurchasesViewModel));
        }

        [RelayCommand]
        private void NavigateToVentesHistorique()
        {
            Title = "CONNECT - Historique des Ventes";
            CurrentView = _serviceProvider.GetService(typeof(VentesHistoriqueViewModel));
        }

        [RelayCommand]
        private void NavigateToAchatsHistorique()
        {
            Title = "CONNECT - Historique des Achats";
            CurrentView = _serviceProvider.GetService(typeof(AchatsHistoriqueViewModel));
        }

        [RelayCommand]
        private void NavigateToExpenses()
        {
            if (!RequireAdmin("Dépenses")) return;
            Title = "CONNECT - Gestion des Dépenses";
            var vm = (ExpensesViewModel)_serviceProvider.GetService(typeof(ExpensesViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private void NavigateToCashRegisters()
        {
            if (IsDriverUser && !IsAdminUser)
            {
                Title = "CONNECT - Ma Caisse";
                var dvm = _serviceProvider.GetService(typeof(DriverCashViewModel)) as DriverCashViewModel;
                if (dvm != null)
                {
                    _ = dvm.InitializeAsync();
                    CurrentView = dvm;
                }
                return;
            }

            if (!RequireAdmin("Trésorerie")) return;
            Title = "CONNECT - Trésorerie (Caisses)";
            var vm = (CashRegistersViewModel)_serviceProvider.GetService(typeof(CashRegistersViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToSettingsAsync()
        {
            var profile = _supabaseService?.CurrentUserProfile ?? await (_supabaseService?.GetCurrentUserProfileAsync() ?? Task.FromResult<Profile?>(null));
            if (profile == null || !string.Equals(profile.Role?.Trim(), "admin", StringComparison.OrdinalIgnoreCase))
            {
                System.Windows.MessageBox.Show(
                    "Accès refusé : seul un administrateur peut modifier la configuration de l'entreprise.",
                    "Accès restreint",
                    System.Windows.MessageBoxButton.OK,
                    System.Windows.MessageBoxImage.Warning);
                return;
            }

            Title = "CONNECT - Configuration";
            var vm = (CompanySettingsViewModel)_serviceProvider.GetService(typeof(CompanySettingsViewModel));
            await vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToCloudBackupsAsync()
        {
            var profile = _supabaseService?.CurrentUserProfile ?? await (_supabaseService?.GetCurrentUserProfileAsync() ?? Task.FromResult<Profile?>(null));
            if (profile == null || !string.Equals(profile.Role?.Trim(), "admin", StringComparison.OrdinalIgnoreCase))
            {
                System.Windows.MessageBox.Show(
                    "Accès refusé : seul un administrateur peut accéder au module Sauvegardes & Restauration.",
                    "Accès restreint",
                    System.Windows.MessageBoxButton.OK,
                    System.Windows.MessageBoxImage.Warning);
                return;
            }

            Title = "CONNECT - Sauvegardes & Restauration";
            var vm = _serviceProvider.GetService(typeof(CloudBackupViewModel)) as CloudBackupViewModel;
            if (vm != null)
            {
                vm.ReloginRequired += (_, _) =>
                    _ = System.Windows.Application.Current?.Dispatcher.InvokeAsync(LogoutAsync);
                CurrentView = vm;
                await vm.InitializeAsync();
            }
        }

        [RelayCommand]
        private void NavigateToKpiSettings()
        {
            if (!RequireAdmin("Objectifs & KPIs")) return;
            Title = "CONNECT - Objectifs & KPIs";
            CurrentView = _serviceProvider.GetService(typeof(KpiTargetSettingsViewModel));
        }

        [RelayCommand]
        private void NavigateToInventory()
        {
            if (!RequireAdmin("Gestion des Stocks")) return;
            Title = "CONNECT - Gestion des Stocks (FIFO)";
            CurrentView = _serviceProvider.GetService(typeof(InventoryViewModel));
        }

        [RelayCommand]
        private void NavigateToCollectionReminders()
        {
            if (!RequireAdmin("Rappels de Recouvrement")) return;
            Title = "CONNECT - Rappels de Recouvrement";
            var vm = _serviceProvider.GetService(typeof(CollectionRemindersViewModel)) as CollectionRemindersViewModel;
            if (vm != null)
            {
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToFinancialReport(string? targetTab)
        {
            if (!RequireAdmin("Rapport Financier")) return;
            Title = "CONNECT - Analytique & Rapports Financiers";
            var vm = _serviceProvider.GetService(typeof(AnalyticsViewModel)) as AnalyticsViewModel;
            if (vm == null) return;

            DateTime? sDate = null;
            DateTime? eDate = null;
            var dashboardVm = _serviceProvider.GetService(typeof(DashboardViewModel)) as DashboardViewModel;
            if (dashboardVm != null)
            {
                var dateRange = dashboardVm.GetCurrentDateRange();
                if (DateTime.TryParse(dateRange.StartDate, out var parsedStart)) sDate = parsedStart;
                if (DateTime.TryParse(dateRange.EndDate, out var parsedEnd)) eDate = parsedEnd;
            }

            string tab = "PnL";
            string subTab = "CustomerDebts";
            if (!string.IsNullOrWhiteSpace(targetTab))
            {
                var parts = targetTab.Split('|');
                tab = parts[0];
                if (parts.Length > 1 && !string.IsNullOrWhiteSpace(parts[1]))
                {
                    subTab = parts[1];
                }
            }

            _ = vm.InitializeWithRouteAsync(tab, subTab, sDate, eDate);
            CurrentView = vm;
        }

        [RelayCommand]
        private async Task LogoutAsync()
        {
            if (CurrentView is IDisposable disposable)
            {
                disposable.Dispose();
            }
            CurrentView = null!;

            if (_supabaseService != null)
            {
                await _supabaseService.LogoutAsync();
            }

            (_serviceProvider.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.Clear();
            (_serviceProvider.GetService(typeof(ICompanySettingsService)) as ICompanySettingsService)?.InvalidateCache();

            AdminName = "Administrateur";
            AdminInitials = "A";
            IsAdminUser = false;
            IsDriverUser = false;
            RoleSubtitle = "Admin Panel";
            RoleBadgeText = "Admin";

            var dashboardVm = _serviceProvider.GetService(typeof(DashboardViewModel)) as DashboardViewModel;
            dashboardVm?.ResetState();

            var previousWindow = System.Windows.Application.Current.MainWindow;
            var loginWindow = _serviceProvider.GetService(typeof(Views.LoginWindow)) as Views.LoginWindow
                ?? new Views.LoginWindow((LoginViewModel)_serviceProvider.GetService(typeof(LoginViewModel))!);

            System.Windows.Application.Current.MainWindow = loginWindow;
            loginWindow.Show();
            previousWindow?.Close();
        }
    }
}
