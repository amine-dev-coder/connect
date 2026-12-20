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
    public partial class QuickAddSupplierViewModel : ObservableObject
    {
        private readonly ISupplierService _supplierService;
        private readonly ILocationService _locationService;

        public Action<Profile>? OnSupplierAdded { get; set; }
        public Action<Profile>? OnSupplierUpdated { get; set; }
        public Action? OnCancel { get; set; }

        private string? _editId;
        public string? EditId
        {
            get => _editId;
            private set
            {
                if (SetProperty(ref _editId, value))
                {
                    OnPropertyChanged(nameof(IsCreateMode));
                    OnPropertyChanged(nameof(IsEditMode));
                    OnPropertyChanged(nameof(CanSetInitialDebt));
                }
            }
        }

        public bool IsAdmin => _supplierService.IsAdmin;
        public bool IsCreateMode => string.IsNullOrEmpty(EditId);
        public bool IsEditMode => !IsCreateMode;
        public bool CanSetInitialDebt => IsAdmin && IsCreateMode;

        [ObservableProperty]
        private bool _isOpen;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        private string _successMessage = string.Empty;

        [ObservableProperty]
        private string _nom = string.Empty;

        [ObservableProperty]
        private string _nomContact = string.Empty;

        [ObservableProperty]
        private string _telephone = string.Empty;

        [ObservableProperty]
        private string _email = string.Empty;

        [ObservableProperty]
        private string _rc = string.Empty;

        [ObservableProperty]
        private string _nif = string.Empty;

        [ObservableProperty]
        private string _adresse = string.Empty;

        [ObservableProperty]
        private decimal _soldeInitial;

        [ObservableProperty]
        private ObservableCollection<Wilaya> _wilayas = new();

        private Wilaya? _selectedWilaya;
        public Wilaya? SelectedWilaya
        {
            get => _selectedWilaya;
            set
            {
                if (SetProperty(ref _selectedWilaya, value))
                {
                    _ = UpdateCommunesAsync();
                }
            }
        }

        [ObservableProperty]
        private ObservableCollection<Commune> _availableCommunes = new();

        [ObservableProperty]
        private Commune? _selectedCommune;

        [ObservableProperty]
        private string _dialogTitle = "Nouveau Fournisseur";

        public QuickAddSupplierViewModel(ISupplierService supplierService, ILocationService locationService)
        {
            _supplierService = supplierService;
            _locationService = locationService;
            _ = LoadWilayasAsync();
        }

        private async Task LoadWilayasAsync()
        {
            try
            {
                await _locationService.InitializeCacheAsync();
                var wilayas = await _locationService.GetWilayasAsync();

                App.Current.Dispatcher.Invoke(() =>
                {
                    Wilayas.Clear();
                    foreach (var w in wilayas) Wilayas.Add(w);
                });
            }
            catch (Exception ex)
            {
                App.Current.Dispatcher.Invoke(() =>
                {
                    ErrorMessage = $"Erreur de chargement des wilayas : {ex.Message}";
                });
            }
        }

        private async Task UpdateCommunesAsync()
        {
            SelectedCommune = null;
            if (SelectedWilaya != null)
            {
                var communes = await _locationService.GetCommunesAsync(SelectedWilaya.WilayaId);
                AvailableCommunes = new ObservableCollection<Commune>(communes);
            }
            else
            {
                AvailableCommunes.Clear();
            }
        }

        [RelayCommand]
        public void Open()
        {
            _ = LoadWilayasAsync();
            DialogTitle = "Nouveau Fournisseur";
            EditId = null;
            Nom = string.Empty;
            NomContact = string.Empty;
            Telephone = string.Empty;
            Email = string.Empty;
            Rc = string.Empty;
            Nif = string.Empty;
            Adresse = string.Empty;
            SoldeInitial = 0m;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            SelectedWilaya = null;
            SelectedCommune = null;
            IsLoading = false;
            IsOpen = true;
        }

        public void OpenForEdit(Profile supplier)
        {
            if (supplier == null) return;

            DialogTitle = "Modifier le Fournisseur";
            EditId = supplier.Id;
            Nom = supplier.Name ?? string.Empty;
            NomContact = supplier.ContactName ?? string.Empty;
            Telephone = supplier.Phone ?? string.Empty;
            Email = supplier.HasRealEmail ? (supplier.Email ?? string.Empty) : string.Empty;
            Rc = supplier.RC ?? string.Empty;
            Nif = supplier.NIF ?? string.Empty;
            Adresse = supplier.Address ?? string.Empty;
            SoldeInitial = supplier.TotalDebt ?? 0m;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            IsLoading = false;
            IsOpen = true;

            _ = InitializeLocationForEditAsync(supplier.WilayaId, supplier.CommuneId);
        }

        private async Task InitializeLocationForEditAsync(int? wilayaId, int? communeId)
        {
            if (Wilayas.Count == 0)
            {
                await LoadWilayasAsync();
            }

            if (wilayaId.HasValue)
            {
                var wilaya = Wilayas.FirstOrDefault(w => w.WilayaId == wilayaId.Value);
                SetProperty(ref _selectedWilaya, wilaya, nameof(SelectedWilaya));
                OnPropertyChanged(nameof(SelectedWilaya));

                if (wilaya != null)
                {
                    await UpdateCommunesAsync();
                    if (communeId.HasValue)
                    {
                        SelectedCommune = AvailableCommunes.FirstOrDefault(c => c.CommuneId == communeId.Value);
                    }
                }
            }
            else
            {
                SelectedWilaya = null;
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
            if (string.IsNullOrWhiteSpace(Nom) || string.IsNullOrWhiteSpace(Telephone))
            {
                ErrorMessage = "Le nom de l'entreprise et le téléphone sont obligatoires.";
                return;
            }

            IsLoading = true;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            try
            {
                string cleanName = Nom.Trim();
                string cleanPhone = Telephone.Trim();
                string? cleanContact = string.IsNullOrWhiteSpace(NomContact) ? null : NomContact.Trim();
                string? cleanEmail = string.IsNullOrWhiteSpace(Email) ? null : Email.Trim();
                string? cleanRc = string.IsNullOrWhiteSpace(Rc) ? null : Rc.Trim();
                string? cleanNif = string.IsNullOrWhiteSpace(Nif) ? null : Nif.Trim();
                string cleanAddress = Adresse?.Trim() ?? string.Empty;

                if (string.IsNullOrEmpty(EditId))
                {
                    bool exists = await _supplierService.SupplierExistsAsync(cleanName, cleanPhone);
                    if (exists)
                    {
                        ErrorMessage = "Un fournisseur avec ce nom ou téléphone existe déjà.";
                        return;
                    }

                    var newSupplier = new Profile
                    {
                        Id = Guid.NewGuid().ToString(),
                        Name = cleanName,
                        ContactName = cleanContact,
                        Phone = cleanPhone,
                        Email = string.IsNullOrWhiteSpace(cleanEmail)
                            ? $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int"
                            : cleanEmail,
                        RC = cleanRc,
                        NIF = cleanNif,
                        Address = string.IsNullOrWhiteSpace(cleanAddress) ? null : cleanAddress,
                        WilayaId = SelectedWilaya?.WilayaId,
                        CommuneId = SelectedCommune?.CommuneId,
                        Role = "supplier",
                        CreatedAt = DateTime.UtcNow,
                        TotalDebt = IsAdmin ? Math.Round(SoldeInitial, 2) : 0m
                    };

                    await _supplierService.AddSupplierAsync(newSupplier);

                    SuccessMessage = "Fournisseur ajouté avec succès !";
                    await Task.Delay(700);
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

                    existingSupplier.Name = cleanName;
                    existingSupplier.ContactName = cleanContact;
                    existingSupplier.Phone = cleanPhone;
                    if (!string.IsNullOrWhiteSpace(cleanEmail))
                    {
                        existingSupplier.Email = cleanEmail;
                    }
                    else if (Profile.IsPlaceholderEmail(existingSupplier.Email))
                    {
                        existingSupplier.Email = $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int";
                    }
                    existingSupplier.RC = cleanRc;
                    existingSupplier.NIF = cleanNif;
                    existingSupplier.Address = cleanAddress;
                    existingSupplier.WilayaId = SelectedWilaya?.WilayaId;
                    existingSupplier.CommuneId = SelectedCommune?.CommuneId;
                    // Strictly preserve TotalDebt on edit so ledger integrity cannot be bypassed

                    await _supplierService.UpdateSupplierAsync(existingSupplier);
                    SuccessMessage = "Fournisseur modifié avec succès !";
                    await Task.Delay(700);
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
