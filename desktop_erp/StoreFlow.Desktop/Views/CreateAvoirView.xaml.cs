using System.Windows.Controls;
using System.Windows.Input;
using System.Linq;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class CreateAvoirView : UserControl
    {
        public CreateAvoirView()
        {
            InitializeComponent();
        }

        private void TiersTextBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (vm == null) return;

            if (e.Key == Key.Down && vm.IsTiersDropdownOpen)
            {
                TiersSuggestionList.Focus();
                if (TiersSuggestionList.SelectedIndex < 0 && TiersSuggestionList.Items.Count > 0)
                {
                    TiersSuggestionList.SelectedIndex = 0;
                    if (TiersSuggestionList.ItemContainerGenerator.ContainerFromIndex(0) is ListBoxItem item)
                    {
                        item.Focus();
                    }
                }
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsTiersDropdownOpen = false;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                if (vm.IsTiersDropdownOpen && vm.TiersView != null && !vm.TiersView.IsEmpty)
                {
                    vm.SelectedTiers = vm.TiersView.Cast<Models.Profile>().FirstOrDefault();
                }
                vm.IsTiersDropdownOpen = false;
                ProductSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void TiersListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (e.Key == Key.Enter && vm != null)
            {
                if (TiersSuggestionList.SelectedItem is Models.Profile selected)
                {
                    vm.SelectedTiers = selected;
                }
                vm.IsTiersDropdownOpen = false;
                ProductSearchBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape && vm != null)
            {
                vm.IsTiersDropdownOpen = false;
                TiersSearchBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Up && TiersSuggestionList.SelectedIndex == 0)
            {
                TiersSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void TiersListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (vm != null)
            {
                var item = ItemsControl.ContainerFromElement(TiersSuggestionList, e.OriginalSource as System.Windows.DependencyObject) as ListBoxItem;
                if (item != null)
                {
                    if (item.DataContext is Models.Profile selected)
                    {
                        vm.SelectedTiers = selected;
                    }
                    vm.IsTiersDropdownOpen = false;
                    ProductSearchBox.Focus();
                }
            }
        }

        private void ProductSearchTextBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (vm == null) return;

            if (e.Key == Key.Down && vm.IsProductDropdownOpen)
            {
                ProductSuggestionList.Focus();
                if (ProductSuggestionList.SelectedIndex < 0 && ProductSuggestionList.Items.Count > 0)
                {
                    ProductSuggestionList.SelectedIndex = 0;
                    if (ProductSuggestionList.ItemContainerGenerator.ContainerFromIndex(0) is ListBoxItem item)
                    {
                        item.Focus();
                    }
                }
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                vm.IsProductDropdownOpen = false;
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                if (vm.IsProductDropdownOpen)
                {
                    if (vm.ProductsView != null && !vm.ProductsView.IsEmpty)
                    {
                        var firstProd = vm.ProductsView.Cast<Models.Product>().FirstOrDefault();
                        if (firstProd != null)
                        {
                            vm.SearchProductQuery = firstProd.Name ?? "";
                            vm.IsProductDropdownOpen = false;
                            if (vm.RechercherHistoriqueProduitCommand.CanExecute(null))
                            {
                                vm.RechercherHistoriqueProduitCommand.Execute(null);
                            }
                        }
                    }
                }
                else
                {
                    if (vm.LifoDistributions.Count == 0 && !string.IsNullOrWhiteSpace(vm.SearchProductQuery))
                    {
                        if (vm.RechercherHistoriqueProduitCommand.CanExecute(null))
                        {
                            vm.RechercherHistoriqueProduitCommand.Execute(null);
                        }
                    }
                    else if (vm.LifoDistributions.Count > 0)
                    {
                        if (vm.AjouterLignesAvoirCommand.CanExecute(null))
                        {
                            vm.AjouterLignesAvoirCommand.Execute(null);
                        }
                    }
                }
                e.Handled = true;
            }
        }

        private void ProductListBox_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (e.Key == Key.Enter && vm != null)
            {
                if (ProductSuggestionList.SelectedItem is Models.Product selected)
                {
                    vm.SearchProductQuery = selected.Name ?? "";
                    vm.IsProductDropdownOpen = false;
                    ProductSearchBox.Focus();
                    ProductSearchBox.CaretIndex = ProductSearchBox.Text.Length;
                    
                    if (vm.RechercherHistoriqueProduitCommand.CanExecute(null))
                    {
                        vm.RechercherHistoriqueProduitCommand.Execute(null);
                    }
                }
                e.Handled = true;
            }
            else if (e.Key == Key.Escape && vm != null)
            {
                vm.IsProductDropdownOpen = false;
                ProductSearchBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.Up && ProductSuggestionList.SelectedIndex == 0)
            {
                ProductSearchBox.Focus();
                e.Handled = true;
            }
        }

        private void ProductListBox_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            var vm = DataContext as CreateAvoirViewModel;
            if (vm != null)
            {
                var item = ItemsControl.ContainerFromElement(ProductSuggestionList, e.OriginalSource as System.Windows.DependencyObject) as ListBoxItem;
                if (item != null)
                {
                    if (item.DataContext is Models.Product selected)
                    {
                        vm.SearchProductQuery = selected.Name ?? "";
                        vm.IsProductDropdownOpen = false;
                        ProductSearchBox.Focus();
                        ProductSearchBox.CaretIndex = ProductSearchBox.Text.Length;
                        
                        if (vm.RechercherHistoriqueProduitCommand.CanExecute(null))
                        {
                            vm.RechercherHistoriqueProduitCommand.Execute(null);
                        }
                    }
                }
            }
        }
    }
}
