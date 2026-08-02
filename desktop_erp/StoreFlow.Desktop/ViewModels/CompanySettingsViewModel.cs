using System;
using System.IO;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CompanySettingsViewModel : ObservableObject
    {
        private readonly ICompanySettingsService _settingsService;

        [ObservableProperty]
        private CompanySettings _settings;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage;

        [ObservableProperty]
        private string _successMessage;

        public CompanySettingsViewModel(ICompanySettingsService settingsService)
        {
            _settingsService = settingsService;
        }

        public async Task InitializeAsync()
        {
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                SuccessMessage = string.Empty;
                Settings = await _settingsService.GetSettingsAsync();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void BrowseLogo()
        {
            var openFileDialog = new OpenFileDialog
            {
                Filter = "Image files (*.png;*.jpeg;*.jpg)|*.png;*.jpeg;*.jpg|All files (*.*)|*.*",
                Title = "Sélectionner un logo"
            };

            if (openFileDialog.ShowDialog() == true)
            {
                Settings.LogoPath = openFileDialog.FileName;
                OnPropertyChanged(nameof(Settings));
            }
        }

        [RelayCommand]
        private async Task SaveAsync()
        {
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                SuccessMessage = string.Empty;

                await _settingsService.SaveSettingsAsync(Settings);
                SuccessMessage = "Paramètres enregistrés avec succès.";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }
    }
}
