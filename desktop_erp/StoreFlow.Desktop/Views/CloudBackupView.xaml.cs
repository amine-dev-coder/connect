using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class CloudBackupView : UserControl
    {
        public CloudBackupView()
        {
            InitializeComponent();
            Unloaded += CloudBackupView_Unloaded;
        }

        private void CloudBackupView_Unloaded(object sender, RoutedEventArgs e)
        {
            if (DataContext is CloudBackupViewModel vm)
            {
                vm.StopPolling();
            }
        }
    }
}
