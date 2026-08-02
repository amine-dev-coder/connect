using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class TransactionsViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _sales = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _purchases = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _customerPayments = new();

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _supplierPayments = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string? _errorMessage;

        [ObservableProperty]
        private TransactionWithParty? _selectedTransaction;

        public TransactionsViewModel(ITransactionService transactionService)
        {
            _transactionService = transactionService;
            ErrorMessage = "Chargement initial...";
            LoadTransactionsCommand.Execute(null);
        }

        [RelayCommand]
        private async Task LoadTransactions()
        {
            if (IsLoading) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                var data = await _transactionService.GetTransactionsAsync();

                ErrorMessage = $"Transactions: {data.Count}";
                
                // Extremely robust filtering
                Func<TransactionWithParty, string, bool> matches = (t, cat) => 
                    string.Equals(t.Category?.Trim(), cat, StringComparison.OrdinalIgnoreCase);

                Sales = new ObservableCollection<TransactionWithParty>(data.Where(t => matches(t, "sale")));
                Purchases = new ObservableCollection<TransactionWithParty>(data.Where(t => matches(t, "purchase")));
                CustomerPayments = new ObservableCollection<TransactionWithParty>(data.Where(t => matches(t, "customer_payment")));
                SupplierPayments = new ObservableCollection<TransactionWithParty>(data.Where(t => matches(t, "supplier_payment")));
                
                // Debug: List all unique categories if any tab is empty but data exists
                var allCats = data.Select(t => t.Category?.Trim() ?? "NULL").Distinct().ToList();
                ErrorMessage += $" | Cats: [{string.Join(", ", allCats)}]";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Crash: {ex.Message}";
                if (ex.InnerException != null) ErrorMessage += $" -> {ex.InnerException.Message}";
                System.IO.File.WriteAllText("supabase_error.log", ex.ToString());
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void ViewDetails(TransactionWithParty? transaction)
        {
            var targetTransaction = transaction ?? SelectedTransaction;
            if (targetTransaction == null) return;

            var detailsViewModel = new TransactionDetailsViewModel(targetTransaction);
            var detailsWindow = new StoreFlow.Desktop.Views.TransactionDetailsWindow
            {
                DataContext = detailsViewModel
            };
            
            // Allow the Application context to own it if possible
            if (System.Windows.Application.Current.MainWindow != null && System.Windows.Application.Current.MainWindow.IsVisible)
            {
                detailsWindow.Owner = System.Windows.Application.Current.MainWindow;
            }
            
            detailsWindow.ShowDialog();
        }
    }
}
