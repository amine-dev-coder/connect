using System.Windows;

namespace StoreFlow.Desktop.Views
{
    public partial class MainView : Window
    {
        public MainView(ViewModels.MainViewModel mainViewModel)
        {
            InitializeComponent();
            DataContext = mainViewModel;
        }

        private void Sidebar_MouseEnter(object sender, System.Windows.Input.MouseEventArgs e)
        {
            if (DataContext is ViewModels.MainViewModel vm)
            {
                vm.IsSidebarExpanded = true;
            }
        }

        private void Sidebar_MouseLeave(object sender, System.Windows.Input.MouseEventArgs e)
        {
            if (DataContext is ViewModels.MainViewModel vm)
            {
                vm.IsSidebarExpanded = false;
            }
        }
    }
}
