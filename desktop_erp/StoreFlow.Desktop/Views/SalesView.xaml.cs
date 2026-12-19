using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class SalesView : UserControl
    {
        private Window? _hostWindow;

        public SalesView()
        {
            InitializeComponent();
            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
        }

        private async void OnLoaded(object sender, RoutedEventArgs e)
        {
            _hostWindow = Window.GetWindow(this);
            if (_hostWindow != null)
            {
                _hostWindow.PreviewMouseDown -= HostWindow_PreviewMouseDown;
                _hostWindow.PreviewMouseDown += HostWindow_PreviewMouseDown;
                _hostWindow.Deactivated -= HostWindow_Deactivated;
                _hostWindow.Deactivated += HostWindow_Deactivated;
            }

            if (DataContext is SalesViewModel vm)
            {
                await vm.InitializeAsync();
            }
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            if (_hostWindow != null)
            {
                _hostWindow.PreviewMouseDown -= HostWindow_PreviewMouseDown;
                _hostWindow.Deactivated -= HostWindow_Deactivated;
                _hostWindow = null;
            }

            if (DataContext is SalesViewModel vm)
            {
                vm.IsCustomerDropdownOpen = false;
                vm.IsProductDropdownOpen = false;
            }

            if (DataContext is IDisposable disposable)
            {
                disposable.Dispose();
            }
        }

        private void HostWindow_Deactivated(object? sender, EventArgs e)
        {
            if (DataContext is SalesViewModel vm)
            {
                vm.IsCustomerDropdownOpen = false;
                vm.IsProductDropdownOpen = false;
            }
        }

        private void HostWindow_PreviewMouseDown(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is not SalesViewModel vm) return;
            var source = e.OriginalSource as DependencyObject;

            if (vm.IsCustomerDropdownOpen && !IsWithin(source, CustomerPickerAnchor) && !IsWithin(source, CustomerPopup.Child))
            {
                vm.IsCustomerDropdownOpen = false;
            }

            if (vm.IsProductDropdownOpen && !IsWithin(source, ProductPickerAnchor) && !IsWithin(source, ProductPopup.Child))
            {
                vm.IsProductDropdownOpen = false;
            }
        }

        private static bool IsWithin(DependencyObject? source, DependencyObject? container)
        {
            if (container == null) return false;
            while (source != null)
            {
                if (ReferenceEquals(source, container)) return true;
                source = source is Visual || source is System.Windows.Media.Media3D.Visual3D
                    ? VisualTreeHelper.GetParent(source)
                    : LogicalTreeHelper.GetParent(source);
            }
            return false;
        }

        private void UserControl_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not SalesViewModel vm) return;

            switch (e.Key)
            {
                case Key.F2:
                    BarcodeScanBox.Focus();
                    BarcodeScanBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F4:
                    CustomerSearchBox.Focus();
                    CustomerSearchBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F8:
                    vm.PayFullInvoiceCommand.Execute(null);
                    e.Handled = true;
                    break;
                case Key.F9:
                    if (vm.SaveSaleCommand.CanExecute(null))
                        vm.SaveSaleCommand.Execute(null);
                    e.Handled = true;
                    break;
            }
        }

        private void BarcodeScanBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter && DataContext is SalesViewModel vm)
            {
                vm.ProcessBarcodeScanCommand.Execute(null);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void CustomerSearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is SalesViewModel vm && !vm.IsCustomerDropdownOpen && vm.SelectedCustomer == null)
            {
                vm.ToggleCustomerDropdownCommand.Execute(null);
            }
        }

        private void CustomerSearchBox_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is SalesViewModel vm && !vm.IsCustomerDropdownOpen && vm.SelectedCustomer == null)
            {
                vm.ToggleCustomerDropdownCommand.Execute(null);
            }
        }

        private void CustomerSearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not SalesViewModel vm) return;

            if (e.Key == Key.Down)
            {
                if (!vm.IsCustomerDropdownOpen)
                    vm.ToggleCustomerDropdownCommand.Execute(null);
                CustomerListBox.Focus();
                if (CustomerListBox.Items.Count > 0 && CustomerListBox.SelectedIndex < 0)
                    CustomerListBox.SelectedIndex = 0;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                vm.SelectFirstMatchingCustomer();
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsCustomerDropdownOpen = false;
                e.Handled = true;
            }
        }

        private void CustomerListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is SalesViewModel vm &&
                ItemsControl.ContainerFromElement(CustomerListBox, e.OriginalSource as DependencyObject) is ListBoxItem item &&
                item.DataContext is Profile cust)
            {
                vm.SelectCustomer(cust);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void CustomerListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not SalesViewModel vm) return;

            if (e.Key == Key.Enter && CustomerListBox.SelectedItem is Profile cust)
            {
                vm.SelectCustomer(cust);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsCustomerDropdownOpen = false;
                CustomerSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void ProductSearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is SalesViewModel vm && !vm.IsProductDropdownOpen)
            {
                vm.ToggleProductDropdownCommand.Execute(null);
            }
        }

        private void ProductSearchBox_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is SalesViewModel vm && !vm.IsProductDropdownOpen)
            {
                vm.ToggleProductDropdownCommand.Execute(null);
            }
        }

        private void ProductSearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not SalesViewModel vm) return;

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
            if (DataContext is SalesViewModel vm &&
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
            if (DataContext is not SalesViewModel vm) return;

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
