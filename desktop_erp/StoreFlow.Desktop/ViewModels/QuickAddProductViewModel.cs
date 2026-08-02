using System;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class QuickAddProductViewModel : ObservableObject
    {
        private readonly IProductService _productService;

        public Action<Product> OnProductAdded { get; set; }
        public Action<Product> OnProductUpdated { get; set; }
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
        private string _reference = string.Empty;

        [ObservableProperty]
        private string _marque = string.Empty;

        [ObservableProperty]
        private int _piecesPerCarton = 1;

        [ObservableProperty]
        private decimal _prixAchat = 0;

        [ObservableProperty]
        private decimal _prixDetail = 0;

        [ObservableProperty]
        private decimal _prixGros = 0;

        public QuickAddProductViewModel(IProductService productService)
        {
            _productService = productService;
        }

        [RelayCommand]
        public void Open()
        {
            EditId = null;
            Nom = string.Empty;
            Reference = string.Empty;
            Marque = string.Empty;
            PiecesPerCarton = 1;
            PrixAchat = 0;
            PrixDetail = 0;
            PrixGros = 0;
            
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
        }

        public void OpenForEdit(Product product)
        {
            EditId = product.Id.ToString();
            Nom = product.Name;
            Reference = product.Reference;
            Marque = product.Brand;
            PiecesPerCarton = product.PiecesPerCarton ?? 1;
            PrixAchat = product.BuyingPrice ?? 0;
            PrixDetail = product.PricePerUnit ?? 0;
            PrixGros = product.PricePerCarton ?? 0;
            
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
            if (string.IsNullOrWhiteSpace(Nom))
            {
                ErrorMessage = "Le nom du produit est obligatoire.";
                return;
            }

            if (PrixAchat < 0 || PrixDetail < 0 || PrixGros < 0 || PiecesPerCarton <= 0)
            {
                ErrorMessage = "Veuillez entrer des valeurs numériques valides et positives.";
                return;
            }

            IsLoading = true;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            try
            {
                if (string.IsNullOrEmpty(EditId))
                {
                    bool exists = await _productService.ProductExistsAsync(Nom);
                    if (exists)
                    {
                        ErrorMessage = "Un produit avec ce nom existe déjà.";
                        return;
                    }

                    var newProduct = await _productService.QuickAddProductAsync(
                        Nom, Reference, Marque, PiecesPerCarton, PrixAchat, PrixDetail, PrixGros);
                    
                    SuccessMessage = "Produit ajouté avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnProductAdded?.Invoke(newProduct);
                }
                else
                {
                    var existingProduct = await _productService.GetProductByIdAsync(EditId);
                    if (existingProduct == null)
                    {
                        ErrorMessage = "Le produit n'existe plus.";
                        return;
                    }
                    
                    existingProduct.Name = Nom;
                    existingProduct.Reference = Reference;
                    existingProduct.Brand = Marque;
                    existingProduct.PiecesPerCarton = PiecesPerCarton;
                    existingProduct.BuyingPrice = PrixAchat;
                    existingProduct.PricePerUnit = PrixDetail;
                    existingProduct.PricePerCarton = PrixGros;
                    
                    await _productService.UpdateProductAsync(existingProduct);
                    SuccessMessage = "Produit modifié avec succès !";
                    await Task.Delay(1000);
                    IsOpen = false;
                    OnProductUpdated?.Invoke(existingProduct);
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
