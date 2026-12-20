using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using ClosedXML.Excel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public sealed partial class EditableExpenseCategoryRow : ObservableObject
    {
        public Guid Id { get; init; }
        [ObservableProperty] private string _name = string.Empty;
        [ObservableProperty] private bool _isActive = true;
        public string StatusText => IsActive ? "Active" : "Inactive";
        public string StatusBg => IsActive ? "#ECFDF5" : "#F1F5F9";
        public string StatusFg => IsActive ? "#047857" : "#64748B";
        public string ToggleLabel => IsActive ? "Désactiver" : "Réactiver";

        partial void OnIsActiveChanged(bool value)
        {
            OnPropertyChanged(nameof(StatusText));
            OnPropertyChanged(nameof(StatusBg));
            OnPropertyChanged(nameof(StatusFg));
            OnPropertyChanged(nameof(ToggleLabel));
        }
    }

    public partial class ExpensesViewModel : ObservableObject, IDisposable
    {
        private readonly IExpenseService _expenseService;
        private readonly IPdfGenerationService _pdfGenerationService;

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private CancellationTokenSource? _bannerCts;
        private bool _suppressFilterReload;
        private bool _initialized;

        public ExpensesViewModel(
            IExpenseService expenseService,
            IPdfGenerationService pdfGenerationService)
        {
            _expenseService = expenseService;
            _pdfGenerationService = pdfGenerationService;

            FilterCategories.Add(new ExpenseCategory { Id = null, Name = "Toutes les catégories" });
            _selectedFilterCategory = FilterCategories[0];

            FilterRegisters.Add(new ExpenseRegisterOptionDto { Id = null, ShortLabel = "Toutes les caisses" });
            _selectedFilterRegister = FilterRegisters[0];
        }

        public async Task InitializeAsync()
        {
            if (_initialized) return;
            _initialized = true;
            await LoadAsync(resetPage: true);
        }

        [ObservableProperty] private ExpenseWorkspaceSummaryDto _summary = new();
        [ObservableProperty] private ObservableCollection<ExpenseWorkspaceItemDto> _expenses = new();
        [ObservableProperty] private ObservableCollection<ExpenseCategoryBreakdownDto> _categoryBreakdown = new();

        public ObservableCollection<ExpenseCategory> FilterCategories { get; } = new();
        public ObservableCollection<ExpenseCategory> ActiveFormCategories { get; } = new();
        public ObservableCollection<ExpenseRegisterOptionDto> FilterRegisters { get; } = new();
        public ObservableCollection<ExpenseRegisterOptionDto> OpenRegisters { get; } = new();
        public ObservableCollection<EditableExpenseCategoryRow> ManageCategoriesList { get; } = new();

        // Filters
        [ObservableProperty] private string _activePreset = "Tout";
        [ObservableProperty] private DateTime? _filterStartDate;
        [ObservableProperty] private DateTime? _filterEndDate;
        [ObservableProperty] private ExpenseCategory? _selectedFilterCategory;
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedFilterRegister;
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private bool _includeReversed;

        // Pagination
        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 50;
        [ObservableProperty] private int _totalCount;

        // Loading & feedback
        [ObservableProperty] private bool _isBusy;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string? _errorMessage;
        [ObservableProperty] private string? _infoMessage;

        // Add/Edit Expense Modal
        [ObservableProperty] private bool _isFormVisible;
        [ObservableProperty] private string _formTitle = "Nouvelle Dépense";
        [ObservableProperty] private Guid? _editingExpenseId;
        [ObservableProperty] private Guid? _editingOriginalRegisterId;
        [ObservableProperty] private decimal _editingOriginalAmount;
        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedFormRegister;
        [ObservableProperty] private ExpenseCategory? _selectedFormCategory;
        [ObservableProperty] private DateTime _formExpenseDate = DateTime.Today;
        [ObservableProperty] private string _amountInputText = string.Empty;
        [ObservableProperty] private string _currentExpenseTitle = string.Empty;
        [ObservableProperty] private string? _formErrorMessage;
        [ObservableProperty] private bool _isInlineQuickCategoryVisible;
        [ObservableProperty] private string _inlineQuickCategoryName = string.Empty;

        // Category Manager Modal
        [ObservableProperty] private bool _isCategoryManagerVisible;
        [ObservableProperty] private string _newManagerCategoryName = string.Empty;
        [ObservableProperty] private string? _categoryManagerError;

        // Reversal Confirmation Modal
        [ObservableProperty] private bool _isReversalDialogVisible;
        [ObservableProperty] private ExpenseWorkspaceItemDto? _reversalTarget;
        [ObservableProperty] private string _reversalReason = string.Empty;

        public bool HasSearchText => !string.IsNullOrWhiteSpace(SearchQuery);
        public bool IsEmptyState => !IsBusy && Expenses.Count == 0;
        public int TotalPages => Math.Max(1, (int)Math.Ceiling(TotalCount / (double)Math.Max(PageSize, 1)));
        public bool HasPagination => TotalCount > PageSize;
        public bool CanGoPrevPage => CurrentPage > 1;
        public bool CanGoNextPage => CurrentPage < TotalPages;

        public string PageInfoText => TotalCount == 0
            ? "0 dépense"
            : HasPagination
                ? $"{((CurrentPage - 1) * PageSize) + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} (Page {CurrentPage} / {TotalPages})"
                : $"{TotalCount} dépense(s)";

        public bool IsPresetAll => ActivePreset == "Tout";
        public bool IsPresetToday => ActivePreset == "Aujourd'hui";
        public bool IsPreset7Days => ActivePreset == "7J";
        public bool IsPresetThisMonth => ActivePreset == "Ce Mois";
        public bool IsPresetLastMonth => ActivePreset == "Mois Dernier";

        public string MonthComparisonText
        {
            get
            {
                if (Summary.PrevMonthTotal <= 0m)
                    return $"Mois préc. : {Summary.PrevMonthTotal:N2} DA";
                var pct = Math.Round(((Summary.CurrentMonthTotal - Summary.PrevMonthTotal) / Summary.PrevMonthTotal) * 100m, 1);
                string sign = pct >= 0 ? "+" : "";
                return $"Mois préc. : {Summary.PrevMonthTotal:N2} DA ({sign}{pct:N1} %)";
            }
        }

        public string TopCategorySubText => Summary.TopCategoryAmount > 0
            ? $"{Summary.TopCategoryAmount:N2} DA ({Summary.TopCategorySharePct:N1} % du total)"
            : "Aucune donnée sur la période";

        public string FormProjectedBalanceText
        {
            get
            {
                if (SelectedFormRegister == null || !SelectedFormRegister.Id.HasValue)
                    return "Aucune caisse ouverte sélectionnée";

                decimal available = SelectedFormRegister.CurrentBalance;
                if (EditingExpenseId.HasValue && EditingOriginalRegisterId == SelectedFormRegister.Id)
                    available += EditingOriginalAmount;

                if (TryParseAmount(AmountInputText, out decimal amt) && amt > 0)
                {
                    decimal after = available - amt;
                    return after < 0
                        ? $"Solde insuffisant : manquant {Math.Abs(after):N2} DA (Disponible : {available:N2} DA)"
                        : $"Solde estimé après dépense : {after:N2} DA (Disponible : {available:N2} DA)";
                }

                return $"Solde disponible : {available:N2} DA";
            }
        }

        public bool IsProjectedBalanceInsufficient
        {
            get
            {
                if (SelectedFormRegister == null || !SelectedFormRegister.Id.HasValue)
                    return true;

                decimal available = SelectedFormRegister.CurrentBalance;
                if (EditingExpenseId.HasValue && EditingOriginalRegisterId == SelectedFormRegister.Id)
                    available += EditingOriginalAmount;

                return TryParseAmount(AmountInputText, out decimal amt) && amt > available;
            }
        }

        public string ReversalImpactWarning => ReversalTarget == null
            ? string.Empty
            : ReversalTarget.RegisterClosed
                ? $"La caisse d'origine ({ReversalTarget.RegisterLabel}) est clôturée. La contre-passation (+{ReversalTarget.Amount:N2} DA) sera créditée sur la Caisse Admin ouverte."
                : $"Une écriture de contre-passation (+{ReversalTarget.Amount:N2} DA) sera ajoutée dans « {ReversalTarget.RegisterLabel} » sans supprimer l'historique.";

        partial void OnActivePresetChanged(string value)
        {
            OnPropertyChanged(nameof(IsPresetAll));
            OnPropertyChanged(nameof(IsPresetToday));
            OnPropertyChanged(nameof(IsPreset7Days));
            OnPropertyChanged(nameof(IsPresetThisMonth));
            OnPropertyChanged(nameof(IsPresetLastMonth));
        }

        partial void OnFilterStartDateChanged(DateTime? value)
        {
            if (_suppressFilterReload) return;
            ActivePreset = (FilterStartDate == null && FilterEndDate == null) ? "Tout" : "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        partial void OnFilterEndDateChanged(DateTime? value)
        {
            if (_suppressFilterReload) return;
            ActivePreset = (FilterStartDate == null && FilterEndDate == null) ? "Tout" : "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedFilterCategoryChanged(ExpenseCategory? value)
        {
            if (_suppressFilterReload) return;
            _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedFilterRegisterChanged(ExpenseRegisterOptionDto? value)
        {
            if (_suppressFilterReload) return;
            _ = LoadAsync(resetPage: true);
        }

        partial void OnIncludeReversedChanged(bool value)
        {
            if (_suppressFilterReload) return;
            _ = LoadAsync(resetPage: true);
        }

        partial void OnSearchQueryChanged(string value)
        {
            OnPropertyChanged(nameof(HasSearchText));
            if (_suppressFilterReload) return;

            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            var cts = new CancellationTokenSource();
            _searchDebounceCts = cts;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(300, cts.Token);
                    await Application.Current.Dispatcher.InvokeAsync(async () =>
                    {
                        if (!cts.IsCancellationRequested)
                            await LoadAsync(resetPage: true);
                    });
                }
                catch (OperationCanceledException) { }
            });
        }

        partial void OnSelectedFormRegisterChanged(ExpenseRegisterOptionDto? value)
        {
            OnPropertyChanged(nameof(FormProjectedBalanceText));
            OnPropertyChanged(nameof(IsProjectedBalanceInsufficient));
        }

        partial void OnAmountInputTextChanged(string value)
        {
            OnPropertyChanged(nameof(FormProjectedBalanceText));
            OnPropertyChanged(nameof(IsProjectedBalanceInsufficient));
        }

        [RelayCommand]
        private void SetDatePreset(string? preset)
        {
            var chosen = string.IsNullOrWhiteSpace(preset) ? "Tout" : preset;
            var today = DateTime.Today;

            _suppressFilterReload = true;
            try
            {
                ActivePreset = chosen;
                switch (chosen)
                {
                    case "Aujourd'hui":
                        FilterStartDate = today;
                        FilterEndDate = today;
                        break;
                    case "7J":
                        FilterStartDate = today.AddDays(-6);
                        FilterEndDate = today;
                        break;
                    case "Ce Mois":
                        FilterStartDate = new DateTime(today.Year, today.Month, 1);
                        FilterEndDate = today;
                        break;
                    case "Mois Dernier":
                        var firstLast = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
                        FilterStartDate = firstLast;
                        FilterEndDate = firstLast.AddMonths(1).AddDays(-1);
                        break;
                    default:
                        FilterStartDate = null;
                        FilterEndDate = null;
                        break;
                }
            }
            finally
            {
                _suppressFilterReload = false;
            }

            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private void ClearSearch() => SearchQuery = string.Empty;

        [RelayCommand]
        private void ResetFilters()
        {
            _suppressFilterReload = true;
            try
            {
                ActivePreset = "Tout";
                FilterStartDate = null;
                FilterEndDate = null;
                SelectedFilterCategory = FilterCategories.FirstOrDefault();
                SelectedFilterRegister = FilterRegisters.FirstOrDefault();
                SearchQuery = string.Empty;
                IncludeReversed = false;
            }
            finally
            {
                _suppressFilterReload = false;
            }

            OnPropertyChanged(nameof(HasSearchText));
            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private async Task RefreshAsync() => await LoadAsync(resetPage: false);

        [RelayCommand]
        private void PrevPage()
        {
            if (CurrentPage <= 1) return;
            CurrentPage--;
            _ = LoadAsync(resetPage: false);
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage >= TotalPages) return;
            CurrentPage++;
            _ = LoadAsync(resetPage: false);
        }

        public async Task LoadAsync(bool resetPage = false)
        {
            if (resetPage) CurrentPage = 1;

            _loadCts?.Cancel();
            _loadCts?.Dispose();
            var cts = new CancellationTokenSource();
            _loadCts = cts;

            IsBusy = true;
            ErrorMessage = null;
            OnPropertyChanged(nameof(IsEmptyState));

            try
            {
                Guid? catId = Guid.TryParse(SelectedFilterCategory?.Id, out var cid) ? cid : null;
                Guid? regId = SelectedFilterRegister?.Id;

                var ws = await _expenseService.GetExpensesWorkspaceAsync(
                    startDate: FilterStartDate,
                    endDate: FilterEndDate,
                    categoryId: catId,
                    registerId: regId,
                    search: SearchQuery,
                    includeReversed: IncludeReversed,
                    page: CurrentPage,
                    pageSize: PageSize,
                    cancellationToken: cts.Token);

                if (cts.IsCancellationRequested) return;

                Summary = ws.Summary;
                TotalCount = ws.TotalCount;
                Expenses = new ObservableCollection<ExpenseWorkspaceItemDto>(ws.Items);
                CategoryBreakdown = new ObservableCollection<ExpenseCategoryBreakdownDto>(ws.CategoryBreakdown);

                SyncLookups(ws);

                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(HasPagination));
                OnPropertyChanged(nameof(CanGoPrevPage));
                OnPropertyChanged(nameof(CanGoNextPage));
                OnPropertyChanged(nameof(PageInfoText));
                OnPropertyChanged(nameof(MonthComparisonText));
                OnPropertyChanged(nameof(TopCategorySubText));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                    ErrorMessage = $"Erreur de chargement des dépenses : {ex.Message}";
            }
            finally
            {
                if (!cts.IsCancellationRequested)
                {
                    IsBusy = false;
                    OnPropertyChanged(nameof(IsEmptyState));
                }
            }
        }

        private void SyncLookups(ExpensesWorkspaceResult ws)
        {
            _suppressFilterReload = true;
            try
            {
                var prevCatId = SelectedFilterCategory?.Id;
                FilterCategories.Clear();
                FilterCategories.Add(new ExpenseCategory { Id = null, Name = "Toutes les catégories" });

                ActiveFormCategories.Clear();
                ManageCategoriesList.Clear();

                foreach (var c in ws.Categories)
                {
                    if (c.IsActive == true)
                    {
                        FilterCategories.Add(c);
                        ActiveFormCategories.Add(c);
                    }

                    if (Guid.TryParse(c.Id, out var cid))
                    {
                        ManageCategoriesList.Add(new EditableExpenseCategoryRow
                        {
                            Id = cid,
                            Name = c.Name ?? string.Empty,
                            IsActive = c.IsActive ?? true
                        });
                    }
                }

                SelectedFilterCategory = FilterCategories.FirstOrDefault(c => c.Id == prevCatId)
                                         ?? FilterCategories.FirstOrDefault();

                var prevRegId = SelectedFilterRegister?.Id;
                FilterRegisters.Clear();
                FilterRegisters.Add(new ExpenseRegisterOptionDto { Id = null, ShortLabel = "Toutes les caisses" });
                foreach (var r in ws.AllRegisters)
                    FilterRegisters.Add(r);

                SelectedFilterRegister = FilterRegisters.FirstOrDefault(r => r.Id == prevRegId)
                                         ?? FilterRegisters.FirstOrDefault();

                OpenRegisters.Clear();
                foreach (var r in ws.OpenRegisters)
                    OpenRegisters.Add(r);
            }
            finally
            {
                _suppressFilterReload = false;
            }
        }

        // =====================================================================
        // Add / Edit Expense Modal
        // =====================================================================

        [RelayCommand]
        private void OpenCreateForm()
        {
            EditingExpenseId = null;
            EditingOriginalRegisterId = null;
            EditingOriginalAmount = 0m;
            FormTitle = "Nouvelle Dépense";
            FormErrorMessage = null;
            IsInlineQuickCategoryVisible = false;
            InlineQuickCategoryName = string.Empty;

            FormExpenseDate = DateTime.Today;
            AmountInputText = string.Empty;
            CurrentExpenseTitle = string.Empty;
            SelectedFormCategory = ActiveFormCategories.FirstOrDefault();
            SelectedFormRegister = OpenRegisters.FirstOrDefault();

            OnPropertyChanged(nameof(FormProjectedBalanceText));
            OnPropertyChanged(nameof(IsProjectedBalanceInsufficient));
            IsFormVisible = true;
        }

        [RelayCommand]
        private void OpenEditForm(ExpenseWorkspaceItemDto? expense)
        {
            if (expense == null || !expense.CanEdit) return;

            EditingExpenseId = expense.Id;
            EditingOriginalRegisterId = expense.RegisterId;
            EditingOriginalAmount = expense.Amount;
            FormTitle = "Modifier la Dépense";
            FormErrorMessage = null;
            IsInlineQuickCategoryVisible = false;
            InlineQuickCategoryName = string.Empty;

            FormExpenseDate = expense.LocalTimestamp.Date;
            AmountInputText = expense.Amount.ToString("0.##", CultureInfo.CurrentCulture);
            CurrentExpenseTitle = expense.Title ?? string.Empty;

            SelectedFormCategory = ActiveFormCategories.FirstOrDefault(c =>
                string.Equals(c.Id, expense.ExpenseCategoryId?.ToString(), StringComparison.OrdinalIgnoreCase))
                ?? ActiveFormCategories.FirstOrDefault();

            SelectedFormRegister = OpenRegisters.FirstOrDefault(r => r.Id == expense.RegisterId)
                                   ?? OpenRegisters.FirstOrDefault();

            OnPropertyChanged(nameof(FormProjectedBalanceText));
            OnPropertyChanged(nameof(IsProjectedBalanceInsufficient));
            IsFormVisible = true;
        }

        [RelayCommand]
        private void CancelForm()
        {
            IsFormVisible = false;
            IsInlineQuickCategoryVisible = false;
            FormErrorMessage = null;
        }

        [RelayCommand]
        private void ToggleInlineQuickCategory()
        {
            IsInlineQuickCategoryVisible = !IsInlineQuickCategoryVisible;
            InlineQuickCategoryName = string.Empty;
        }

        [RelayCommand]
        private async Task SaveInlineQuickCategoryAsync()
        {
            var name = InlineQuickCategoryName?.Trim() ?? string.Empty;
            if (string.IsNullOrWhiteSpace(name))
            {
                FormErrorMessage = "Saisissez un nom de catégorie.";
                return;
            }

            IsBusy = true;
            FormErrorMessage = null;
            try
            {
                var created = await _expenseService.CreateCategoryAsync(name);
                IsInlineQuickCategoryVisible = false;
                InlineQuickCategoryName = string.Empty;

                await LoadAsync(resetPage: false);
                SelectedFormCategory = ActiveFormCategories.FirstOrDefault(c =>
                    string.Equals(c.Id, created.Id, StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(c.Name, created.Name, StringComparison.OrdinalIgnoreCase))
                    ?? SelectedFormCategory;
            }
            catch (Exception ex)
            {
                FormErrorMessage = $"Catégorie : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task SaveExpenseAsync()
        {
            FormErrorMessage = null;

            if (SelectedFormRegister == null || !SelectedFormRegister.Id.HasValue)
            {
                FormErrorMessage = "Aucune caisse ouverte disponible. Ouvrez d'abord une caisse.";
                return;
            }

            if (SelectedFormCategory == null || string.IsNullOrWhiteSpace(SelectedFormCategory.Id))
            {
                FormErrorMessage = "Veuillez sélectionner une catégorie.";
                return;
            }

            if (!TryParseAmount(AmountInputText, out decimal amount) || amount <= 0)
            {
                FormErrorMessage = "Veuillez saisir un montant valide strictement supérieur à zéro.";
                return;
            }

            if (IsProjectedBalanceInsufficient)
            {
                FormErrorMessage = FormProjectedBalanceText;
                return;
            }

            var title = string.IsNullOrWhiteSpace(CurrentExpenseTitle)
                ? $"Dépense - {SelectedFormCategory.Name}"
                : CurrentExpenseTitle.Trim();

            DateTime expenseTimestampUtc = FormExpenseDate.Date == DateTime.Today
                ? DateTime.UtcNow
                : DateTime.SpecifyKind(FormExpenseDate.Date.AddHours(12), DateTimeKind.Local).ToUniversalTime();

            IsBusy = true;
            try
            {
                if (EditingExpenseId.HasValue)
                {
                    Guid? catGuid = Guid.TryParse(SelectedFormCategory.Id, out var cid) ? cid : null;
                    await _expenseService.UpdateExpenseAsync(
                        EditingExpenseId.Value,
                        amount,
                        title,
                        catGuid,
                        SelectedFormRegister.Id.Value,
                        expenseTimestampUtc);

                    ShowInfoBanner("Dépense modifiée et caisse recalculée avec succès.");
                }
                else
                {
                    await _expenseService.LogExpenseAsync(
                        amount,
                        title,
                        SelectedFormCategory.Id,
                        "expense",
                        SelectedFormRegister.Id.Value,
                        expenseTimestampUtc);

                    ShowInfoBanner("Dépense enregistrée et déduite de la caisse.");
                }

                IsFormVisible = false;
                await LoadAsync(resetPage: !EditingExpenseId.HasValue);
            }
            catch (Exception ex)
            {
                FormErrorMessage = $"Erreur : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        // =====================================================================
        // Immutable Reversal Modal (Replaces Physical DELETE)
        // =====================================================================

        [RelayCommand]
        private void OpenReversalDialog(ExpenseWorkspaceItemDto? expense)
        {
            if (expense == null || expense.IsReversed) return;
            ReversalTarget = expense;
            ReversalReason = string.Empty;
            OnPropertyChanged(nameof(ReversalImpactWarning));
            IsReversalDialogVisible = true;
        }

        [RelayCommand]
        private void CloseReversalDialog()
        {
            IsReversalDialogVisible = false;
            ReversalTarget = null;
            ReversalReason = string.Empty;
        }

        [RelayCommand]
        private async Task ConfirmReversalAsync()
        {
            if (ReversalTarget == null) return;

            IsBusy = true;
            ErrorMessage = null;
            try
            {
                var target = ReversalTarget;
                var reason = ReversalReason;
                IsReversalDialogVisible = false;
                ReversalTarget = null;
                ReversalReason = string.Empty;

                var (_, msg) = await _expenseService.CancelExpenseReversalAsync(target.Id, reason);
                ShowInfoBanner(msg);
                await LoadAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la contre-passation : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        // =====================================================================
        // Category Manager Modal
        // =====================================================================

        [RelayCommand]
        private void OpenCategoryManager()
        {
            CategoryManagerError = null;
            NewManagerCategoryName = string.Empty;
            IsCategoryManagerVisible = true;
        }

        [RelayCommand]
        private void CloseCategoryManager()
        {
            IsCategoryManagerVisible = false;
            CategoryManagerError = null;
        }

        [RelayCommand]
        private async Task AddManagerCategoryAsync()
        {
            var name = NewManagerCategoryName?.Trim() ?? string.Empty;
            if (string.IsNullOrWhiteSpace(name))
            {
                CategoryManagerError = "Veuillez saisir le nom de la nouvelle catégorie.";
                return;
            }

            IsBusy = true;
            CategoryManagerError = null;
            try
            {
                await _expenseService.CreateCategoryAsync(name);
                NewManagerCategoryName = string.Empty;
                ShowInfoBanner($"Catégorie « {name} » ajoutée.");
                await LoadAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                CategoryManagerError = ex.Message;
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task SaveManagerCategoryRowAsync(EditableExpenseCategoryRow? row)
        {
            if (row == null) return;
            IsBusy = true;
            CategoryManagerError = null;
            try
            {
                await _expenseService.UpdateCategoryAsync(row.Id, row.Name, row.IsActive);
                ShowInfoBanner($"Catégorie « {row.Name} » mise à jour.");
                await LoadAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                CategoryManagerError = ex.Message;
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task ToggleManagerCategoryActiveAsync(EditableExpenseCategoryRow? row)
        {
            if (row == null) return;
            IsBusy = true;
            CategoryManagerError = null;
            try
            {
                bool nextState = !row.IsActive;
                await _expenseService.UpdateCategoryAsync(row.Id, row.Name, nextState);
                ShowInfoBanner($"Catégorie « {row.Name} » {(nextState ? "réactivée" : "désactivée")}.");
                await LoadAsync(resetPage: false);
            }
            catch (Exception ex)
            {
                CategoryManagerError = ex.Message;
            }
            finally
            {
                IsBusy = false;
            }
        }

        // =====================================================================
        // Excel (.xlsx) & PDF Exports
        // =====================================================================

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            var dlg = new SaveFileDialog
            {
                Title = "Exporter le Journal des Dépenses (.xlsx)",
                Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                FileName = $"Depenses_{DateTime.Now:yyyyMMdd_HHmm}.xlsx"
            };
            if (dlg.ShowDialog() != true) return;

            IsExporting = true;
            ErrorMessage = null;
            try
            {
                var fullReport = await FetchCompleteFilteredWorkspaceAsync();
                string catLabel = SelectedFilterCategory?.Name ?? "Toutes";
                string regLabel = SelectedFilterRegister?.ShortLabel ?? "Toutes";

                await Task.Run(() => BuildExpensesWorkbook(dlg.FileName, fullReport, FilterStartDate, FilterEndDate, catLabel, regLabel));
                ShowInfoBanner($"Export Excel enregistré : {Path.GetFileName(dlg.FileName)}");
                MessageBox.Show($"Journal des dépenses exporté avec succès !\n\n{dlg.FileName}", "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export Excel : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        [RelayCommand]
        private async Task ExportPdfAsync()
        {
            IsExporting = true;
            ErrorMessage = null;
            try
            {
                var fullReport = await FetchCompleteFilteredWorkspaceAsync();
                string catLabel = SelectedFilterCategory?.Name ?? "Toutes";
                string regLabel = SelectedFilterRegister?.ShortLabel ?? "Toutes";

                var path = await _pdfGenerationService.GenerateExpensesReportPdfAsync(
                    fullReport, FilterStartDate, FilterEndDate, catLabel, regLabel);

                ShowInfoBanner($"Rapport PDF généré : {Path.GetFileName(path)}");
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de la génération PDF : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        private async Task<ExpensesWorkspaceResult> FetchCompleteFilteredWorkspaceAsync()
        {
            if (TotalCount <= Expenses.Count && Expenses.Count > 0)
            {
                return new ExpensesWorkspaceResult
                {
                    Summary = Summary,
                    TotalCount = TotalCount,
                    CategoryBreakdown = CategoryBreakdown.ToList(),
                    Items = Expenses.ToList()
                };
            }

            Guid? catId = Guid.TryParse(SelectedFilterCategory?.Id, out var cid) ? cid : null;
            Guid? regId = SelectedFilterRegister?.Id;

            return await _expenseService.GetExpensesWorkspaceAsync(
                startDate: FilterStartDate,
                endDate: FilterEndDate,
                categoryId: catId,
                registerId: regId,
                search: SearchQuery,
                includeReversed: IncludeReversed,
                page: 1,
                pageSize: 5000);
        }

        private static void BuildExpensesWorkbook(
            string filePath,
            ExpensesWorkspaceResult report,
            DateTime? startDate,
            DateTime? endDate,
            string categoryFilter,
            string registerFilter)
        {
            using var workbook = new XLWorkbook();

            // Sheet 1: Detail_Depenses
            var ws1 = workbook.Worksheets.Add("Detail_Depenses");
            ws1.Cell(1, 1).Value = "JOURNAL DES DÉPENSES D'EXPLOITATION";
            ws1.Cell(1, 1).Style.Font.Bold = true;
            ws1.Cell(1, 1).Style.Font.FontSize = 13;
            ws1.Cell(1, 1).Style.Font.FontColor = XLColor.FromHtml("#1E3A8A");

            string periodText = (startDate.HasValue || endDate.HasValue)
                ? $"Période : {(startDate?.ToString("dd/MM/yyyy") ?? "Origine")} -> {(endDate?.ToString("dd/MM/yyyy") ?? "Aujourd'hui")}"
                : "Période : Historique complet";

            ws1.Cell(2, 1).Value = $"{periodText}  |  Catégorie : {categoryFilter}  |  Caisse : {registerFilter}";
            ws1.Cell(2, 1).Style.Font.FontColor = XLColor.FromHtml("#475569");

            var headers1 = new[]
            {
                "Date & Heure", "Catégorie", "Caisse Source", "Opérateur",
                "Description / Motif", "Montant (DA)", "Statut", "Détail Contre-passation"
            };
            const int headerRow = 4;
            for (int c = 0; c < headers1.Length; c++)
            {
                var cell = ws1.Cell(headerRow, c + 1);
                cell.Value = headers1[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Center;
            }

            int r = headerRow + 1;
            decimal activeSum = 0m;
            foreach (var item in report.Items)
            {
                ws1.Cell(r, 1).Value = item.LocalTimestamp;
                ws1.Cell(r, 1).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                ws1.Cell(r, 2).Value = item.ExpenseCategoryName;
                ws1.Cell(r, 3).Value = item.RegisterLabel;
                ws1.Cell(r, 4).Value = item.DriverName;
                ws1.Cell(r, 5).Value = item.Title;
                ws1.Cell(r, 6).Value = item.Amount;
                ws1.Cell(r, 6).Style.NumberFormat.Format = "#,##0.00";
                ws1.Cell(r, 7).Value = item.StatusLabel;
                ws1.Cell(r, 8).Value = item.ReversalTitle ?? "";

                if (item.IsReversed)
                    ws1.Row(r).Style.Font.FontColor = XLColor.FromHtml("#94A3B8");
                else
                    activeSum += item.Amount;

                r++;
            }

            ws1.Cell(r, 1).Value = $"TOTAL DÉPENSES ACTIVES ({report.Summary.ExpenseCount} opération(s))";
            ws1.Cell(r, 6).Value = activeSum;
            ws1.Cell(r, 6).Style.NumberFormat.Format = "#,##0.00";
            ws1.Range(r, 1, r, headers1.Length).Style.Font.Bold = true;
            ws1.Range(r, 1, r, headers1.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            ws1.Columns().AdjustToContents();

            // Sheet 2: Synthese_Par_Categorie
            var ws2 = workbook.Worksheets.Add("Synthese_Par_Categorie");
            var headers2 = new[] { "Catégorie", "Nb Opérations", "Montant Total (DA)", "Part (%)" };
            for (int c = 0; c < headers2.Length; c++)
            {
                var cell = ws2.Cell(1, c + 1);
                cell.Value = headers2[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#0F766E");
                cell.Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Center;
            }

            int r2 = 2;
            foreach (var b in report.CategoryBreakdown)
            {
                ws2.Cell(r2, 1).Value = b.CategoryName;
                ws2.Cell(r2, 2).Value = b.ExpenseCount;
                ws2.Cell(r2, 3).Value = b.TotalAmount;
                ws2.Cell(r2, 3).Style.NumberFormat.Format = "#,##0.00";
                ws2.Cell(r2, 4).Value = b.SharePct / 100m;
                ws2.Cell(r2, 4).Style.NumberFormat.Format = "0.0%";
                r2++;
            }

            ws2.Cell(r2, 1).Value = "TOTAL GÉNÉRAL";
            ws2.Cell(r2, 2).Value = report.Summary.ExpenseCount;
            ws2.Cell(r2, 3).Value = report.Summary.TotalAmount;
            ws2.Cell(r2, 3).Style.NumberFormat.Format = "#,##0.00";
            ws2.Cell(r2, 4).Value = report.Summary.TotalAmount > 0 ? 1m : 0m;
            ws2.Cell(r2, 4).Style.NumberFormat.Format = "0.0%";
            ws2.Range(r2, 1, r2, headers2.Length).Style.Font.Bold = true;
            ws2.Range(r2, 1, r2, headers2.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            ws2.Columns().AdjustToContents();

            workbook.SaveAs(filePath);
        }

        private static bool TryParseAmount(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;

            var cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                             .Replace(" ", "")
                             .Replace("\u00A0", "")
                             .Replace(",", ".")
                             .Trim();

            if (decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out var parsed))
            {
                value = Math.Round(parsed, 2);
                return true;
            }
            return false;
        }

        private void ShowInfoBanner(string message)
        {
            _bannerCts?.Cancel();
            _bannerCts?.Dispose();
            var cts = new CancellationTokenSource();
            _bannerCts = cts;

            InfoMessage = message;
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(4500, cts.Token);
                    var dispatcher = Application.Current?.Dispatcher;
                    if (dispatcher != null)
                    {
                        await dispatcher.InvokeAsync(() =>
                        {
                            if (!cts.IsCancellationRequested)
                                InfoMessage = null;
                        });
                    }
                }
                catch (OperationCanceledException) { }
            });
        }

        public void Dispose()
        {
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _bannerCts?.Cancel();
            _bannerCts?.Dispose();
        }
    }
}
