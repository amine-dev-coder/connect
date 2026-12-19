using System;
using System.Windows;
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

        private void CloseButton_Click(object sender, RoutedEventArgs e)
        {
            Close();
        }
    }
}
