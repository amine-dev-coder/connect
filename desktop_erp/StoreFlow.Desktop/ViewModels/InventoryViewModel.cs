using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class InventoryViewModel : ObservableObject
    {
        private readonly IInventoryService _inventoryService;

        public InventoryViewModel(IInventoryService inventoryService)
        {
            _inventoryService = inventoryService;
            BreakdownItems = new ObservableCollection<InventoryValueBreakdown>();
            FilteredBreakdownItems = new ObservableCollection<InventoryValueBreakdown>();
            LoadDataAsync();
        }

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private decimal _totalInventoryValue;

        [ObservableProperty]
        private string _searchText = string.Empty;

        public ObservableCollection<InventoryValueBreakdown> BreakdownItems { get; }
        public ObservableCollection<InventoryValueBreakdown> FilteredBreakdownItems { get; }

        async partial void OnSearchTextChanged(string value)
        {
            ApplyFilter();
        }

        [RelayCommand]
        public async Task LoadDataAsync()
        {
            IsLoading = true;
            try
            {
                var valueTask = _inventoryService.GetCurrentInventoryValueAsync();
                var breakdownTask = _inventoryService.GetInventoryValueBreakdownAsync();
                
                await Task.WhenAll(valueTask, breakdownTask);

                TotalInventoryValue = valueTask.Result;
                
                BreakdownItems.Clear();
                foreach (var item in breakdownTask.Result)
                {
                    BreakdownItems.Add(item);
                }

                ApplyFilter();
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void ApplyFilter()
        {
            FilteredBreakdownItems.Clear();
            var lowerSearch = SearchText?.ToLower() ?? string.Empty;

            var filtered = BreakdownItems.Where(i => 
                string.IsNullOrWhiteSpace(lowerSearch) ||
                (i.ProductName?.ToLower().Contains(lowerSearch) == true) ||
                (i.Reference?.ToLower().Contains(lowerSearch) == true) ||
                (i.Brand?.ToLower().Contains(lowerSearch) == true)
            );

            foreach (var item in filtered)
            {
                FilteredBreakdownItems.Add(item);
            }
        }

        [RelayCommand]
        public void OpenAdjustmentDialog(InventoryValueBreakdown selectedProduct)
        {
            if (selectedProduct == null) return;

            var window = new StockAdjustmentWindow(selectedProduct, _inventoryService);
            window.Owner = Application.Current.MainWindow;
            
            if (window.ShowDialog() == true)
            {
                // Refresh data if adjustment was made
                _ = LoadDataAsync();
            }
        }
    }
}
