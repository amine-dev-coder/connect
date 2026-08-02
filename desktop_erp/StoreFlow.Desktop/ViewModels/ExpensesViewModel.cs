using System;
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
    public partial class ExpensesViewModel : ObservableObject
    {
        private readonly IExpenseService _expenseService;

        [ObservableProperty]
        private ObservableCollection<ExpenseDetail> _expenses = new();

        [ObservableProperty]
        private ObservableCollection<ExpenseDetail> _filteredExpenses = new();

        [ObservableProperty]
        private ObservableCollection<ExpenseCategory> _categories = new();

        // Filters
        [ObservableProperty]
        private ExpenseCategory? _selectedFilterCategory;

        [ObservableProperty]
        private DateTime? _filterStartDate;

        [ObservableProperty]
        private DateTime? _filterEndDate;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsSearchQueryEmpty))]
        private string _searchQuery = string.Empty;

        public bool IsSearchQueryEmpty => string.IsNullOrEmpty(SearchQuery);

        // Form properties
        [ObservableProperty]
        private bool _isFormVisible;

        [ObservableProperty]
        private string _formTitle = "Nouvelle Dépense";

        [ObservableProperty]
        private decimal _currentExpenseAmount;

        [ObservableProperty]
        private string _currentExpenseTitle = string.Empty;

        [ObservableProperty]
        private ExpenseCategory? _selectedFormCategory;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatusMessage))]
        private string _statusMessage = string.Empty;

        public bool HasStatusMessage => !string.IsNullOrWhiteSpace(StatusMessage);

        public ExpensesViewModel(IExpenseService expenseService)
        {
            _expenseService = expenseService;
        }

        public async Task InitializeAsync()
        {
            await LoadCategoriesAsync();
            await LoadExpensesAsync();
        }

        [RelayCommand]
        public async Task LoadCategoriesAsync()
        {
            try
            {
                var cats = await _expenseService.GetActiveCategoriesAsync();
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    Categories.Clear();
                    foreach (var c in cats)
                    {
                        Categories.Add(c);
                    }
                    if (SelectedFormCategory == null)
                    {
                        SelectedFormCategory = Categories.FirstOrDefault();
                    }
                });
            }
            catch (Exception ex)
            {
                ShowStatusMessage($"Erreur chargement catégories: {ex.Message}");
            }
        }

        [RelayCommand]
        public async Task LoadExpensesAsync()
        {
            IsLoading = true;
            try
            {
                var allExpenses = await _expenseService.GetExpensesAsync(
                    SelectedFilterCategory?.Id,
                    FilterStartDate,
                    FilterEndDate);

                Expenses = new ObservableCollection<ExpenseDetail>(allExpenses);
                ApplyFilters();
            }
            catch (Exception ex)
            {
                ShowStatusMessage($"Erreur chargement dépenses: {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSearchQueryChanged(string value) => ApplyFilters();
        partial void OnSelectedFilterCategoryChanged(ExpenseCategory? value) => _ = LoadExpensesAsync();
        partial void OnFilterStartDateChanged(DateTime? value) => _ = LoadExpensesAsync();
        partial void OnFilterEndDateChanged(DateTime? value) => _ = LoadExpensesAsync();

        private void ApplyFilters()
        {
            var query = SearchQuery?.ToLower() ?? string.Empty;

            var filtered = Expenses.Where(e =>
            {
                if (string.IsNullOrWhiteSpace(query)) return true;
                
                return (e.Title != null && e.Title.ToLower().Contains(query)) ||
                       (e.Amount.ToString().Contains(query)) ||
                       (e.ExpenseCategoryName != null && e.ExpenseCategoryName.ToLower().Contains(query)) ||
                       (e.DriverName != null && e.DriverName.ToLower().Contains(query));
            }).ToList();

            FilteredExpenses = new ObservableCollection<ExpenseDetail>(filtered);
        }

        [RelayCommand]
        private void OpenCreateForm()
        {
            FormTitle = "Nouvelle Dépense";
            CurrentExpenseAmount = 0;
            CurrentExpenseTitle = string.Empty;
            SelectedFormCategory = Categories.FirstOrDefault();
            
            IsFormVisible = true;
        }

        [RelayCommand]
        private void CancelForm()
        {
            IsFormVisible = false;
        }

        [RelayCommand]
        private async Task SaveExpense()
        {
            if (SelectedFormCategory == null)
            {
                MessageBox.Show("Veuillez sélectionner une catégorie.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            if (CurrentExpenseAmount <= 0)
            {
                MessageBox.Show("Le montant doit être supérieur à zéro.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var title = CurrentExpenseTitle;
            if (string.IsNullOrWhiteSpace(title))
            {
                title = $"Dépense - {SelectedFormCategory.Name}";
            }

            IsLoading = true;
            try
            {
                await _expenseService.LogExpenseAsync(CurrentExpenseAmount, title, SelectedFormCategory.Id);
                ShowStatusMessage("Dépense ajoutée avec succès.");

                IsFormVisible = false;
                await LoadExpensesAsync();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors de la sauvegarde : {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task DeleteExpense(ExpenseDetail expense)
        {
            if (expense == null) return;

            var result = MessageBox.Show($"Êtes-vous sûr de vouloir supprimer la dépense de {expense.Amount} DZD ?", 
                "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Question);

            if (result == MessageBoxResult.Yes)
            {
                IsLoading = true;
                try
                {
                    await _expenseService.DeleteExpenseAsync(expense.TransactionId!);
                    ShowStatusMessage("Dépense supprimée avec succès.");
                    await LoadExpensesAsync();
                }
                catch (Exception ex)
                {
                    MessageBox.Show($"Erreur lors de la suppression : {ex.Message}", "Erreur SQL", MessageBoxButton.OK, MessageBoxImage.Error);
                }
                finally
                {
                    IsLoading = false;
                }
            }
        }

        private async void ShowStatusMessage(string message)
        {
            StatusMessage = message;
            await Task.Delay(3000);
            StatusMessage = string.Empty;
        }
    }
}
