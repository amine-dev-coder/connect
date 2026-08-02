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
    public partial class BonsDeCommandeViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly SupabaseService _supabaseService;
        private readonly CreatePreOrderViewModel _createPreOrderVM;
        private readonly ISupplierService _supplierService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private readonly BonsDeCommandeDetailViewModel _bonsDeCommandeDetailVM;
        private readonly PaymentListViewModel _paymentListVM;

        public QuickAddSupplierViewModel QuickAddSupplierVM { get; }

        [ObservableProperty]
        private ObservableCollection<PreOrder> _bonsDeCommande = new();

        [ObservableProperty]
        private ObservableCollection<PreOrder> _filteredBonsDeCommande = new();

        [ObservableProperty]
        private string _selectedDateFilter = "Tout";

        [ObservableProperty]
        private DateTime? _specificDateFilter = DateTime.Today;

        [ObservableProperty]
        private PreOrder _selectedBon;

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
        public BonsDeCommandeDetailViewModel BonsDeCommandeDetailVM => _bonsDeCommandeDetailVM;
        public PaymentListViewModel PaymentListVM => _paymentListVM;

        public BonsDeCommandeViewModel(
            IPreOrderService preOrderService,
            SupabaseService supabaseService,
            CreatePreOrderViewModel createPreOrderVM,
            ISupplierService supplierService,
            IPdfGenerationService pdfGenerationService,
            BonsDeCommandeDetailViewModel bonsDeCommandeDetailVM,
            PaymentListViewModel paymentListVM,
            QuickAddSupplierViewModel quickAddSupplierVM)
        {
            _preOrderService = preOrderService;
            _supabaseService = supabaseService;
            _createPreOrderVM = createPreOrderVM;
            _supplierService = supplierService;
            _pdfGenerationService = pdfGenerationService;
            _bonsDeCommandeDetailVM = bonsDeCommandeDetailVM;
            _paymentListVM = paymentListVM;
            
            QuickAddSupplierVM = quickAddSupplierVM;
            QuickAddSupplierVM.OnSupplierAdded = (newSupplier) =>
            {
                // Optionally handle supplier added event globally if needed
            };
            
            _createPreOrderVM.CloseRequested += (s, e) => 
            {
                IsCreateOverlayVisible = false;
                _ = LoadBonsDeCommandeAsync();
            };

            _bonsDeCommandeDetailVM.CloseRequested += (s, e) => 
            {
                IsDetailOverlayVisible = false;
            };

            _bonsDeCommandeDetailVM.ReloadRequested += (s, e) =>
            {
                _ = LoadBonsDeCommandeAsync();
            };

            _bonsDeCommandeDetailVM.EditRequested += async (s, bon) =>
            {
                IsDetailOverlayVisible = false;
                
                var supplier = new Profile { Id = bon.PartyId ?? "", Name = bon.PartyName ?? "Inconnu" };

                await _createPreOrderVM.InitializeForEditAsync(bon, supplier);
                IsCreateOverlayVisible = true;
            };

            _bonsDeCommandeDetailVM.OpenPaymentsRequested += async (s, transactionId) =>
            {
                await _paymentListVM.InitializeAsync(transactionId);
                IsPaymentOverlayVisible = true;
            };

            _paymentListVM.CloseRequested += (s, e) =>
            {
                IsPaymentOverlayVisible = false;
            };

            _ = LoadBonsDeCommandeAsync();
        }

        partial void OnSelectedDateFilterChanged(string value)
        {
            FilterBonsDeCommande();
        }

        partial void OnSpecificDateFilterChanged(DateTime? value)
        {
            FilterBonsDeCommande();
        }

        [RelayCommand]
        private async Task LoadBonsDeCommandeAsync()
        {
            IsLoading = true;
            try
            {
                var allBons = await _preOrderService.GetPreOrdersAsync("bon_commande");
                BonsDeCommande = new ObservableCollection<PreOrder>(allBons);
                FilterBonsDeCommande();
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
            FilterBonsDeCommande();
        }

        [RelayCommand]
        private void FilterBonsDeCommande()
        {
            var query = SearchQuery?.ToLower() ?? string.Empty;
            
            var filtered = BonsDeCommande.Where(d => 
            {
                // Search filter (ID or Supplier Name or Status or Amount)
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
            
            FilteredBonsDeCommande = new ObservableCollection<PreOrder>(filtered);
        }

        [RelayCommand]
        private async Task OpenCreateBonDeCommande()
        {
            await CreatePreOrderVM.InitializeAsync("bon_commande", null);
            IsCreateOverlayVisible = true;
        }

        [RelayCommand]
        private async Task OpenDetail(PreOrder bon)
        {
            if (bon == null) return;
            await BonsDeCommandeDetailVM.InitializeAsync(bon);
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
