using System;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class QuickAddClientViewModel : ObservableObject
    {
        private readonly ICustomerService _customerService;

        public Action<Profile> OnClientAdded { get; set; }
        public Action<Profile> OnClientUpdated { get; set; }
        public Action OnCancel { get; set; }
        
        public string EditId { get; private set; }

        [ObservableProperty]
        private bool _isOpen;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage;

        [ObservableProperty]
        private string _successMessage;

        [ObservableProperty]
        private string _nom = string.Empty;

        [ObservableProperty]
        private string _telephone = string.Empty;

        [ObservableProperty]
        private string _email = string.Empty;

        [ObservableProperty]
        private string _adresse = string.Empty;

        public QuickAddClientViewModel(ICustomerService customerService)
        {
            _customerService = customerService;
        }

        [RelayCommand]
        public void Open()
        {
            EditId = null;
            Nom = string.Empty;
            Telephone = string.Empty;
            Email = string.Empty;
            Adresse = string.Empty;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
        }

        public void OpenForEdit(Profile client)
        {
            EditId = client.Id;
            Nom = client.Name;
            Telephone = client.Phone;
            Email = client.Email == "no-email@storeflow.com" ? "" : client.Email;
            Adresse = client.Address;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
        }

        [RelayCommand]
        public void Cancel()
        {
            IsOpen = false;
            OnCancel?.Invoke();
        }

        [RelayCommand]
        public async Task SaveAsync()
        {
            if (string.IsNullOrWhiteSpace(Nom) || string.IsNullOrWhiteSpace(Telephone))
            {
                ErrorMessage = "Le nom et le téléphone sont obligatoires.";
                return;
            }

            IsLoading = true;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            try
            {
                if (string.IsNullOrEmpty(EditId))
                {
                    // Adding new
                    bool exists = await _customerService.CustomerExistsAsync(Nom, Telephone);
                    if (exists)
                    {
                        ErrorMessage = "Un client avec ce nom ou téléphone existe déjà.";
                        return;
                    }

                    var newClient = await _customerService.QuickAddCustomerAsync(Nom, Telephone, Email, Adresse);
                    SuccessMessage = "Client ajouté avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnClientAdded?.Invoke(newClient);
                }
                else
                {
                    // Editing existing
                    var existingClient = await _customerService.GetCustomerByIdAsync(EditId);
                    if (existingClient == null)
                    {
                        ErrorMessage = "Le client n'existe plus.";
                        return;
                    }
                    
                    existingClient.Name = Nom;
                    existingClient.Phone = Telephone;
                    existingClient.Email = string.IsNullOrWhiteSpace(Email) ? "no-email@storeflow.com" : Email;
                    existingClient.Address = Adresse;
                    
                    await _customerService.UpdateCustomerAsync(existingClient);
                    SuccessMessage = "Client modifié avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnClientUpdated?.Invoke(existingClient);
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }
    }
}
