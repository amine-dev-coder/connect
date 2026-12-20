using System.Windows.Controls;
using System.Windows.Input;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class ProductsView : UserControl
    {
        public ProductsView()
        {
            InitializeComponent();
        }

        private void ActionButton_Click(object sender, System.Windows.RoutedEventArgs e)
        {
            var button = sender as Button;
            if (button != null && button.ContextMenu != null)
            {
                button.ContextMenu.PlacementTarget = button;
                button.ContextMenu.IsOpen = true;
            }
        }

        private void ProductsView_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.F && (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
            {
                SearchInput.Focus();
                SearchInput.SelectAll();
                e.Handled = true;
                return;
            }

            if (DataContext is not ProductsViewModel vm) return;

            if (e.Key == Key.F5)
            {
                if (vm.LoadProductsCommand.CanExecute(null))
                {
                    vm.LoadProductsCommand.Execute(null);
                    e.Handled = true;
                }
                return;
            }

            if (e.Key == Key.Escape)
            {
                if (vm.QuickAddProductVM.IsOpen)
                {
                    vm.QuickAddProductVM.Cancel();
                    e.Handled = true;
                }
                else if (vm.IsImportOverlayOpen)
                {
                    vm.CloseImportModalCommand.Execute(null);
                    e.Handled = true;
                }
                else if (!string.IsNullOrEmpty(vm.SearchQuery))
                {
                    vm.ClearSearchCommand.Execute(null);
                    e.Handled = true;
                }
            }
        }
    }
}
