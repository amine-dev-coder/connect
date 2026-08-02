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
    public partial class JournalPEViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;

        [ObservableProperty]
        private ObservableCollection<TransactionLogWithDetails> _exclusivePayments = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private int _totalCount;

        public JournalPEViewModel(ITransactionService transactionService)
        {
            _transactionService = transactionService;
        }

        [RelayCommand]
        private async Task LoadDataAsync()
        {
            IsLoading = true;
            try
            {
                var logs = await _transactionService.GetExclusivePaymentLogsAsync();
                ExclusivePayments = new ObservableCollection<TransactionLogWithDetails>(logs);
                TotalCount = logs.Count;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error loading PE logs: {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }
    }
}
