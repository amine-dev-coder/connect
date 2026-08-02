using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class CustomersView : UserControl
    {
        public CustomersView()
        {
            InitializeComponent();
            this.IsVisibleChanged += CustomersView_IsVisibleChanged;
        }

        private void CustomersView_IsVisibleChanged(object sender, DependencyPropertyChangedEventArgs e)
        {
            if (this.IsVisible && this.DataContext is CustomersViewModel vm)
            {
                if (vm.QuickAddClientVM != null && !vm.QuickAddClientVM.IsOpen && !vm.IsPaymentOverlayVisible) // Don't refresh if the screen is already active and just a dialog changed
                {
                    vm.LoadCustomersCommand.Execute(null);
                }
            }
        }

    }
}
