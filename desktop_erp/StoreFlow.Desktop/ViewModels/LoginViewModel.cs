using System;
using System.IO;
using System.Text.Json;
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
        private static readonly string PrefsFilePath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "StoreFlow",
            "login_prefs.json");

        [ObservableProperty]
        private string _email = string.Empty;

        [ObservableProperty]
        private string _password = string.Empty;

        [ObservableProperty]
        private bool _isPasswordVisible;

        [ObservableProperty]
        private bool _rememberEmail = true;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(LoginCommand))]
        private bool _isBusy;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasError))]
        private string _errorMessage = string.Empty;

        private readonly SupabaseService _supabaseService;

        public event EventHandler? LoginSucceeded;

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);

        public LoginViewModel(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
            LoadSavedEmailPreference();
        }

        private bool CanLogin() => !IsBusy;

        [RelayCommand]
        private void TogglePasswordVisibility()
        {
            IsPasswordVisible = !IsPasswordVisible;
        }

        [RelayCommand(CanExecute = nameof(CanLogin))]
        private async Task Login()
        {
            if (IsBusy) return;

            string cleanEmail = Email?.Trim() ?? string.Empty;
            if (string.IsNullOrWhiteSpace(cleanEmail) || string.IsNullOrWhiteSpace(Password))
            {
                ErrorMessage = "Veuillez saisir votre adresse email et votre mot de passe.";
                return;
            }

            if (!cleanEmail.Contains('@'))
            {
                ErrorMessage = "Veuillez saisir une adresse email valide.";
                return;
            }

            Email = cleanEmail;
            IsBusy = true;
            ErrorMessage = string.Empty;

            try
            {
                var (success, authError) = await _supabaseService.LoginWithDetailsAsync(cleanEmail, Password);

                if (success)
                {
                    var (isAllowed, roleError) = await _supabaseService.VerifyDesktopAccessAsync();
                    if (!isAllowed)
                    {
                        ErrorMessage = roleError ?? "Accès refusé.";
                        return;
                    }

                    SaveEmailPreference();
                    Password = string.Empty;

                    var mainView = App.AppHost!.Services.GetRequiredService<Views.MainView>();
                    Application.Current.MainWindow = mainView;
                    mainView.Show();

                    LoginSucceeded?.Invoke(this, EventArgs.Empty);
                }
                else
                {
                    ErrorMessage = !string.IsNullOrWhiteSpace(authError)
                        ? authError
                        : "Email ou mot de passe incorrect.";
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur système : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        private void LoadSavedEmailPreference()
        {
            try
            {
                if (!File.Exists(PrefsFilePath)) return;
                var json = File.ReadAllText(PrefsFilePath);
                var prefs = JsonSerializer.Deserialize<LoginPreferences>(json);
                if (prefs == null) return;

                RememberEmail = prefs.RememberEmail;
                if (prefs.RememberEmail && !string.IsNullOrWhiteSpace(prefs.LastEmail))
                {
                    Email = prefs.LastEmail.Trim();
                }
            }
            catch
            {
                // Ignore corrupt local preference file cleanly.
            }
        }

        private void SaveEmailPreference()
        {
            try
            {
                var dir = Path.GetDirectoryName(PrefsFilePath);
                if (!string.IsNullOrWhiteSpace(dir))
                    Directory.CreateDirectory(dir);

                var prefs = new LoginPreferences
                {
                    RememberEmail = RememberEmail,
                    LastEmail = RememberEmail ? Email.Trim() : string.Empty
                };

                File.WriteAllText(PrefsFilePath, JsonSerializer.Serialize(prefs));
            }
            catch
            {
                // Non-critical preference save failure should never block login.
            }
        }

        private sealed class LoginPreferences
        {
            public bool RememberEmail { get; set; } = true;
            public string LastEmail { get; set; } = string.Empty;
        }
    }
}
