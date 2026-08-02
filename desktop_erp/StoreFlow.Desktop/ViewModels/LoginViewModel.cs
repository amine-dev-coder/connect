using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Extensions.DependencyInjection;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class LoginViewModel : ObservableObject
    {
        [ObservableProperty]
        private string _email;

        [ObservableProperty]
        private string _password;

        [ObservableProperty]
        private bool _isBusy;

        [ObservableProperty]
        private string _errorMessage;

        private readonly SupabaseService _supabaseService;

        public LoginViewModel(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        [RelayCommand]
        private async Task Login()
        {
            if (string.IsNullOrWhiteSpace(Email) || string.IsNullOrWhiteSpace(Password))
            {
                ErrorMessage = "Veuillez remplir tous les champs.";
                return;
            }

            IsBusy = true;
            ErrorMessage = string.Empty;

            bool success = await _supabaseService.LoginAsync(Email, Password);

            if (success)
            {
                // Auth Guard: Check if user is an admin
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (userId != null)
                {
                    var role = await _supabaseService.GetUserRoleAsync(userId);
                    if (role != "admin")
                    {
                        // Deny access
                        _supabaseService.Logout();
                        ErrorMessage = "Accès refusé. L'application Desktop est réservée aux administrateurs.";
                        IsBusy = false;
                        return;
                    }
                }
                else
                {
                    _supabaseService.Logout();
                    ErrorMessage = "Erreur de récupération de l'utilisateur.";
                    IsBusy = false;
                    return;
                }

                // Navigate to Main View (The new Shell)
                Views.MainView mainView = App.AppHost.Services.GetRequiredService<Views.MainView>();
                mainView.Show();
                
                // Close current login window
                Application.Current.MainWindow.Close();
                Application.Current.MainWindow = mainView;
            }
            else
            {
                ErrorMessage = "Email ou mot de passe incorrect.";
            }

            IsBusy = false;
        }
    }
}
