using System;
using System.Windows;
using System.Windows.Input;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class ProductStockCardWindow : Window
    {
        public ProductStockCardWindow(ProductStockCardViewModel viewModel)
        {
            InitializeComponent();
            DataContext = viewModel;
            Closed += OnWindowClosed;
        }

        private void OnWindowClosed(object? sender, EventArgs e)
        {
            Closed -= OnWindowClosed;
            if (DataContext is IDisposable disposable)
            {
                disposable.Dispose();
            }
        }

        private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.F && (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
            {
                SearchInput.Focus();
                SearchInput.SelectAll();
                e.Handled = true;
                return;
            }

            if (DataContext is ProductStockCardViewModel vm)
            {
                if (e.Key == Key.F5)
                {
                    if (vm.RefreshCommand.CanExecute(null))
                    {
                        vm.RefreshCommand.Execute(null);
                        e.Handled = true;
                    }
                    return;
                }

                if (e.Key == Key.Escape)
                {
                    if (!string.IsNullOrEmpty(vm.SearchQuery))
                    {
                        vm.ClearSearchCommand.Execute(null);
                        e.Handled = true;
                        return;
                    }
                }
            }

            if (e.Key == Key.Escape)
            {
                Close();
                e.Handled = true;
            }
        }

        private void CloseButton_Click(object sender, RoutedEventArgs e)
        {
            Close();
        }
    }
}
