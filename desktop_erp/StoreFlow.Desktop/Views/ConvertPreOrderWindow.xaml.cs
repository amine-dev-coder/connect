using System.Windows;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class ConvertPreOrderWindow : Window
    {
        public PreOrderConvertResult? ConversionResult { get; private set; }

        public ConvertPreOrderWindow(ConvertPreOrderViewModel viewModel)
        {
            InitializeComponent();
            DataContext = viewModel;

            viewModel.ConversionSucceeded += (_, result) =>
            {
                ConversionResult = result;
                DialogResult = true;
                Close();
            };

            viewModel.CancelRequested += (_, _) =>
            {
                DialogResult = false;
                Close();
            };
        }
    }
}
