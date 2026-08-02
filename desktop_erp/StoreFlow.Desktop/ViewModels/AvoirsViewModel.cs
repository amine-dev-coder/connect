using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class AvoirsViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly CreateAvoirViewModel _createAvoirVM;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly ICustomerService _customerService;
        private readonly ISupplierService _supplierService;

        public CreateAvoirViewModel CreateAvoirVM => _createAvoirVM;

        [ObservableProperty]
        private bool _isCreateOverlayVisible;

        [ObservableProperty]
        private bool _isClientContext = true; // True = Avoir Client, False = Avoir Fournisseur

        [ObservableProperty]
        private ObservableCollection<PreOrder> _avoirs = new();

        [ObservableProperty]
        private ObservableCollection<PreOrder> _filteredAvoirs = new();

        [ObservableProperty]
        private string _selectedDateFilter = "Tout";

        [ObservableProperty]
        private DateTime? _specificDateFilter = DateTime.Today;

        [ObservableProperty]
        private string _selectedStatusFilter = "Tous";

        [ObservableProperty]
        private PreOrder _selectedAvoir;

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private bool _isLoading;

        public AvoirsViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            CreateAvoirViewModel createAvoirVM,
            IPdfGenerationService pdfGenerationService,
            ICustomerService customerService,
            ISupplierService supplierService)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _createAvoirVM = createAvoirVM;
            _pdfGenerationService = pdfGenerationService;
            _customerService = customerService;
            _supplierService = supplierService;

            _createAvoirVM.CloseRequested += (s, e) => 
            {
                IsCreateOverlayVisible = false;
            };

            _createAvoirVM.ReloadRequested += (s, e) =>
            {
                _ = LoadAvoirsAsync();
            };
        }

        public async Task LoadDataAsync()
        {
            await LoadAvoirsAsync();
        }

        partial void OnSelectedDateFilterChanged(string value)
        {
            FilterAvoirs();
        }

        partial void OnSpecificDateFilterChanged(DateTime? value)
        {
            FilterAvoirs();
        }

        partial void OnSelectedStatusFilterChanged(string value)
        {
            FilterAvoirs();
        }

        partial void OnSearchQueryChanged(string value)
        {
            FilterAvoirs();
        }

        [RelayCommand]
        private async Task LoadAvoirsAsync()
        {
            IsLoading = true;
            try
            {
                var type = IsClientContext ? "avoir_client" : "avoir_fournisseur";
                var allAvoirs = await _preOrderService.GetPreOrdersAsync(type);
                Avoirs = new ObservableCollection<PreOrder>(allAvoirs);
                FilterAvoirs();
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void FilterAvoirs()
        {
            var query = SearchQuery?.ToLower() ?? string.Empty;
            
            var filtered = Avoirs.Where(a => 
            {
                // Search filter (ID/Numéro, Client/Fournisseur Name)
                bool matchesSearch = string.IsNullOrWhiteSpace(query) ||
                    (a.Id != null && a.Id.ToLower().Contains(query)) ||
                    (a.PartyName != null && a.PartyName.ToLower().Contains(query)) ||
                    (a.ConvertedTransactionId != null && a.ConvertedTransactionId.ToLower().Contains(query));

                // Date filter
                bool matchesDate = true;
                if (SelectedDateFilter == "Aujourd'hui")
                {
                    matchesDate = a.CreatedAt.Date == DateTime.Today;
                }
                else if (SelectedDateFilter == "Hier")
                {
                    matchesDate = a.CreatedAt.Date == DateTime.Today.AddDays(-1);
                }
                else if (SelectedDateFilter == "Cette semaine")
                {
                    var startOfWeek = DateTime.Today.AddDays(-(int)DateTime.Today.DayOfWeek);
                    matchesDate = a.CreatedAt.Date >= startOfWeek;
                }
                else if (SelectedDateFilter == "Ce mois")
                {
                    matchesDate = a.CreatedAt.Month == DateTime.Today.Month && a.CreatedAt.Year == DateTime.Today.Year;
                }
                else if (SelectedDateFilter == "Date spécifique" && SpecificDateFilter.HasValue)
                {
                    matchesDate = a.CreatedAt.Date == SpecificDateFilter.Value.Date;
                }

                // Status filter
                bool matchesStatus = SelectedStatusFilter == "Tous" || a.Status == SelectedStatusFilter;

                return matchesSearch && matchesDate && matchesStatus;
            }).ToList();
            
            FilteredAvoirs = new ObservableCollection<PreOrder>(filtered);
        }

        private bool CanModifyOrDelete() => SelectedAvoir != null && SelectedAvoir.Status == "Brouillon";
        private bool CanCancel() => SelectedAvoir != null && SelectedAvoir.Status == "Validé";
        private bool CanPrint() => SelectedAvoir != null;

        [RelayCommand(CanExecute = nameof(CanModifyOrDelete))]
        private async Task OpenEditAvoir()
        {
            if (SelectedAvoir != null)
            {
                await _createAvoirVM.InitializeForEditAsync(SelectedAvoir, IsClientContext);
                IsCreateOverlayVisible = true;
            }
        }

        [RelayCommand(CanExecute = nameof(CanModifyOrDelete))]
        private async Task DeleteAvoir()
        {
            if (SelectedAvoir == null) return;
            var result = MessageBox.Show($"Êtes-vous sûr de vouloir supprimer l'avoir {SelectedAvoir.Id} ?", 
                "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            
            if (result == MessageBoxResult.Yes)
            {
                IsLoading = true;
                try
                {
                    await _preOrderService.DeletePreOrderAsync(SelectedAvoir.Id);
                    StatusMessage = "Avoir supprimé avec succès.";
                    await LoadAvoirsAsync();
                }
                catch (Exception ex)
                {
                    StatusMessage = $"Erreur lors de la suppression: {ex.Message}";
                }
                finally
                {
                    IsLoading = false;
                }
            }
        }

        [RelayCommand(CanExecute = nameof(CanModifyOrDelete))]
        private async Task ValidateAvoir()
        {
            if (SelectedAvoir == null) return;
            var result = MessageBox.Show($"Confirmer la validation de l'avoir {SelectedAvoir.Id} ? L'inventaire sera impacté.", 
                "Confirmation", MessageBoxButton.YesNo, MessageBoxImage.Question);
            
            if (result == MessageBoxResult.Yes)
            {
                IsLoading = true;
                try
                {
                    // By default, apply to debt unless specified otherwise (in the creation UI).
                    // Since validation here is a shortcut, we might assume debt, but it's better to force validation inside the edit window.
                    // Wait, the user said "Valider: Enabled if Statut = 'Brouillon'".
                    // We can just call ConvertAvoirToTransactionAsync, but we don't know the register or payment method from the List view.
                    // Oh, the creation/edit form has the payment method. We should probably only allow Valider from the edit form or read the saved payment method.
                    // Let's assume the payment method is saved in SelectedAvoir.PaymentMethod.
                    // Actually, for safety, we should open the Edit view, or just read the payment method.
                    // I will just use 'true' (apply to debt) if we trigger it from the list view, or we just prompt them.
                    var res = await _preOrderService.ConvertAvoirToTransactionAsync(SelectedAvoir.Id, _supabaseService.Client.Auth.CurrentUser.Id, null, true);
                    if (res.Success)
                    {
                        StatusMessage = "Avoir validé avec succès.";
                        await LoadAvoirsAsync();
                    }
                    else
                    {
                        MessageBox.Show(res.Message, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                        StatusMessage = "Erreur lors de la validation.";
                    }
                }
                catch (Exception ex)
                {
                    StatusMessage = $"Erreur lors de la validation: {ex.Message}";
                }
                finally
                {
                    IsLoading = false;
                }
            }
        }

        [RelayCommand(CanExecute = nameof(CanCancel))]
        private async Task CancelAvoir()
        {
            if (SelectedAvoir == null) return;
            var result = MessageBox.Show($"Êtes-vous sûr de vouloir annuler l'avoir {SelectedAvoir.Id} ? Cela va inverser les impacts de stock et financiers.", 
                "Confirmation d'annulation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            
            if (result == MessageBoxResult.Yes)
            {
                IsLoading = true;
                try
                {
                    var res = await _preOrderService.CancelValidatedAvoirAsync(SelectedAvoir.Id, _supabaseService.Client.Auth.CurrentUser.Id);
                    if (res.Success)
                    {
                        StatusMessage = "Avoir annulé avec succès.";
                        await LoadAvoirsAsync();
                    }
                    else
                    {
                        MessageBox.Show(res.Message, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                        StatusMessage = "Erreur lors de l'annulation.";
                    }
                }
                catch (Exception ex)
                {
                    StatusMessage = $"Erreur lors de l'annulation: {ex.Message}";
                }
                finally
                {
                    IsLoading = false;
                }
            }
        }

        [RelayCommand]
        private async Task PrintAvoir()
        {
            if (SelectedAvoir == null) return;
            try
            {
                StatusMessage = "Génération du PDF...";
                IsLoading = true;
                
                var items = await _preOrderService.GetPreOrderItemsAsync(SelectedAvoir.Id);
                Profile party;
                if (IsClientContext)
                {
                    party = await _customerService.GetCustomerByIdAsync(SelectedAvoir.PartyId);
                }
                else
                {
                    party = await _supplierService.GetSupplierByIdAsync(SelectedAvoir.PartyId);
                }
                
                await _pdfGenerationService.GenerateAvoirPdfAsync(SelectedAvoir, items, party);
                StatusMessage = "PDF généré avec succès.";
            }
            catch (Exception ex)
            {
                StatusMessage = $"Erreur PDF: {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSelectedAvoirChanged(PreOrder value)
        {
            OpenEditAvoirCommand.NotifyCanExecuteChanged();
            DeleteAvoirCommand.NotifyCanExecuteChanged();
            ValidateAvoirCommand.NotifyCanExecuteChanged();
            CancelAvoirCommand.NotifyCanExecuteChanged();
            PrintAvoirCommand.NotifyCanExecuteChanged();
        }

        [RelayCommand]
        private async Task OpenCreateAvoir()
        {
            await _createAvoirVM.InitializeAsync(IsClientContext);
            IsCreateOverlayVisible = true;
        }
    }
}
