using System.Windows;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop
{
    public partial class App : Application
    {
        public static IHost? AppHost { get; private set; }

        public App()
        {
            AppHost = Host.CreateDefaultBuilder()
                .ConfigureServices((hostContext, services) =>
                {
                    // Add Logging
                    services.AddLogging(configure => configure.AddConsole());

                    // Register Services
                    services.AddSingleton<SupabaseService>();
                    services.AddSingleton<ILocationService, LocationService>();
                    services.AddSingleton<ICatalogLookupCache, CatalogLookupCache>();
                    services.AddTransient<ISupplierService, SupplierService>();
                    services.AddTransient<ICustomerService, CustomerService>();
                    services.AddTransient<IProductService, ProductService>();
                    services.AddTransient<IPurchaseService, PurchaseService>();
                    services.AddSingleton<ITransactionService, TransactionService>();
                    services.AddSingleton<ICompanySettingsService, CompanySettingsService>();
                    services.AddTransient<IBackupExportService, BackupExportService>();
                    services.AddSingleton<IAnalyticsService, AnalyticsService>();
                    services.AddTransient<IPdfGenerationService, PdfGenerationService>();
                    services.AddTransient<IPaymentService, PaymentService>();
                    services.AddTransient<IExpenseService, ExpenseService>();
                    services.AddSingleton<ICashRegisterService, CashRegisterService>();
                    services.AddSingleton<IDebtService, DebtService>();
                    services.AddTransient<IInventoryService, InventoryService>();
                    services.AddTransient<IPreOrderService, PreOrderService>();
                    services.AddTransient<ISalesService, SalesService>();
                    services.AddTransient<IKpiTargetService, KpiTargetService>();
                    services.AddTransient<ICloudBackupService, CloudBackupService>();
                    // Register ViewModels
                    services.AddTransient<MainViewModel>();
                    services.AddSingleton<DashboardViewModel>();
                    services.AddTransient<ProductsViewModel>(); // Fresh state per navigation / session
                    services.AddTransient<CustomersViewModel>();
                    services.AddTransient<SuppliersViewModel>();
                    services.AddTransient<SalesViewModel>();
                    services.AddTransient<TransactionsViewModel>();
                    services.AddTransient<VentesHistoriqueViewModel>();
                    services.AddTransient<AchatsHistoriqueViewModel>();
                    services.AddTransient<PurchasesViewModel>();
                    services.AddTransient<LoginViewModel>();
                    services.AddTransient<CollectionRemindersViewModel>();
                    services.AddTransient<CreatePreOrderViewModel>();
                    services.AddTransient<CreateAvoirViewModel>();
                    services.AddTransient<DevisViewModel>();
                    services.AddTransient<BonsDeCommandeViewModel>();
                    services.AddTransient<CompanySettingsViewModel>();
                    services.AddTransient<DevisDetailViewModel>();
                    services.AddTransient<BonsDeCommandeDetailViewModel>();
                    services.AddTransient<PaymentListViewModel>();

                    // Register QuickAdd ViewModels
                    services.AddTransient<QuickAddClientViewModel>();
                    services.AddTransient<QuickAddSupplierViewModel>();
                    services.AddTransient<QuickAddProductViewModel>();

                    services.AddTransient<AvoirsViewModel>();
                    services.AddTransient<DebtsViewModel>();
                    services.AddTransient<ExpensesViewModel>();
                    services.AddTransient<CashRegistersViewModel>();
                    services.AddTransient<InventoryViewModel>();
                    services.AddTransient<AnalyticsViewModel>();

                    services.AddTransient<KpiTargetSettingsViewModel>();
                    services.AddTransient<CloudBackupViewModel>();
                    services.AddTransient<DriverDashboardViewModel>();
                    services.AddTransient<DriverCashViewModel>();

                    // Register Views
                    services.AddTransient<Views.LoginWindow>();
                    services.AddTransient<Views.MainView>();
                    services.AddTransient<Views.KpiTargetSettingsView>();
                    services.AddTransient<Views.VentesHistoriqueView>();
                    services.AddTransient<Views.AchatsHistoriqueView>();
                    services.AddTransient<Views.PurchasesView>();
                    services.AddTransient<Views.AvoirsView>();
                    services.AddTransient<Views.CreateAvoirView>();
                    services.AddTransient<Views.ExpensesView>();
                    services.AddTransient<Views.InventoryView>();
                })
                .Build();
        }

        protected override async void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);

            // Force legacy HTTP handler to fix Cloudflare/Supabase TLS timeout issues
            AppContext.SetSwitch("System.Net.Http.UseSocketsHttpHandler", false);

            // Disable IPv6 to prevent Happy Eyeballs timeouts on broken networks
            Environment.SetEnvironmentVariable("DOTNET_SYSTEM_NET_DISABLEIPV6", "1");

            // Force TLS 1.2 and TLS 1.3 for Supabase connection compatibility
            System.Net.ServicePointManager.SecurityProtocol = System.Net.SecurityProtocolType.Tls12 | System.Net.SecurityProtocolType.Tls13;

            var culture = new System.Globalization.CultureInfo("fr-FR");
            System.Threading.Thread.CurrentThread.CurrentCulture = culture;
            System.Threading.Thread.CurrentThread.CurrentUICulture = culture;
            System.Globalization.CultureInfo.DefaultThreadCurrentCulture = culture;
            System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = culture;
            FrameworkElement.LanguageProperty.OverrideMetadata(typeof(FrameworkElement), new FrameworkPropertyMetadata(System.Windows.Markup.XmlLanguage.GetLanguage(culture.IetfLanguageTag)));

            await AppHost!.StartAsync();

            DispatcherUnhandledException += App_DispatcherUnhandledException;
            AppDomain.CurrentDomain.UnhandledException += CurrentDomain_UnhandledException;
            System.Threading.Tasks.TaskScheduler.UnobservedTaskException += TaskScheduler_UnobservedTaskException;

            try 
            {
                // Initialize Supabase Connection
                var supabaseService = AppHost.Services.GetRequiredService<SupabaseService>();
                try 
                {
                    await supabaseService.InitializeAsync();
                }
                catch (System.Exception wsEx)
                {
                    var logger = AppHost.Services.GetService<ILogger<App>>();
                    logger?.LogWarning(wsEx, "Realtime Websocket failed to connect, but continuing app initialization.");
                }
                
                bool hasValidSession = false;
                if (supabaseService.Client.Auth.CurrentUser != null)
                {
                    var (isAllowed, _) = await supabaseService.VerifyDesktopAccessAsync();
                    hasValidSession = isAllowed;
                }

                if (!hasValidSession)
                {
                    var loginWindow = AppHost.Services.GetRequiredService<Views.LoginWindow>();
                    Application.Current.MainWindow = loginWindow;
                    loginWindow.Show();
                }
                else
                {
                    var mainView = AppHost.Services.GetRequiredService<Views.MainView>();
                    Application.Current.MainWindow = mainView;
                    mainView.Show();
                }
            }
            catch (System.Exception ex)
            {
                var logger = AppHost.Services.GetService<ILogger<App>>();
                logger?.LogCritical(ex, "Erreur d'initialisation de Supabase");
                MessageBox.Show($"Erreur d'initialisation de Supabase: {ex.Message}", "Erreur Fatale", MessageBoxButton.OK, MessageBoxImage.Error);
                Shutdown();
            }
        }

        protected override async void OnExit(ExitEventArgs e)
        {
            await AppHost!.StopAsync();
            base.OnExit(e);
        }

        private void App_DispatcherUnhandledException(object sender, System.Windows.Threading.DispatcherUnhandledExceptionEventArgs e)
        {
            var logger = AppHost?.Services.GetService<ILogger<App>>();
            logger?.LogCritical(e.Exception, "Une erreur inattendue est survenue");

            MessageBox.Show($"Une erreur inattendue est survenue : {e.Exception.Message}\n\n{e.Exception.InnerException?.Message}", "Crash de l'application", MessageBoxButton.OK, MessageBoxImage.Error);
            e.Handled = true;
            Shutdown();
        }

        private void CurrentDomain_UnhandledException(object sender, UnhandledExceptionEventArgs e)
        {
            var exception = e.ExceptionObject as System.Exception;
            var logger = AppHost?.Services.GetService<ILogger<App>>();
            logger?.LogCritical(exception, "Fatal Background Crash");

            MessageBox.Show($"Erreur fatale en arrière-plan : {exception?.Message}", "Erreur Système", MessageBoxButton.OK, MessageBoxImage.Error);
        }

        private void TaskScheduler_UnobservedTaskException(object? sender, System.Threading.Tasks.UnobservedTaskExceptionEventArgs e)
        {
            var logger = AppHost?.Services.GetService<ILogger<App>>();
            logger?.LogCritical(e.Exception, "Unobserved Task Exception");

            e.SetObserved();
        }
    }
}
