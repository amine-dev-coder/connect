using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class CreatePreOrderView : UserControl
    {
        public CreatePreOrderView()
        {
            InitializeComponent();
            Unloaded += (_, _) =>
            {
                if (DataContext is IDisposable disposable)
                    disposable.Dispose();
            };
        }

        private void UserControl_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not CreatePreOrderViewModel vm) return;

            switch (e.Key)
            {
                case Key.F2:
                    BarcodeScanBox.Focus();
                    BarcodeScanBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F4:
                    PartySearchBox.Focus();
                    PartySearchBox.SelectAll();
                    e.Handled = true;
                    break;
                case Key.F9:
                    if (vm.SavePreOrderCommand.CanExecute(null))
                        vm.SavePreOrderCommand.Execute(null);
                    e.Handled = true;
                    break;
            }
        }

        private void BarcodeScanBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter && DataContext is CreatePreOrderViewModel vm)
            {
                vm.ProcessBarcodeScanCommand.Execute(null);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void PartySearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is CreatePreOrderViewModel vm && !vm.IsPartyDropdownOpen && vm.SelectedParty == null)
            {
                vm.TogglePartyDropdownCommand.Execute(null);
            }
        }

        private void PartySearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not CreatePreOrderViewModel vm) return;

            if (e.Key == Key.Down)
            {
                if (!vm.IsPartyDropdownOpen)
                    vm.TogglePartyDropdownCommand.Execute(null);
                PartyListBox.Focus();
                if (PartyListBox.Items.Count > 0 && PartyListBox.SelectedIndex < 0)
                    PartyListBox.SelectedIndex = 0;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                vm.SelectFirstMatchingParty();
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsPartyDropdownOpen = false;
                e.Handled = true;
            }
        }

        private void PartyListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (DataContext is CreatePreOrderViewModel vm &&
                ItemsControl.ContainerFromElement(PartyListBox, e.OriginalSource as DependencyObject) is ListBoxItem item &&
                item.DataContext is Profile party)
            {
                vm.SelectParty(party);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
        }

        private void PartyListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not CreatePreOrderViewModel vm) return;

            if (e.Key == Key.Enter && PartyListBox.SelectedItem is Profile party)
            {
                vm.SelectParty(party);
                BarcodeScanBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsPartyDropdownOpen = false;
                PartySearchBox.Focus();
                e.Handled = true;
            }
        }

        private void ProductSearchBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (DataContext is CreatePreOrderViewModel vm && !vm.IsProductDropdownOpen && vm.FilteredProducts.Count == 0)
            {
                vm.ToggleProductDropdownCommand.Execute(null);
            }
        }

        private void ProductSearchBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (DataContext is not CreatePreOrderViewModel vm) return;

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
                vm.AddProductFromSearchCommand.Execute(null);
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
            if (DataContext is CreatePreOrderViewModel vm &&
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
            if (DataContext is not CreatePreOrderViewModel vm) return;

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
