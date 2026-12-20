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
        private readonly ILocationService _locationService;

        public Action<Profile> OnClientAdded { get; set; }
        public Action<Profile> OnClientUpdated { get; set; }
        public Action OnCancel { get; set; }
        
        public string EditId { get; private set; }
        public bool IsAdmin => _customerService.IsAdmin;
        public bool IsCreateMode => string.IsNullOrEmpty(EditId);
        public bool IsEditMode => !IsCreateMode;
        public bool CanSetInitialDebt => IsAdmin && IsCreateMode;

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

        [ObservableProperty]
        private decimal _soldeInitial;

        [ObservableProperty]
        private System.Collections.ObjectModel.ObservableCollection<Wilaya> _wilayas;

        private Wilaya _selectedWilaya;
        public Wilaya SelectedWilaya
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
        private System.Collections.ObjectModel.ObservableCollection<Commune> _availableCommunes;

        [ObservableProperty]
        private Commune _selectedCommune;

        [ObservableProperty]
        private string _dialogTitle = "Nouveau Client";

        public QuickAddClientViewModel(ICustomerService customerService, ILocationService locationService)
        {
            _customerService = customerService;
            _locationService = locationService;
            Wilayas = new System.Collections.ObjectModel.ObservableCollection<Wilaya>();
            AvailableCommunes = new System.Collections.ObjectModel.ObservableCollection<Commune>();
            _ = LoadWilayasAsync();
        }

        private async Task LoadWilayasAsync()
        {
            try
            {
                Console.WriteLine("LoadWilayasAsync: Calling GetWilayasAsync...");
                var wilayas = await _locationService.GetWilayasAsync();
                Console.WriteLine($"LoadWilayasAsync: Got {wilayas?.Count ?? 0} wilayas from service.");
                
                System.Windows.Application.Current?.Dispatcher?.Invoke(() => 
                {
                    Wilayas.Clear();
                    if (wilayas != null)
                    {
                        foreach(var w in wilayas) Wilayas.Add(w);
                    }
                    Console.WriteLine($"LoadWilayasAsync: Added wilayas to UI collection. Collection count: {Wilayas.Count}");
                });
            }
            catch (Exception ex)
            {
                Console.WriteLine($"LoadWilayasAsync: Error: {ex}");
                System.Windows.Application.Current?.Dispatcher?.Invoke(() => 
                {
                    ErrorMessage = $"Error loading wilayas: {ex.Message}";
                });
            }
        }

        private async Task UpdateCommunesAsync()
        {
            try
            {
                SelectedCommune = null;
                if (SelectedWilaya != null)
                {
                    var communes = await _locationService.GetCommunesAsync(SelectedWilaya.WilayaId);
                    AvailableCommunes = new System.Collections.ObjectModel.ObservableCollection<Commune>(communes);
                }
                else
                {
                    AvailableCommunes.Clear();
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement des communes : {ex.Message}";
            }
        }

        [RelayCommand]
        public void Open()
        {
            _ = LoadWilayasAsync();
            DialogTitle = "Nouveau Client";
            EditId = null;
            OnPropertyChanged(nameof(IsCreateMode));
            OnPropertyChanged(nameof(IsEditMode));
            OnPropertyChanged(nameof(CanSetInitialDebt));
            Nom = string.Empty;
            Telephone = string.Empty;
            Email = string.Empty;
            Adresse = string.Empty;
            SoldeInitial = 0;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            SelectedWilaya = null;
            SelectedCommune = null;
            IsLoading = false;
            IsOpen = true;
        }

        public void OpenForEdit(Profile client)
        {
            DialogTitle = "Modifier le Client";
            EditId = client.Id;
            OnPropertyChanged(nameof(IsCreateMode));
            OnPropertyChanged(nameof(IsEditMode));
            OnPropertyChanged(nameof(CanSetInitialDebt));
            Nom = client.Name ?? string.Empty;
            Telephone = client.Phone ?? string.Empty;
            Email = Profile.IsPlaceholderEmail(client.Email) ? string.Empty : (client.Email ?? string.Empty);
            Adresse = client.Address ?? string.Empty;
            SoldeInitial = client.TotalDebt ?? 0;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            IsLoading = false;
            IsOpen = true;
            _ = LoadLocationForEditAsync(client.WilayaId, client.CommuneId);
        }

        private async Task LoadLocationForEditAsync(int? wilayaId, int? communeId)
        {
            try
            {
                if (Wilayas.Count == 0)
                {
                    await LoadWilayasAsync();
                }

                if (wilayaId.HasValue)
                {
                    SelectedWilaya = Wilayas.FirstOrDefault(w => w.WilayaId == wilayaId.Value);
                    if (SelectedWilaya != null)
                    {
                        await LoadCommuneForEdit(communeId);
                    }
                }
                else
                {
                    SelectedWilaya = null;
                }
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement de la localisation : {ex.Message}";
            }
        }

        private async Task LoadCommuneForEdit(int? communeId)
        {
            await UpdateCommunesAsync();
            if (communeId.HasValue)
            {
                SelectedCommune = AvailableCommunes.FirstOrDefault(c => c.CommuneId == communeId);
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

                    var cleanEmail = string.IsNullOrWhiteSpace(Email)
                        ? $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int"
                        : Email.Trim();

                    var newClient = new Profile
                    {
                        Id = Guid.NewGuid().ToString(),
                        Name = Nom.Trim(),
                        Phone = Telephone.Trim(),
                        Email = cleanEmail,
                        Address = string.IsNullOrWhiteSpace(Adresse) ? null : Adresse.Trim(),
                        WilayaId = SelectedWilaya?.WilayaId,
                        CommuneId = SelectedCommune?.CommuneId,
                        Role = "customer",
                        CreatedAt = DateTime.UtcNow,
                        TotalDebt = IsAdmin ? Math.Round(SoldeInitial, 2) : 0m
                    };

                    await _customerService.AddCustomerAsync(newClient);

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
                    
                    existingClient.Name = Nom.Trim();
                    existingClient.Phone = Telephone.Trim();
                    existingClient.Email = string.IsNullOrWhiteSpace(Email)
                        ? (Profile.IsPlaceholderEmail(existingClient.Email)
                            ? existingClient.Email
                            : $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int")
                        : Email.Trim();
                    existingClient.Address = Adresse?.Trim();
                    existingClient.WilayaId = SelectedWilaya?.WilayaId;
                    existingClient.CommuneId = SelectedCommune?.CommuneId;
                    // Solde / total_debt is strictly immutable via Modifier to protect accounting ledger integrity.
                    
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
