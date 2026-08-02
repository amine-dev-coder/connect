using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop
{
    public partial class MainWindow : Window
    {
        public MainWindow(LoginViewModel loginViewModel)
        {
            InitializeComponent();
            DataContext = loginViewModel;
            
            // Link PasswordBox to ViewModel (Simple approach for demo)
            PasswordInput.PasswordChanged += (s, e) => 
            {
                if (DataContext is LoginViewModel viewModel)
                {
                    viewModel.Password = ((PasswordBox)s).Password;
                }
            };
        }
    }
}