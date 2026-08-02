using System.Windows.Controls;
using System.Windows.Input;
using StoreFlow.Desktop.ViewModels;
using Microsoft.Extensions.DependencyInjection;

namespace StoreFlow.Desktop.Views
{
    public partial class PurchasesView : UserControl
    {
        public PurchasesView()
        {
            InitializeComponent();
            var vm = App.AppHost.Services.GetRequiredService<PurchasesViewModel>();
            DataContext = vm;
            
            this.Loaded += async (s, e) => 
            {
                await vm.LoadDataCommand.ExecuteAsync(null);
            };
        }

        private void SupplierComboBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter)
            {
                var vm = DataContext as PurchasesViewModel;
                if (vm?.SelectedSupplier != null)
                {
                    vm.IsSupplierDropdownOpen = false;
                    ProductCombo.Focus();
                    e.Handled = true;
                }
            }
            else if (e.Key == Key.Escape)
            {
                var vm = DataContext as PurchasesViewModel;
                if (vm != null)
                {
                    vm.IsSupplierDropdownOpen = false;
                    e.Handled = true;
                }
            }
        }

        private void ProductComboBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter)
            {
                var vm = DataContext as PurchasesViewModel;
                if (vm?.SelectedProduct != null)
                {
                    vm.AddProductToCartCommand.Execute(null);
                    vm.IsProductDropdownOpen = false;
                    e.Handled = true;
                }
            }
            else if (e.Key == Key.Escape)
            {
                var vm = DataContext as PurchasesViewModel;
                if (vm != null)
                {
                    vm.IsProductDropdownOpen = false;
                    e.Handled = true;
                }
            }
        }

        private void ProductComboBoxItem_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            var vm = DataContext as PurchasesViewModel;
            if (vm != null && sender is ComboBoxItem item && item.DataContext is StoreFlow.Desktop.Models.Product product)
            {
                vm.SelectedProduct = product;
                vm.AddProductToCartCommand.Execute(null);
                vm.IsProductDropdownOpen = false;
            }
        }
    }
}
