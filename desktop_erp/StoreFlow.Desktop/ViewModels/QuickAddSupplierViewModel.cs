using System;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class QuickAddSupplierViewModel : ObservableObject
    {
        private readonly ISupplierService _supplierService;

        public Action<Profile> OnSupplierAdded { get; set; }
        public Action<Profile> OnSupplierUpdated { get; set; }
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
        private string _adresse = string.Empty;

        public QuickAddSupplierViewModel(ISupplierService supplierService)
        {
            _supplierService = supplierService;
        }

        [RelayCommand]
        public void Open()
        {
            EditId = null;
            Nom = string.Empty;
            Telephone = string.Empty;
            Adresse = string.Empty;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
        }

        public void OpenForEdit(Profile supplier)
        {
            EditId = supplier.Id;
            Nom = supplier.Name;
            Telephone = supplier.Phone;
            Adresse = supplier.Address;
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
                    bool exists = await _supplierService.SupplierExistsAsync(Nom, Telephone);
                    if (exists)
                    {
                        ErrorMessage = "Un fournisseur avec ce nom ou téléphone existe déjà.";
                        return;
                    }

                    var newSupplier = await _supplierService.QuickAddSupplierAsync(Nom, Telephone, Adresse);
                    SuccessMessage = "Fournisseur ajouté avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnSupplierAdded?.Invoke(newSupplier);
                }
                else
                {
                    var existingSupplier = await _supplierService.GetSupplierByIdAsync(EditId);
                    if (existingSupplier == null)
                    {
                        ErrorMessage = "Le fournisseur n'existe plus.";
                        return;
                    }
                    
                    existingSupplier.Name = Nom;
                    existingSupplier.Phone = Telephone;
                    existingSupplier.Address = Adresse;
                    
                    await _supplierService.UpdateSupplierAsync(existingSupplier);
                    SuccessMessage = "Fournisseur modifié avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnSupplierUpdated?.Invoke(existingSupplier);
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
