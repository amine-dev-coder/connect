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
        private string _title = "CONNECT - Tableau de bord";

        [ObservableProperty]
        private object? _currentView;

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
        private string _roleSubtitle = "Administration";

        [ObservableProperty]
        private string _roleBadgeText = "Admin";

        partial void OnCurrentViewChanging(object? oldValue, object? newValue)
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

            if (_supabaseService != null)
            {
                _supabaseService.UserPermissionsChanged += OnUserPermissionsChanged;
            }

            ApplyAdminProfile(_supabaseService?.CurrentUserProfile);
            _ = RefreshAdminProfileAsync();

            // Set initial view based on role
            if (IsDriverUser && !IsAdminUser)
                NavigateToDriverDashboard();
            else
                NavigateToDashboard();
        }

        private void OnUserPermissionsChanged(object? sender, EventArgs e)
        {
            System.Windows.Application.Current?.Dispatcher.InvokeAsync(() =>
            {
                NotifyAllPermissionProperties();
                EnsureCurrentViewAuthorized();
            });
        }

        private bool HasPerm(string key) =>
            IsAdminUser || (_supabaseService != null && _supabaseService.HasPermission(key));

        public bool CanNavSalesPos => HasPerm(DriverPermissionKeys.SalesPos);
        public bool CanNavSalesDevis => HasPerm(DriverPermissionKeys.SalesDevis) || HasPerm(DriverPermissionKeys.SalesViewAdminDevis);
        public bool CanNavClientAvoirs => HasPerm(DriverPermissionKeys.ReturnsClientAvoir);
        public bool CanNavCustomerDebts => HasPerm(DriverPermissionKeys.DebtsCollectCustomer);
        public bool CanNavSalesHistory =>
            HasPerm(DriverPermissionKeys.SalesPos) ||
            HasPerm(DriverPermissionKeys.ReturnsClientAvoir) ||
            HasPerm(DriverPermissionKeys.DebtsCollectCustomer) ||
            HasPerm(DriverPermissionKeys.SalesCancelOwn);
        public bool CanNavVentesGroup =>
            CanNavSalesPos || CanNavSalesDevis || CanNavClientAvoirs || CanNavCustomerDebts || CanNavSalesHistory;
        public bool CanNavCustomers =>
            HasPerm(DriverPermissionKeys.CustomersManage) ||
            HasPerm(DriverPermissionKeys.SalesPos) ||
            HasPerm(DriverPermissionKeys.DebtsCollectCustomer);

        public bool CanNavPurchasesCreate => HasPerm(DriverPermissionKeys.PurchasesCreate);
        public bool CanNavBonCommande => HasPerm(DriverPermissionKeys.PurchasesBonCommande);
        public bool CanNavSupplierAvoirs => HasPerm(DriverPermissionKeys.ReturnsSupplierAvoir);
        public bool CanNavSupplierDebts => HasPerm(DriverPermissionKeys.DebtsPaySupplier);
        public bool CanNavPurchasesHistory =>
            HasPerm(DriverPermissionKeys.PurchasesCreate) ||
            HasPerm(DriverPermissionKeys.ReturnsSupplierAvoir) ||
            HasPerm(DriverPermissionKeys.DebtsPaySupplier);
        public bool CanNavAchatsGroup =>
            CanNavPurchasesCreate || CanNavBonCommande || CanNavSupplierAvoirs || CanNavSupplierDebts || CanNavPurchasesHistory;
        public bool CanNavSuppliers =>
            HasPerm(DriverPermissionKeys.SuppliersManage) ||
            HasPerm(DriverPermissionKeys.PurchasesCreate) ||
            HasPerm(DriverPermissionKeys.PurchasesBonCommande) ||
            HasPerm(DriverPermissionKeys.DebtsPaySupplier);

        public bool CanNavDriverCash =>
            IsDriverUser &&
            (HasPerm(DriverPermissionKeys.CashViewBalance) ||
             HasPerm(DriverPermissionKeys.CashTransfer) ||
             HasPerm(DriverPermissionKeys.CashManualEntry));

        private void NotifyAllPermissionProperties()
        {
            OnPropertyChanged(nameof(CanNavSalesPos));
            OnPropertyChanged(nameof(CanNavSalesDevis));
            OnPropertyChanged(nameof(CanNavClientAvoirs));
            OnPropertyChanged(nameof(CanNavCustomerDebts));
            OnPropertyChanged(nameof(CanNavSalesHistory));
            OnPropertyChanged(nameof(CanNavVentesGroup));
            OnPropertyChanged(nameof(CanNavCustomers));
            OnPropertyChanged(nameof(CanNavPurchasesCreate));
            OnPropertyChanged(nameof(CanNavBonCommande));
            OnPropertyChanged(nameof(CanNavSupplierAvoirs));
            OnPropertyChanged(nameof(CanNavSupplierDebts));
            OnPropertyChanged(nameof(CanNavPurchasesHistory));
            OnPropertyChanged(nameof(CanNavAchatsGroup));
            OnPropertyChanged(nameof(CanNavSuppliers));
            OnPropertyChanged(nameof(CanNavDriverCash));
        }

        private void EnsureCurrentViewAuthorized()
        {
            if (IsAdminUser || CurrentView == null) return;

            bool allowed = CurrentView switch
            {
                DriverDashboardViewModel => true,
                ProductsViewModel => true,
                SalesViewModel => CanNavSalesPos,
                PurchasesViewModel => CanNavPurchasesCreate,
                DevisViewModel => CanNavSalesDevis,
                BonsDeCommandeViewModel => CanNavBonCommande,
                CustomersViewModel => CanNavCustomers,
                SuppliersViewModel => CanNavSuppliers,
                VentesHistoriqueViewModel => CanNavSalesHistory,
                AchatsHistoriqueViewModel => CanNavPurchasesHistory,
                DriverCashViewModel => CanNavDriverCash,
                AvoirsViewModel avm => avm.IsClientContext ? CanNavClientAvoirs : CanNavSupplierAvoirs,
                DebtsViewModel dvm => dvm.IsClientContext ? CanNavCustomerDebts : CanNavSupplierDebts,
                _ => false
            };

            if (!allowed)
            {
                NavigateToDriverDashboard();
            }
        }

        private bool RequireNavPermission(bool allowed, string featureName)
        {
            if (allowed) return true;
            System.Windows.MessageBox.Show(
                $"Accès non autorisé : vous ne disposez pas du droit requis pour « {featureName} ».",
                "Permission requise",
                System.Windows.MessageBoxButton.OK,
                System.Windows.MessageBoxImage.Warning);
            if (!IsAdminUser)
                NavigateToDriverDashboard();
            return false;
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
            RoleSubtitle = IsAdminUser ? "Administration" : (IsDriverUser ? "Espace Vendeur" : "Session");
            RoleBadgeText = IsAdminUser ? "Admin" : (IsDriverUser ? "Vendeur" : "");
            NotifyAllPermissionProperties();
        }

        private async System.Threading.Tasks.Task<bool> RequireAdminAsync(string featureName)
        {
            if (_supabaseService == null)
                return false;

            var profile = await _supabaseService.GetCurrentUserProfileAsync(forceRefresh: true);
            ApplyAdminProfile(profile);

            if (profile?.IsActive == false)
            {
                System.Windows.MessageBox.Show(
                    "Ce compte a été désactivé par l'administrateur.",
                    "Compte désactivé",
                    System.Windows.MessageBoxButton.OK,
                    System.Windows.MessageBoxImage.Warning);
                await LogoutAsync();
                return false;
            }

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
            Title = "CONNECT - Tableau de bord";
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
                        case "cash": _ = NavigateToCashRegistersAsync(); break;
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

        public void NavigateToProductsFiltered(string stockFilter)
        {
            Title = "CONNECT - Gestion des Produits";
            var vm = _serviceProvider.GetService(typeof(ProductsViewModel)) as ProductsViewModel;
            if (vm == null) return;
            vm.ApplyInitialStockFilter(stockFilter);
            CurrentView = vm;
        }

        public void NavigateToDebtsFiltered(bool isClientContext, string filterMode)
        {
            if (isClientContext && !RequireNavPermission(CanNavCustomerDebts, "Créances Clients")) return;
            if (!isClientContext && !RequireNavPermission(CanNavSupplierDebts, "Dettes Fournisseurs")) return;

            Title = isClientContext ? "CONNECT - Créances Clients" : "CONNECT - Dettes Fournisseurs";
            var vm = _serviceProvider.GetService(typeof(DebtsViewModel)) as DebtsViewModel;
            if (vm == null) return;
            vm.ApplyRoute(isClientContext, filterMode);
            CurrentView = vm;
        }

        public void NavigateToPipeline(bool hasOpenDevis)
        {
            if (hasOpenDevis)
            {
                if (!RequireNavPermission(CanNavSalesDevis, "Factures Proforma")) return;
                Title = "CONNECT - Factures Proforma (Clients)";
                CurrentView = _serviceProvider.GetService(typeof(DevisViewModel));
            }
            else
            {
                if (!RequireNavPermission(CanNavSalesHistory, "Historique des Ventes")) return;
                Title = "CONNECT - Historique des Ventes";
                CurrentView = _serviceProvider.GetService(typeof(VentesHistoriqueViewModel));
            }
        }

        [RelayCommand]
        private void NavigateToCustomers()
        {
            if (!RequireNavPermission(CanNavCustomers, "Clients")) return;
            Title = "CONNECT - Gestion des Clients";
            CurrentView = _serviceProvider.GetService(typeof(CustomersViewModel));
        }

        [RelayCommand]
        private void NavigateToSuppliers()
        {
            if (!RequireNavPermission(CanNavSuppliers, "Fournisseurs")) return;
            Title = "CONNECT - Gestion des Fournisseurs";
            CurrentView = _serviceProvider.GetService(typeof(SuppliersViewModel));
        }

        [RelayCommand]
        private void NavigateToDevis()
        {
            if (!RequireNavPermission(CanNavSalesDevis, "Factures Proforma")) return;
            Title = "CONNECT - Factures Proforma (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(DevisViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsClient()
        {
            if (!RequireNavPermission(CanNavClientAvoirs, "Avoirs Clients")) return;
            Title = "CONNECT - Avoirs (Clients)";
            var vm = _serviceProvider.GetService(typeof(AvoirsViewModel)) as AvoirsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = true;
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToCustomerDebts()
        {
            if (!RequireNavPermission(CanNavCustomerDebts, "Créances Clients")) return;
            Title = "CONNECT - Créances Clients";
            var vm = _serviceProvider.GetService(typeof(DebtsViewModel)) as DebtsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = true;
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToBonsDeCommande()
        {
            if (!RequireNavPermission(CanNavBonCommande, "Bons de Commande")) return;
            Title = "CONNECT - Bons de Commande (Fournisseurs)";
            CurrentView = _serviceProvider.GetService(typeof(BonsDeCommandeViewModel));
        }

        [RelayCommand]
        private void NavigateToAvoirsFournisseur()
        {
            if (!RequireNavPermission(CanNavSupplierAvoirs, "Avoirs Fournisseurs")) return;
            Title = "CONNECT - Avoirs (Fournisseurs)";
            var vm = _serviceProvider.GetService(typeof(AvoirsViewModel)) as AvoirsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = false;
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToSupplierDebts()
        {
            if (!RequireNavPermission(CanNavSupplierDebts, "Dettes Fournisseurs")) return;
            Title = "CONNECT - Dettes Fournisseurs";
            var vm = _serviceProvider.GetService(typeof(DebtsViewModel)) as DebtsViewModel;
            if (vm != null)
            {
                vm.IsClientContext = false;
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private void NavigateToSales()
        {
            if (!RequireNavPermission(CanNavSalesPos, "Point de vente")) return;
            Title = "CONNECT - Ventes (Clients)";
            CurrentView = _serviceProvider.GetService(typeof(SalesViewModel));
        }

        [RelayCommand]
        private void NavigateToPurchases()
        {
            if (!RequireNavPermission(CanNavPurchasesCreate, "Achats directs")) return;
            Title = "CONNECT - Achats (Entrée de stock)";
            CurrentView = _serviceProvider.GetService(typeof(PurchasesViewModel));
        }

        [RelayCommand]
        private void NavigateToVentesHistorique()
        {
            if (!RequireNavPermission(CanNavSalesHistory, "Historique des Ventes")) return;
            Title = "CONNECT - Historique des Ventes";
            CurrentView = _serviceProvider.GetService(typeof(VentesHistoriqueViewModel));
        }

        [RelayCommand]
        private void NavigateToAchatsHistorique()
        {
            if (!RequireNavPermission(CanNavPurchasesHistory, "Historique des Achats")) return;
            Title = "CONNECT - Historique des Achats";
            CurrentView = _serviceProvider.GetService(typeof(AchatsHistoriqueViewModel));
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToExpensesAsync()
        {
            if (!await RequireAdminAsync("Dépenses")) return;
            Title = "CONNECT - Gestion des Dépenses";
            var vm = (ExpensesViewModel)_serviceProvider.GetService(typeof(ExpensesViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToCashRegistersAsync()
        {
            if (IsDriverUser && !IsAdminUser)
            {
                if (!RequireNavPermission(CanNavDriverCash, "Ma Caisse")) return;
                Title = "CONNECT - Ma Caisse";
                var dvm = _serviceProvider.GetService(typeof(DriverCashViewModel)) as DriverCashViewModel;
                if (dvm != null)
                {
                    _ = dvm.InitializeAsync();
                    CurrentView = dvm;
                }
                return;
            }

            if (!await RequireAdminAsync("Trésorerie")) return;
            Title = "CONNECT - Trésorerie (Caisses)";
            var vm = (CashRegistersViewModel)_serviceProvider.GetService(typeof(CashRegistersViewModel));
            _ = vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToDriverPermissionsAsync()
        {
            if (!await RequireAdminAsync("Droits Vendeurs")) return;
            Title = "CONNECT - Droits & Permissions Vendeurs";
            CurrentView = _serviceProvider.GetService(typeof(DriverPermissionsViewModel));
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToSettingsAsync()
        {
            if (!await RequireAdminAsync("Configuration de l'entreprise")) return;

            Title = "CONNECT - Configuration";
            var vm = (CompanySettingsViewModel)_serviceProvider.GetService(typeof(CompanySettingsViewModel));
            await vm.InitializeAsync();
            CurrentView = vm;
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToCloudBackupsAsync()
        {
            if (!await RequireAdminAsync("Sauvegardes & Restauration")) return;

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
        private async System.Threading.Tasks.Task NavigateToKpiSettingsAsync()
        {
            if (!await RequireAdminAsync("Objectifs & KPIs")) return;
            Title = "CONNECT - Objectifs & KPIs";
            CurrentView = _serviceProvider.GetService(typeof(KpiTargetSettingsViewModel));
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToCollectionRemindersAsync()
        {
            if (!await RequireAdminAsync("Rappels de Recouvrement")) return;
            Title = "CONNECT - Rappels de Recouvrement";
            var vm = _serviceProvider.GetService(typeof(CollectionRemindersViewModel)) as CollectionRemindersViewModel;
            if (vm != null)
            {
                _ = vm.LoadDataAsync();
                CurrentView = vm;
            }
        }

        [RelayCommand]
        private async System.Threading.Tasks.Task NavigateToFinancialReportAsync(string? targetTab)
        {
            if (!await RequireAdminAsync("Rapport Financier")) return;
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
            // OnCurrentViewChanging disposes the outgoing view once cleanly.
            CurrentView = null!;

            if (_supabaseService != null)
            {
                _supabaseService.UserPermissionsChanged -= OnUserPermissionsChanged;
                await _supabaseService.LogoutAsync();
            }

            (_serviceProvider.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.Clear();
            (_serviceProvider.GetService(typeof(ICompanySettingsService)) as ICompanySettingsService)?.InvalidateCache();

            AdminName = "Administrateur";
            AdminInitials = "A";
            IsAdminUser = false;
            IsDriverUser = false;
            RoleSubtitle = "Administration";
            RoleBadgeText = "Admin";
            NotifyAllPermissionProperties();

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
