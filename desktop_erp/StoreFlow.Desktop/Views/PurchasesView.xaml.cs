using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class PurchasesView : UserControl
    {
        public PurchasesView()
        {
            InitializeComponent();
            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
        }

        private async void OnLoaded(object sender, RoutedEventArgs e)
        {
            if (DataContext is PurchasesViewModel vm)
            {
                await vm.InitializeAsync();
            }
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            if (DataContext is IDisposable disposable)
            {
                disposable.Dispose();
            }
        }

        private void UserControl_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not PurchasesViewModel vm) return;

            switch (e.Key)
            {
                case Key.F2:
                    BarcodeScanBox.Focus();
                    BarcodeScanBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F4:
                    SupplierSearchBox.Focus();
                    SupplierSearchBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F8:
                    vm.PayFullInvoiceCommand.Execute(null);
                    e.Handled = true;
                    break;
                case Key.F9:
                    if (vm.SavePurchaseCommand.CanExecute(null))
                        vm.SavePurchaseCommand.Execute(null);
                    e.Handled = true;
                    break;
            }
        }

        private void BarcodeScanBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter && DataContext is PurchasesViewModel vm)
            {
                vm.ProcessBarcodeScanCommand.Execute(null);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void SupplierSearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is PurchasesViewModel vm && !vm.IsSupplierDropdownOpen && vm.SelectedSupplier == null)
            {
                vm.ToggleSupplierDropdownCommand.Execute(null);
            }
        }

        private void SupplierSearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not PurchasesViewModel vm) return;

            if (e.Key == Key.Down)
            {
                if (!vm.IsSupplierDropdownOpen)
                    vm.ToggleSupplierDropdownCommand.Execute(null);
                SupplierListBox.Focus();
                if (SupplierListBox.Items.Count > 0 && SupplierListBox.SelectedIndex < 0)
                    SupplierListBox.SelectedIndex = 0;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                vm.SelectFirstMatchingSupplier();
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsSupplierDropdownOpen = false;
                e.Handled = true;
            }
        }

        private void SupplierListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is PurchasesViewModel vm &&
                ItemsControl.ContainerFromElement(SupplierListBox, e.OriginalSource as DependencyObject) is ListBoxItem item &&
                item.DataContext is Profile sup)
            {
                vm.SelectSupplier(sup);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void SupplierListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not PurchasesViewModel vm) return;

            if (e.Key == Key.Enter && SupplierListBox.SelectedItem is Profile sup)
            {
                vm.SelectSupplier(sup);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsSupplierDropdownOpen = false;
                SupplierSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void ProductSearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is PurchasesViewModel vm && !vm.IsProductDropdownOpen && vm.FilteredProducts.Count == 0)
            {
                vm.ToggleProductDropdownCommand.Execute(null);
            }
        }

        private void ProductSearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not PurchasesViewModel vm) return;

            if (e.Key == Key.Down)
            {
                if (!vm.IsProductDropdownOpen)
                    vm.ToggleProductDropdownCommand.Execute(null);
                ProductListBox.Focus();
                if (ProductListBox.Items.Count > 0 && ProductListBox.SelectedIndex < 0)
                    ProductListBox.SelectedIndex = 0;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                vm.AddProductToCartCommand.Execute(null);
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsProductDropdownOpen = false;
                e.Handled = true;
            }
        }

        private void ProductListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is PurchasesViewModel vm &&
                ItemsControl.ContainerFromElement(ProductListBox, e.OriginalSource as DependencyObject) is ListBoxItem item &&
                item.DataContext is Product product)
            {
                vm.AddProductInstanceToCart(product);
                ProductSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void ProductListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not PurchasesViewModel vm) return;

            if (e.Key == Key.Enter && ProductListBox.SelectedItem is Product product)
            {
                vm.AddProductInstanceToCart(product);
                ProductSearchBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsProductDropdownOpen = false;
                ProductSearchBox.Focus();
                e.Handled = true;
            }
        }
    }
}
