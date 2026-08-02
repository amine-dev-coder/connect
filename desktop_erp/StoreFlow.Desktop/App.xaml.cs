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
                    services.AddTransient<ISupplierService, SupplierService>();
                    services.AddTransient<ICustomerService, CustomerService>();
                    services.AddTransient<IProductService, ProductService>();
                    services.AddTransient<IPurchaseService, PurchaseService>();
                    services.AddTransient<ITransactionService, TransactionService>();
                    services.AddSingleton<ITransactionService, TransactionService>();
                    services.AddSingleton<ICashRegisterService, CashRegisterService>();
                    services.AddSingleton<IDebtService, DebtService>();
                    services.AddSingleton<ICompanySettingsService, CompanySettingsService>();
                    services.AddTransient<IPdfGenerationService, PdfGenerationService>();
                    services.AddTransient<IPaymentService, PaymentService>();
                    services.AddTransient<IExpenseService, ExpenseService>();
                    services.AddTransient<ICashRegisterService, CashRegisterService>();
                    services.AddTransient<IInventoryService, InventoryService>();
                    services.AddTransient<IPreOrderService, PreOrderService>();
                    services.AddTransient<ISalesService, SalesService>();

                    // Register ViewModels
                    services.AddTransient<MainViewModel>();
                    services.AddTransient<DashboardViewModel>();
                    services.AddSingleton<ProductsViewModel>(); // Persists view model state in memory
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

                    services.AddTransient<JournalPEViewModel>();
                    services.AddTransient<AvoirsViewModel>();
                    services.AddTransient<DebtsViewModel>();
                    services.AddTransient<ExpensesViewModel>();
                    services.AddTransient<CashRegistersViewModel>();
                    services.AddTransient<InventoryViewModel>();
                    services.AddTransient<FinancialReportViewModel>();
                    services.AddTransient<AnalyticsViewModel>();

                    services.AddTransient<QuickAddClientViewModel>();
                    services.AddTransient<QuickAddSupplierViewModel>();
                    services.AddTransient<QuickAddProductViewModel>();

                    // Register Views
                    services.AddTransient<MainWindow>();
                    services.AddTransient<Views.MainView>();
                    services.AddTransient<Views.VentesHistoriqueView>();
                    services.AddTransient<Views.AchatsHistoriqueView>();
                    services.AddTransient<Views.PurchasesView>();
                    services.AddTransient<Views.JournalPEView>();
                    services.AddTransient<Views.AvoirsView>();
                    services.AddTransient<Views.CreateAvoirView>();
                    services.AddTransient<Views.ExpensesView>();
                    services.AddTransient<Views.InventoryView>();
                })
                .Build();
        }

        protected override async void OnStartup(StartupEventArgs e)
        {
            await AppHost!.StartAsync();

            DispatcherUnhandledException += App_DispatcherUnhandledException;
            base.OnStartup(e);
            
            try 
            {
                // Initialize Supabase Connection
                var supabaseService = AppHost.Services.GetRequiredService<SupabaseService>();
                await supabaseService.InitializeAsync();
                
                if (supabaseService.Client.Auth.CurrentUser == null)
                {
                    var loginViewModel = AppHost.Services.GetRequiredService<LoginViewModel>();
                    var loginWindow = new MainWindow(loginViewModel);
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
    }
}
