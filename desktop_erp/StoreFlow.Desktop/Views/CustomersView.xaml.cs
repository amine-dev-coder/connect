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
            this.Unloaded += CustomersView_Unloaded;
        }

        private void CustomersView_Unloaded(object sender, RoutedEventArgs e)
        {
            this.IsVisibleChanged -= CustomersView_IsVisibleChanged;
            this.Unloaded -= CustomersView_Unloaded;
        }

        private void CustomersView_IsVisibleChanged(object sender, DependencyPropertyChangedEventArgs e)
        {
            // Initial load already executes from CustomersViewModel constructor;
            // avoid duplicate full customer list refetch when view first becomes visible.
        }

    }
}
