using System;
using System.Threading.Tasks;
using System.Windows;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class DeficitProductsWindow : Window
    {
        private readonly IAnalyticsService _analyticsService;
        private readonly Action? _onFilterProducts;

        public DeficitProductsWindow(IAnalyticsService analyticsService, Action? onFilterProducts = null)
        {
            InitializeComponent();
            _analyticsService = analyticsService;
            _onFilterProducts = onFilterProducts;
            Loaded += async (_, _) => await LoadDataAsync();
        }

        private async Task LoadDataAsync()
        {
            try
            {
                var res = await _analyticsService.GetAdminDeficitProductsAsync();
                TxtTotalProducts.Text = $"{res.TotalProductsCount:N0}";
                TxtTotalDeficitUnits.Text = res.TotalDeficitUnits > 0 ? $"-{res.TotalDeficitUnits:N0} u" : "0 u";
                TxtUncostedCount.Text = $"{res.UncostedCount:N0}";

                GridDeficits.ItemsSource = res.Items;
                TxtEmpty.Visibility = res.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur lors du chargement des déficits FIFO : {ex.Message}",
                    "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
        }

        private async void RefreshButton_Click(object sender, RoutedEventArgs e)
        {
            await LoadDataAsync();
        }

        private void GoToPurchaseButton_Click(object sender, RoutedEventArgs e)
        {
            if (Application.Current?.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToPurchasesCommand.Execute(null);
            }
            Close();
        }

        private void GoToProductsButton_Click(object sender, RoutedEventArgs e)
        {
            if (_onFilterProducts != null)
            {
                _onFilterProducts();
            }
            else if (Application.Current?.MainWindow?.DataContext is MainViewModel mainVm)
            {
                mainVm.NavigateToProductsCommand.Execute(null);
            }
            Close();
        }

        private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
    }
}
