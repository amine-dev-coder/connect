using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Collections.Generic;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class SalesHistoryViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _pagedSales = new();

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string? _errorMessage;

        // Search & Filters
        [ObservableProperty]
        private string _searchQuery = "";

        [ObservableProperty]
        private string _selectedPeriod = "Toutes les périodes";

        [ObservableProperty]
        private string _selectedDay = "Toute la journée";

        [ObservableProperty]
        private string _selectedPaymentMethod = "Tous";

        [ObservableProperty]
        private string _selectedSource = "Tous";

        public List<string> Periods { get; } = new() { "Toutes les périodes", "Aujourd'hui", "Ce mois-ci", "Ce trimestre", "Cette année" };
        public List<string> Days { get; } = new() { "Toute la journée", "Matin", "Après-midi", "Soir" };
        public List<string> PaymentMethods { get; } = new() { "Tous", "Espèces", "Carte Bancaire", "Chèque", "Virement", "TPE" };
        public List<string> Sources { get; } = new() { "Tous", "POS", "Backoffice" };

        // Pagination
        [ObservableProperty]
        private int _currentPage = 1;

        [ObservableProperty]
        private int _pageSize = 10;

        [ObservableProperty]
        private int _totalPages = 1;

        [ObservableProperty]
        private int _totalItems = 0;

        [ObservableProperty]
        private int _itemStart = 0;

        [ObservableProperty]
        private int _itemEnd = 0;

        public List<int> AvailablePageSizes { get; } = new() { 10, 25, 50 };

        public SalesHistoryViewModel(ITransactionService transactionService)
        {
            _transactionService = transactionService;
            LoadSalesCommand.Execute(null);
        }

        [RelayCommand]
        private async Task LoadSales()
        {
            await ApplyFiltersAndPaginationAsync();
        }

        partial void OnSearchQueryChanged(string value) => _ = ApplyFiltersAndPaginationAsync();
        partial void OnSelectedPeriodChanged(string value) => _ = ApplyFiltersAndPaginationAsync();
        partial void OnSelectedDayChanged(string value) => _ = ApplyFiltersAndPaginationAsync();
        partial void OnSelectedPaymentMethodChanged(string value) => _ = ApplyFiltersAndPaginationAsync();
        partial void OnSelectedSourceChanged(string value) => _ = ApplyFiltersAndPaginationAsync();
        partial void OnPageSizeChanged(int value) 
        {
            CurrentPage = 1;
            _ = ApplyFiltersAndPaginationAsync();
        }

        private async Task ApplyFiltersAndPaginationAsync()
        {
            if (IsLoading) return;

            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;

                DateTime? startDate = null;
                DateTime? endDate = null;

                var now = DateTime.Now;
                if (SelectedPeriod == "Aujourd'hui")
                {
                    startDate = now.Date;
                    endDate = now.Date.AddDays(1).AddTicks(-1);
                }
                else if (SelectedPeriod == "Ce mois-ci")
                {
                    startDate = new DateTime(now.Year, now.Month, 1);
                    endDate = startDate.Value.AddMonths(1).AddTicks(-1);
                }
                else if (SelectedPeriod == "Ce trimestre")
                {
                    int quarter = (now.Month - 1) / 3;
                    startDate = new DateTime(now.Year, quarter * 3 + 1, 1);
                    endDate = startDate.Value.AddMonths(3).AddTicks(-1);
                }
                else if (SelectedPeriod == "Cette année")
                {
                    startDate = new DateTime(now.Year, 1, 1);
                    endDate = new DateTime(now.Year, 12, 31, 23, 59, 59);
                }

                var (items, totalCount) = await _transactionService.GetTransactionsPaginatedAsync(
                    CurrentPage, PageSize, "sale", SearchQuery, startDate, endDate, SelectedPaymentMethod, SelectedSource);

                var filtered = items.AsEnumerable();

                // Day part (approximate) is kept local because it filters by hour of day (e.g. 8am to 12pm) across ANY day in the range.
                if (SelectedDay == "Matin")
                    filtered = filtered.Where(s => s.CreatedAt.ToLocalTime().Hour < 12);
                else if (SelectedDay == "Après-midi")
                    filtered = filtered.Where(s => s.CreatedAt.ToLocalTime().Hour >= 12 && s.CreatedAt.ToLocalTime().Hour < 18);
                else if (SelectedDay == "Soir")
                    filtered = filtered.Where(s => s.CreatedAt.ToLocalTime().Hour >= 18);

                TotalItems = totalCount;
                
                TotalPages = (int)Math.Ceiling(TotalItems / (double)PageSize);
                if (TotalPages == 0) TotalPages = 1;

                if (CurrentPage > TotalPages) CurrentPage = TotalPages;

                ItemStart = TotalItems > 0 ? (CurrentPage - 1) * PageSize + 1 : 0;
                ItemEnd = Math.Min(CurrentPage * PageSize, TotalItems);

                PagedSales = new ObservableCollection<TransactionWithParty>(filtered.ToList());
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage++;
                _ = ApplyFiltersAndPaginationAsync();
            }
        }

        [RelayCommand]
        private void PreviousPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage--;
                _ = ApplyFiltersAndPaginationAsync();
            }
        }
        
        [RelayCommand]
        private void ExportData()
        {
            // Placeholder for export functionality
            ErrorMessage = "Exportation en cours de développement...";
        }
    }
}
