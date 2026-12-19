using System;
using System.Collections.ObjectModel;
using System.Linq;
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

        public Action<Product>? OnProductAdded { get; set; }
        public Action<Product>? OnProductUpdated { get; set; }
        public Action? OnCancel { get; set; }

        public string? EditId { get; private set; }

        public bool IsEditMode => !string.IsNullOrEmpty(EditId);
        public string ModalTitle => IsEditMode ? "Modifier le Produit" : "Nouveau Produit";

        [ObservableProperty]
        private bool _isOpen;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string? _errorMessage;

        [ObservableProperty]
        private string? _successMessage;

        [ObservableProperty]
        private string _nom = string.Empty;

        [ObservableProperty]
        private string _reference = string.Empty;

        [ObservableProperty]
        private string _marque = string.Empty;

        [ObservableProperty]
        private string _barcode = string.Empty;

        [ObservableProperty]
        private int _piecesPerCarton = 1;

        [ObservableProperty]
        private int _stockMinimum = 10;

        [ObservableProperty]
        private bool _isActiveProduct = true;

        [ObservableProperty]
        private decimal _prixAchat = 0;

        [ObservableProperty]
        private decimal _prixDetail = 0;

        [ObservableProperty]
        private decimal _prixGros = 0;

        public ObservableCollection<Category> Categories { get; } = new();

        [ObservableProperty]
        private Category? _selectedCategory;

        // Inline Category Creation
        [ObservableProperty]
        private bool _isAddingCategory;

        [ObservableProperty]
        private string _newCategoryName = string.Empty;

        public QuickAddProductViewModel(IProductService productService)
        {
            _productService = productService;
        }

        // Live Margin Preview Properties
        public string RetailMarginPreviewText => BuildMarginText(PrixAchat, PrixDetail);
        public string WholesaleMarginPreviewText => BuildMarginText(PrixAchat, PrixGros);
        public string RetailMarginColor => (PrixDetail - PrixAchat) > 0 ? "#059669" : ((PrixDetail - PrixAchat) < 0 ? "#DC2626" : "#64748B");
        public string WholesaleMarginColor => (PrixGros - PrixAchat) > 0 ? "#059669" : ((PrixGros - PrixAchat) < 0 ? "#DC2626" : "#64748B");

        partial void OnPrixAchatChanged(decimal value) => NotifyMarginPreview();
        partial void OnPrixDetailChanged(decimal value) => NotifyMarginPreview();
        partial void OnPrixGrosChanged(decimal value) => NotifyMarginPreview();

        private void NotifyMarginPreview()
        {
            OnPropertyChanged(nameof(RetailMarginPreviewText));
            OnPropertyChanged(nameof(WholesaleMarginPreviewText));
            OnPropertyChanged(nameof(RetailMarginColor));
            OnPropertyChanged(nameof(WholesaleMarginColor));
        }

        private static string BuildMarginText(decimal cost, decimal sell)
        {
            if (sell <= 0 && cost <= 0) return "Marge : —";
            decimal diff = Math.Round(sell - cost, 2);
            if (cost > 0)
            {
                decimal pct = Math.Round((diff / cost) * 100m, 1);
                string sign = diff > 0 ? "+" : "";
                return $"Marge : {sign}{diff:N2} DA ({sign}{pct:N1}%)";
            }
            return $"Marge : {diff:N2} DA";
        }

        [RelayCommand]
        public void Open()
        {
            EditId = null;
            OnPropertyChanged(nameof(IsEditMode));
            OnPropertyChanged(nameof(ModalTitle));

            Nom = string.Empty;
            Reference = string.Empty;
            Marque = string.Empty;
            Barcode = string.Empty;
            PiecesPerCarton = 1;
            StockMinimum = 10;
            IsActiveProduct = true;
            PrixAchat = 0;
            PrixDetail = 0;
            PrixGros = 0;
            IsAddingCategory = false;
            NewCategoryName = string.Empty;

            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
            NotifyMarginPreview();

            _ = LoadCategoriesAsync(null);
        }

        public void OpenForEdit(Product product)
        {
            EditId = product.Id.ToString();
            OnPropertyChanged(nameof(IsEditMode));
            OnPropertyChanged(nameof(ModalTitle));

            Nom = product.Name ?? string.Empty;
            Reference = product.Reference ?? string.Empty;
            Marque = product.Brand ?? string.Empty;
            Barcode = product.Barcode ?? string.Empty;
            PiecesPerCarton = product.PiecesPerCarton ?? 1;
            StockMinimum = product.StockMinimum ?? 10;
            IsActiveProduct = product.IsActive ?? true;
            PrixAchat = product.BuyingPrice ?? 0;
            PrixDetail = product.PricePerUnit ?? 0;
            PrixGros = product.PricePerCarton ?? 0;
            IsAddingCategory = false;
            NewCategoryName = string.Empty;

            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;
            NotifyMarginPreview();

            _ = LoadCategoriesAsync(product.CategoryId);
        }

        private async Task LoadCategoriesAsync(int? selectCategoryId)
        {
            try
            {
                var cats = await _productService.GetCategoriesAsync();
                Categories.Clear();
                Categories.Add(new Category { Id = 0, Name = "Sans catégorie" });
                foreach (var c in cats)
                {
                    Categories.Add(c);
                }

                SelectedCategory = (selectCategoryId.HasValue && selectCategoryId.Value > 0)
                    ? Categories.FirstOrDefault(c => c.Id == selectCategoryId.Value) ?? Categories[0]
                    : Categories[0];
            }
            catch
            {
                if (Categories.Count == 0)
                {
                    Categories.Add(new Category { Id = 0, Name = "Sans catégorie" });
                    SelectedCategory = Categories[0];
                }
            }
        }

        [RelayCommand]
        private void GenerateBarcode()
        {
            // Generate valid internal-use EAN-13 (prefix 200 + 9 digits + Mod10 check digit)
            var ticks = (DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() % 1_000_000_000L).ToString("D9");
            string base12 = "200" + ticks;
            int sum = 0;
            for (int i = 0; i < 12; i++)
            {
                int digit = base12[i] - '0';
                sum += (i % 2 == 0) ? digit : digit * 3;
            }
            int check = (10 - (sum % 10)) % 10;
            Barcode = base12 + check;
        }

        [RelayCommand]
        private void ToggleAddCategory()
        {
            IsAddingCategory = !IsAddingCategory;
            NewCategoryName = string.Empty;
        }

        [RelayCommand]
        private async Task CreateNewCategoryAsync()
        {
            if (string.IsNullOrWhiteSpace(NewCategoryName)) return;

            try
            {
                ErrorMessage = string.Empty;
                var created = await _productService.CreateCategoryAsync(NewCategoryName);
                var existing = Categories.FirstOrDefault(c => c.Id == created.Id);
                if (existing == null)
                {
                    Categories.Add(created);
                    existing = created;
                }
                SelectedCategory = existing;
                IsAddingCategory = false;
                NewCategoryName = string.Empty;
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Impossible de créer la catégorie : {ex.Message}";
            }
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

            if (PrixAchat < 0 || PrixDetail < 0 || PrixGros < 0 || PiecesPerCarton <= 0 || StockMinimum < 0)
            {
                ErrorMessage = "Veuillez entrer des valeurs numériques valides (colisage ≥ 1, prix/stock min ≥ 0).";
                return;
            }

            IsLoading = true;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            try
            {
                int? categoryId = (SelectedCategory != null && SelectedCategory.Id > 0)
                    ? SelectedCategory.Id
                    : null;

                if (string.IsNullOrEmpty(EditId))
                {
                    bool exists = await _productService.ProductExistsAsync(Nom);
                    if (exists)
                    {
                        ErrorMessage = "Un produit avec ce nom existe déjà.";
                        return;
                    }

                    var newProduct = await _productService.QuickAddProductAsync(
                        Nom, Reference, Marque, PiecesPerCarton, PrixAchat, PrixDetail, PrixGros,
                        Barcode, categoryId, StockMinimum, IsActiveProduct);

                    SuccessMessage = "Produit ajouté avec succès !";
                    await Task.Delay(700);
                    IsOpen = false;
                    OnProductAdded?.Invoke(newProduct);
                }
                else
                {
                    if (!Guid.TryParse(EditId, out var editGuid))
                    {
                        ErrorMessage = "Identifiant produit invalide.";
                        return;
                    }

                    bool duplicateName = await _productService.ProductExistsAsync(Nom, editGuid);
                    if (duplicateName)
                    {
                        ErrorMessage = "Un autre produit porte déjà ce nom.";
                        return;
                    }

                    var updateRes = await _productService.UpdateProductMetadataAsync(
                        editGuid,
                        Nom,
                        Reference,
                        Marque,
                        Barcode,
                        categoryId,
                        PiecesPerCarton,
                        PrixAchat,
                        PrixDetail,
                        PrixGros,
                        StockMinimum,
                        IsActiveProduct);

                    if (!updateRes.Success)
                    {
                        ErrorMessage = updateRes.Message;
                        return;
                    }

                    var refreshed = await _productService.GetProductByIdAsync(EditId) ?? new Product
                    {
                        Id = editGuid,
                        Name = Nom.Trim(),
                        Reference = Reference,
                        Brand = Marque,
                        Barcode = Barcode,
                        CategoryId = categoryId,
                        PiecesPerCarton = PiecesPerCarton,
                        BuyingPrice = PrixAchat,
                        PricePerUnit = PrixDetail,
                        PricePerCarton = PrixGros,
                        StockMinimum = StockMinimum,
                        IsActive = IsActiveProduct
                    };

                    SuccessMessage = "Produit modifié avec succès !";
                    await Task.Delay(700);
                    IsOpen = false;
                    OnProductUpdated?.Invoke(refreshed);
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
