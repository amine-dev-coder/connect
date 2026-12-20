using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class KpiTargetSettingsView : UserControl
    {
        public KpiTargetSettingsView()
        {
            InitializeComponent();
            Loaded += KpiTargetSettingsView_Loaded;
        }

        private async void KpiTargetSettingsView_Loaded(object sender, RoutedEventArgs e)
        {
            if (DataContext is KpiTargetSettingsViewModel vm)
            {
                try
                {
                    await vm.EnsureLoadedAsync();
                }
                catch (System.Exception ex)
                {
                    System.Diagnostics.Debug.WriteLine($"KpiTargetSettingsView_Loaded error: {ex.Message}");
                }
            }
        }
    }
}
