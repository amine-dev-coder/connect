using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class CashRegistersView : UserControl
    {
        public CashRegistersView()
        {
            InitializeComponent();
        }

        private async void UserControl_Loaded(object sender, RoutedEventArgs e)
        {
            try
            {
                if (DataContext is CashRegistersViewModel viewModel)
                {
                    await viewModel.InitializeAsync();
                }
            }
            catch (System.Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"CashRegistersView Loaded error: {ex.Message}");
            }
        }
    }
}
