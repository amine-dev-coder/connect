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
    public partial class DevisViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly CreatePreOrderViewModel _createPreOrderVM;
        private readonly ICustomerService _customerService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly DevisDetailViewModel _devisDetailVM;
        private readonly PaymentListViewModel _paymentListVM;

        [ObservableProperty]
        private ObservableCollection<PreOrder> _devis = new();

        [ObservableProperty]
        private ObservableCollection<PreOrder> _filteredDevis = new();

        [ObservableProperty]
        private string _selectedDateFilter = "Tout";

        [ObservableProperty]
        private DateTime? _specificDateFilter = DateTime.Today;

        [ObservableProperty]
        private PreOrder _selectedDevis;

        [ObservableProperty]
        private string _searchQuery = string.Empty;
        
        [ObservableProperty]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private bool _isCreateOverlayVisible;

        [ObservableProperty]
        private bool _isDetailOverlayVisible;

        [ObservableProperty]
        private bool _isPaymentOverlayVisible;

        public CreatePreOrderViewModel CreatePreOrderVM => _createPreOrderVM;
        public DevisDetailViewModel DevisDetailVM => _devisDetailVM;
        public PaymentListViewModel PaymentListVM => _paymentListVM;

        public DevisViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            CreatePreOrderViewModel createPreOrderVM,
            ICustomerService customerService,
            IPdfGenerationService pdfGenerationService,
            DevisDetailViewModel devisDetailVM,
            PaymentListViewModel paymentListVM)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _createPreOrderVM = createPreOrderVM;
            _customerService = customerService;
            _pdfGenerationService = pdfGenerationService;
            _devisDetailVM = devisDetailVM;
            _paymentListVM = paymentListVM;
            
            _createPreOrderVM.CloseRequested += (s, e) => 
            {
                IsCreateOverlayVisible = false;
                _ = LoadDevisAsync();
            };

            _devisDetailVM.CloseRequested += (s, e) => 
            {
                IsDetailOverlayVisible = false;
            };

            _devisDetailVM.ReloadRequested += (s, e) =>
            {
                _ = LoadDevisAsync();
            };

            _devisDetailVM.EditRequested += async (s, devis) =>
            {
                IsDetailOverlayVisible = false;
                
                // We need to fetch the customer profile to pass to CreatePreOrderVM
                var customer = new Profile { Id = devis.PartyId ?? "", Name = devis.PartyName ?? "Inconnu" };

                // Call InitializeForEditAsync on the create VM
                await _createPreOrderVM.InitializeForEditAsync(devis, customer);
                IsCreateOverlayVisible = true;
            };

            _devisDetailVM.OpenPaymentsRequested += async (s, transactionId) =>
            {
                await _paymentListVM.InitializeAsync(transactionId);
                IsPaymentOverlayVisible = true;
            };

            _paymentListVM.CloseRequested += (s, e) =>
            {
                IsPaymentOverlayVisible = false;
            };

            _paymentListVM.PaymentsChanged += (s, e) =>
            {
                // Payments changed, we may want to close or refresh DevisDetail view
                // For now, let's keep it simple.
            };

            _ = LoadDevisAsync();
        }

        partial void OnSelectedDateFilterChanged(string value)
        {
            FilterDevis();
        }

        partial void OnSpecificDateFilterChanged(DateTime? value)
        {
            FilterDevis();
        }

        [RelayCommand]
        private async Task LoadDevisAsync()
        {
            IsLoading = true;
            try
            {
                var allDevis = await _preOrderService.GetPreOrdersAsync("devis");
                Devis = new ObservableCollection<PreOrder>(allDevis);
                FilterDevis();
            }
            catch (Exception ex)
            {
                ShowStatusMessage($"Erreur: {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        partial void OnSearchQueryChanged(string value)
        {
            FilterDevis();
        }

        [RelayCommand]
        private void FilterDevis()
        {
            var query = SearchQuery?.ToLower() ?? string.Empty;
            
            var filtered = Devis.Where(d => 
            {
                // Search filter (ID or Client Name or Status or Amount)
                bool matchesSearch = string.IsNullOrWhiteSpace(query) ||
                    (d.Id != null && d.Id.ToLower().Contains(query)) ||
                    (d.PartyName != null && d.PartyName.ToLower().Contains(query)) ||
                    (d.Status != null && d.Status.ToLower().Contains(query)) ||
                    d.TotalAmount.ToString().Contains(query);

                // Date filter
                bool matchesDate = true;
                if (SelectedDateFilter == "Aujourd'hui")
                {
                    matchesDate = d.CreatedAt.Date == DateTime.Today;
                }
                else if (SelectedDateFilter == "Hier")
                {
                    matchesDate = d.CreatedAt.Date == DateTime.Today.AddDays(-1);
                }
                else if (SelectedDateFilter == "Date spécifique" && SpecificDateFilter.HasValue)
                {
                    matchesDate = d.CreatedAt.Date == SpecificDateFilter.Value.Date;
                }

                return matchesSearch && matchesDate;
            }).ToList();
            
            FilteredDevis = new ObservableCollection<PreOrder>(filtered);
        }

        [RelayCommand]
        private async Task OpenCreateDevis()
        {
            await CreatePreOrderVM.InitializeAsync("devis", null);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task OpenDetail(PreOrder devis)
        {
            if (devis == null) return;
            await DevisDetailVM.InitializeAsync(devis);
            IsDetailOverlayVisible = true;
        }

        private async void ShowStatusMessage(string message)
        {
            StatusMessage = message;
            await Task.Delay(3000);
            StatusMessage = string.Empty;
        }
    }
}
