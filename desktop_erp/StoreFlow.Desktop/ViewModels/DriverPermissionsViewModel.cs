using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public sealed class PermissionToggleItemVm : ObservableObject
    {
        private readonly Action _onChanged;
        private bool _isEnabled;

        public string Key { get; }
        public string Title { get; }
        public string Description { get; }
        public bool IsSensitive { get; }

        public bool IsEnabled
        {
            get => _isEnabled;
            set
            {
                if (SetProperty(ref _isEnabled, value))
                    _onChanged();
            }
        }

        public PermissionToggleItemVm(string key, string title, string description, bool isSensitive, Action onChanged)
        {
            Key = key;
            Title = title;
            Description = description;
            IsSensitive = isSensitive;
            _onChanged = onChanged;
        }

        public void SetSilent(bool value)
        {
            SetProperty(ref _isEnabled, value, nameof(IsEnabled));
        }
    }

    public sealed class PermissionCategoryGroupVm
    {
        public string Title { get; init; } = string.Empty;
        public string Icon { get; init; } = string.Empty;
        public string AccentColor { get; init; } = "#4F46E5";
        public ObservableCollection<PermissionToggleItemVm> Items { get; } = new();
    }

    public partial class DriverPermissionsViewModel : ObservableObject, IDisposable
    {
        private readonly IDriverPermissionService _permissionService;
        private readonly SupabaseService _supabaseService;
        private CancellationTokenSource? _loadCts;
        private bool _suppressToggleCallback;

        private DriverPermissionsWorkspaceResult _workspace = new();
        private readonly List<DriverPermissionSummaryDto> _allDrivers = new();
        private readonly List<DriverPermissionAuditDto> _allAuditLogs = new();
        private readonly Dictionary<string, PermissionToggleItemVm> _toggleLookup = new(StringComparer.OrdinalIgnoreCase);

        public ObservableCollection<DriverPermissionSummaryDto> FilteredDrivers { get; } = new();
        public ObservableCollection<PermissionCategoryGroupVm> PermissionGroups { get; } = new();
        public ObservableCollection<DriverPermissionAuditDto> FilteredAuditLogs { get; } = new();

        [ObservableProperty]
        private DriverPermissionSummaryDto? _selectedDriver;

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private string _currentPreset = "standard_driver";

        [ObservableProperty]
        private string _auditReason = string.Empty;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(SavePermissionsCommand))]
        [NotifyCanExecuteChangedFor(nameof(ResetToDefaultCommand))]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(SavePermissionsCommand))]
        [NotifyCanExecuteChangedFor(nameof(ResetToDefaultCommand))]
        private bool _isSaving;

        [ObservableProperty]
        private bool _hasUnsavedChanges;

        [ObservableProperty]
        private bool _showAuditTab;

        [ObservableProperty]
        private bool _filterAuditBySelectedDriver;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasError))]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasStatusBanner))]
        private string _statusMessage = string.Empty;

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);
        public bool HasStatusBanner => !string.IsNullOrWhiteSpace(StatusMessage);
        public bool HasSelectedDriver => SelectedDriver != null;
        public bool HasNoDrivers => !IsLoading && FilteredDrivers.Count == 0;
        public bool HasNoAuditLogs => !IsLoading && FilteredAuditLogs.Count == 0;
        public int DriversCount => _allDrivers.Count;
        public int ActiveDriversCount => _allDrivers.Count(d => d.IsActive);
        public int EnabledPermissionsCount => _toggleLookup.Values.Count(t => t.IsEnabled);
        public int TotalPermissionsCount => _toggleLookup.Count;

        public string CurrentPresetLabel => DriverPermissionKeys.FormatPresetLabel(CurrentPreset);
        public bool IsPresetFieldDelivery => string.Equals(CurrentPreset, "field_delivery", StringComparison.OrdinalIgnoreCase);
        public bool IsPresetCounterSeller => string.Equals(CurrentPreset, "counter_seller", StringComparison.OrdinalIgnoreCase);
        public bool IsPresetDelegatedManager => string.Equals(CurrentPreset, "delegated_manager", StringComparison.OrdinalIgnoreCase);
        public bool IsPresetStandard => string.Equals(CurrentPreset, "standard_driver", StringComparison.OrdinalIgnoreCase);
        public bool IsPresetCustom => string.Equals(CurrentPreset, "custom", StringComparison.OrdinalIgnoreCase);

        public DriverPermissionsViewModel(IDriverPermissionService permissionService, SupabaseService supabaseService)
        {
            _permissionService = permissionService;
            _supabaseService = supabaseService;
            BuildPermissionGroups();
            _ = LoadWorkspaceAsync();
        }

        public void Dispose()
        {
            var cts = _loadCts;
            _loadCts = null;
            if (cts != null)
            {
                try { cts.Cancel(); } catch (ObjectDisposedException) { }
                cts.Dispose();
            }
        }

        private void BuildPermissionGroups()
        {
            PermissionGroups.Clear();
            _toggleLookup.Clear();

            void AddGroup(string title, string icon, string accent, params (string Key, string Label, string Desc, bool Sensitive)[] items)
            {
                var grp = new PermissionCategoryGroupVm { Title = title, Icon = icon, AccentColor = accent };
                foreach (var (key, label, desc, sensitive) in items)
                {
                    var item = new PermissionToggleItemVm(key, label, desc, sensitive, OnAnyToggleChanged);
                    grp.Items.Add(item);
                    _toggleLookup[key] = item;
                }
                PermissionGroups.Add(grp);
            }

            AddGroup("Ventes & Commandes", "🛒", "#4F46E5",
                (DriverPermissionKeys.SalesPos, "Point de vente (POS)", "Créer et encaisser des ventes directes clients", false),
                (DriverPermissionKeys.SalesCustomDiscount, "Remises & Prix personnalisés", "Modifier le prix unitaire ou accorder des remises", true),
                (DriverPermissionKeys.SalesDevis, "Factures Proforma (Devis)", "Créer, modifier, supprimer et convertir ses devis", false),
                (DriverPermissionKeys.SalesViewAdminDevis, "Voir devis Administration", "Consulter les proformas créés par l'administration", false),
                (DriverPermissionKeys.SalesCancelOwn, "Annuler ses ventes du jour", "Annuler sa propre vente du jour même non absorbée", true),
                (DriverPermissionKeys.OrdersManage, "Commandes clients (Mobile)", "Accepter, expédier et livrer les commandes clients", false)
            );

            AddGroup("Achats & Fournisseurs", "🛍️", "#0284C7",
                (DriverPermissionKeys.PurchasesCreate, "Achats directs", "Enregistrer des achats et entrées en stock", false),
                (DriverPermissionKeys.PurchasesBonCommande, "Bons de Commande", "Créer, modifier et convertir ses bons de commande", false),
                (DriverPermissionKeys.SuppliersManage, "Gérer les fournisseurs", "Ajouter ou modifier des fiches fournisseurs", false)
            );

            AddGroup("Avoirs & Retours", "↩️", "#D97706",
                (DriverPermissionKeys.ReturnsClientAvoir, "Avoirs Clients", "Créer et valider des retours sur ventes clients", true),
                (DriverPermissionKeys.ReturnsSupplierAvoir, "Avoirs Fournisseurs", "Créer et valider des retours sur achats fournisseurs", true)
            );

            AddGroup("Clients & Créances", "💳", "#059669",
                (DriverPermissionKeys.CustomersManage, "Gérer les clients", "Ajouter ou modifier des fiches clients", false),
                (DriverPermissionKeys.DebtsCollectCustomer, "Encaisser créances clients", "Enregistrer des règlements et paiements exclusifs clients", false),
                (DriverPermissionKeys.DebtsPaySupplier, "Payer dettes fournisseurs", "Enregistrer des paiements et PE fournisseurs", true),
                (DriverPermissionKeys.DebtsApplyDiscount, "Remises de règlement", "Accorder un rabais lors du recouvrement ou paiement", true)
            );

            AddGroup("Catalogue & Coûts", "📦", "#7C3AED",
                (DriverPermissionKeys.ProductsViewBuyingPrice, "Voir Prix d'achat & Marges", "Afficher les coûts d'achat dans le catalogue et les achats", true)
            );

            AddGroup("Caisse & Trésorerie", "💼", "#0F172A",
                (DriverPermissionKeys.CashViewBalance, "Voir solde & journal caisse", "Consulter le solde en direct et l'historique de caisse", false),
                (DriverPermissionKeys.CashTransfer, "Transférer la caisse", "Transférer vers la caisse Admin ou clôturer par transfert", false),
                (DriverPermissionKeys.CashManualEntry, "Opérations manuelles de caisse", "Saisir des entrées ou sorties manuelles de caisse", true)
            );
        }

        [RelayCommand]
        public async Task LoadWorkspaceAsync()
        {
            if (!_supabaseService.IsAdmin)
            {
                ErrorMessage = "Accès réservé aux administrateurs.";
                return;
            }

            _loadCts?.Cancel();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;

            var previouslySelectedId = SelectedDriver?.DriverId;
            IsLoading = true;
            ErrorMessage = string.Empty;

            try
            {
                _workspace = await _permissionService.GetAdminWorkspaceAsync(ct);
                _allDrivers.Clear();
                _allDrivers.AddRange(_workspace.Drivers);

                _allAuditLogs.Clear();
                _allAuditLogs.AddRange(_workspace.AuditLogs);

                OnPropertyChanged(nameof(DriversCount));
                OnPropertyChanged(nameof(ActiveDriversCount));

                ApplyDriverFilter(previouslySelectedId);
                ApplyAuditFilter();
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur de chargement des droits vendeurs : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
                OnPropertyChanged(nameof(HasNoDrivers));
                OnPropertyChanged(nameof(HasNoAuditLogs));
            }
        }

        partial void OnSearchQueryChanged(string value)
        {
            ApplyDriverFilter(SelectedDriver?.DriverId);
        }

        partial void OnFilterAuditBySelectedDriverChanged(bool value)
        {
            ApplyAuditFilter();
        }

        partial void OnSelectedDriverChanged(DriverPermissionSummaryDto? value)
        {
            OnPropertyChanged(nameof(HasSelectedDriver));
            StatusMessage = string.Empty;
            ErrorMessage = string.Empty;
            AuditReason = string.Empty;

            if (value == null)
            {
                HasUnsavedChanges = false;
                ApplyAuditFilter();
                return;
            }

            LoadDriverToggles(value.Permissions, value.Preset);
            HasUnsavedChanges = false;
            ApplyAuditFilter();
        }

        partial void OnCurrentPresetChanged(string value)
        {
            OnPropertyChanged(nameof(CurrentPresetLabel));
            OnPropertyChanged(nameof(IsPresetFieldDelivery));
            OnPropertyChanged(nameof(IsPresetCounterSeller));
            OnPropertyChanged(nameof(IsPresetDelegatedManager));
            OnPropertyChanged(nameof(IsPresetStandard));
            OnPropertyChanged(nameof(IsPresetCustom));
        }

        private void ApplyDriverFilter(Guid? preferredDriverId)
        {
            var term = (SearchQuery ?? string.Empty).Trim().ToLowerInvariant();
            var filtered = string.IsNullOrWhiteSpace(term)
                ? _allDrivers
                : _allDrivers.Where(d => d.SearchBlob.Contains(term, StringComparison.Ordinal)).ToList();

            FilteredDrivers.Clear();
            foreach (var drv in filtered)
            {
                FilteredDrivers.Add(drv);
            }

            var target = preferredDriverId.HasValue
                ? FilteredDrivers.FirstOrDefault(d => d.DriverId == preferredDriverId.Value)
                : null;
            SelectedDriver = target ?? FilteredDrivers.FirstOrDefault();
            OnPropertyChanged(nameof(HasNoDrivers));
        }

        private void ApplyAuditFilter()
        {
            FilteredAuditLogs.Clear();
            var source = (FilterAuditBySelectedDriver && SelectedDriver != null)
                ? _allAuditLogs.Where(l => l.DriverId == SelectedDriver.DriverId)
                : _allAuditLogs;

            foreach (var item in source)
            {
                FilteredAuditLogs.Add(item);
            }
            OnPropertyChanged(nameof(HasNoAuditLogs));
        }

        private void LoadDriverToggles(IReadOnlyDictionary<string, bool> map, string preset)
        {
            _suppressToggleCallback = true;
            try
            {
                foreach (var kv in _toggleLookup)
                {
                    bool allowed = map.TryGetValue(kv.Key, out bool val) && val;
                    kv.Value.SetSilent(allowed);
                }
                CurrentPreset = string.IsNullOrWhiteSpace(preset) ? "standard_driver" : preset;
                OnPropertyChanged(nameof(EnabledPermissionsCount));
            }
            finally
            {
                _suppressToggleCallback = false;
            }
        }

        private void OnAnyToggleChanged()
        {
            if (_suppressToggleCallback || SelectedDriver == null) return;

            var snapshot = CaptureCurrentToggleMap();
            CurrentPreset = DetectMatchingPreset(snapshot);
            HasUnsavedChanges = IsDifferentFromSaved(SelectedDriver, snapshot, CurrentPreset);
            OnPropertyChanged(nameof(EnabledPermissionsCount));
        }

        private Dictionary<string, bool> CaptureCurrentToggleMap()
        {
            var dict = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            foreach (var kv in _toggleLookup)
            {
                dict[kv.Key] = kv.Value.IsEnabled;
            }
            return dict;
        }

        private string DetectMatchingPreset(IReadOnlyDictionary<string, bool> snapshot)
        {
            foreach (var presetName in new[] { "standard_driver", "field_delivery", "counter_seller", "delegated_manager" })
            {
                if (_workspace.Presets.TryGetValue(presetName, out var pMap) && MapsEqual(snapshot, pMap))
                {
                    return presetName;
                }
            }
            return "custom";
        }

        private static bool IsDifferentFromSaved(DriverPermissionSummaryDto saved, IReadOnlyDictionary<string, bool> snapshot, string preset)
        {
            if (!string.Equals(saved.Preset, preset, StringComparison.OrdinalIgnoreCase))
                return true;
            return !MapsEqual(saved.Permissions, snapshot);
        }

        private static bool MapsEqual(IReadOnlyDictionary<string, bool> a, IReadOnlyDictionary<string, bool> b)
        {
            foreach (var key in DriverPermissionKeys.AllKeys)
            {
                bool av = a.TryGetValue(key, out var va) && va;
                bool bv = b.TryGetValue(key, out var vb) && vb;
                if (av != bv) return false;
            }
            return true;
        }

        [RelayCommand]
        private void SelectPreset(string presetName)
        {
            if (SelectedDriver == null || string.IsNullOrWhiteSpace(presetName)) return;

            var key = presetName.Trim().ToLowerInvariant();
            if (key == "custom")
            {
                CurrentPreset = "custom";
                HasUnsavedChanges = true;
                return;
            }

            if (!_workspace.Presets.TryGetValue(key, out var presetMap))
            {
                presetMap = DriverPermissionKeys.BuildDefaultDriverPermissions();
            }

            LoadDriverToggles(presetMap, key);
            HasUnsavedChanges = IsDifferentFromSaved(SelectedDriver, CaptureCurrentToggleMap(), CurrentPreset);
        }

        private bool CanMutateSelected() => !IsLoading && !IsSaving && SelectedDriver != null;

        [RelayCommand(CanExecute = nameof(CanMutateSelected))]
        private async Task ResetToDefaultAsync()
        {
            if (SelectedDriver == null) return;
            SelectPreset("standard_driver");
            if (string.IsNullOrWhiteSpace(AuditReason))
            {
                AuditReason = "Réinitialisation au profil Standard (Défaut)";
            }
            await SavePermissionsAsync();
        }

        [RelayCommand(CanExecute = nameof(CanMutateSelected))]
        private async Task SavePermissionsAsync()
        {
            if (SelectedDriver == null || IsSaving) return;

            IsSaving = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            try
            {
                var targetId = SelectedDriver.DriverId;
                var map = CaptureCurrentToggleMap();
                var res = await _permissionService.UpsertDriverPermissionsAsync(
                    targetId,
                    CurrentPreset,
                    map,
                    AuditReason);

                if (!res.Success)
                {
                    ErrorMessage = "La sauvegarde des permissions a échoué.";
                    return;
                }

                StatusMessage = $"Droits de « {SelectedDriver.Name} » enregistrés ({DriverPermissionKeys.FormatPresetLabel(res.Preset)}).";
                AuditReason = string.Empty;
                HasUnsavedChanges = false;
                await LoadWorkspaceAsync();
                SelectedDriver = FilteredDrivers.FirstOrDefault(d => d.DriverId == targetId) ?? SelectedDriver;
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement : {ex.Message}";
            }
            finally
            {
                IsSaving = false;
            }
        }

        [RelayCommand]
        private void SwitchTab(string tab)
        {
            ShowAuditTab = string.Equals(tab, "audit", StringComparison.OrdinalIgnoreCase);
        }
    }
}
