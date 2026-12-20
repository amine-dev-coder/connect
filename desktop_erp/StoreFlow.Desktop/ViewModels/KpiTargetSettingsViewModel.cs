using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public sealed record KpiMetricOption(string Code, string DisplayName)
    {
        public override string ToString() => DisplayName;
    }

    public sealed record KpiScopeOption(string? DriverId, string DisplayName)
    {
        public bool IsCompany => string.IsNullOrWhiteSpace(DriverId);
        public override string ToString() => DisplayName;
    }

    public partial class KpiTargetSettingsViewModel : ObservableObject
    {
        private static readonly CultureInfo FrCulture = CultureInfo.GetCultureInfo("fr-FR");

        private static readonly KpiMetricOption[] CompanyMetrics =
        {
            new("Revenue", "Chiffre d'Affaires Net"),
            new("NetProfit", "Bénéfice Net")
        };

        private static readonly KpiMetricOption[] DriverMetrics =
        {
            new("Revenue", "Chiffre d'Affaires Livreur"),
            new("Collections", "Encaissements")
        };

        private readonly IKpiTargetService _kpiTargetService;
        private CancellationTokenSource? _loadCts;
        private int _loadSequence;
        private bool _isInitialized;
        private bool _isUpdatingMath;
        private bool _isSwitchingScope;

        private string? _cachedHistoryScopeKey;
        private List<MonthlyKpiSnapshot> _cachedCompanySnapshots = new();
        private List<DriverMonthlyKpiSnapshot> _cachedDriverSnapshots = new();
        private List<KpiTarget> _cachedAllTargets = new();
        private bool _isUpdatingCascadeMath;

        public KpiTargetSettingsViewModel(IKpiTargetService kpiTargetService)
        {
            _kpiTargetService = kpiTargetService;

            ScopesList = new ObservableCollection<KpiScopeOption>
            {
                new(null, "🏢 Entreprise (Global)")
            };
            _selectedScope = ScopesList[0];

            MetricsList = new ObservableCollection<KpiMetricOption>(CompanyMetrics);
            _selectedMetricOption = MetricsList[0];

            var currentYear = DateTime.Today.Year;
            YearsList = new ObservableCollection<int> { currentYear - 1, currentYear, currentYear + 1, currentYear + 2 };
            _selectedYear = currentYear;

            Targets = new ObservableCollection<KpiTarget>();
            MonthlyTargets = new ObservableCollection<MonthlyTargetItem>();
            CascadeDrivers = new ObservableCollection<DriverAllocationItem>();
            InitializeMonths();
        }

        public ObservableCollection<KpiScopeOption> ScopesList { get; }
        public ObservableCollection<KpiMetricOption> MetricsList { get; }
        public ObservableCollection<int> YearsList { get; }
        public ObservableCollection<DriverAllocationItem> CascadeDrivers { get; }

        [ObservableProperty] private ObservableCollection<KpiTarget> _targets;
        [ObservableProperty] private ObservableCollection<MonthlyTargetItem> _monthlyTargets;

        [ObservableProperty] private KpiScopeOption _selectedScope;
        [ObservableProperty] private KpiMetricOption _selectedMetricOption;
        [ObservableProperty] private int _selectedYear;

        [ObservableProperty] private decimal _annualTarget;
        [ObservableProperty] private decimal _allocatedTotal;
        [ObservableProperty] private decimal _remainingTarget;
        [ObservableProperty] private decimal _annualCurrentActual;
        [ObservableProperty] private decimal _annualHistoricalValue;
        [ObservableProperty] private decimal _growthProjectionPercent = 10m;

        // Team Quota Comparison Pill
        [ObservableProperty] private string _teamAlignmentText = string.Empty;
        [ObservableProperty] private bool _hasTeamAlignment;

        // Inline Exception Creation Form
        [ObservableProperty] private DateTime _newExceptionStartDate = DateTime.Today;
        [ObservableProperty] private DateTime _newExceptionEndDate = DateTime.Today.AddDays(6);
        [ObservableProperty] private decimal _newExceptionTargetValue;

        // UI State & Banners
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private bool _hasErrorMessage;
        [ObservableProperty] private string _errorMessage = string.Empty;
        [ObservableProperty] private bool _hasStatusMessage;
        [ObservableProperty] private string _statusMessage = string.Empty;

        public string SelectedMetric => SelectedMetricOption?.Code ?? "Revenue";
        public string? SelectedDriverId => SelectedScope?.DriverId;
        public bool CanCascadeToDrivers => (SelectedScope?.IsCompany ?? true) && SelectedMetric == "Revenue";

        // Cascade Modal State
        [ObservableProperty] private bool _isCascadeModalOpen;
        [ObservableProperty] private string _cascadeMode = "Equal"; // "Equal", "Historical", "Custom"
        [ObservableProperty] private string _historicalReferenceYear = "Current"; // "Prev", "Current"
        [ObservableProperty] private decimal _historicalMinFloorPercent;
        [ObservableProperty] private decimal _cascadeTeamPoolPercent = 100m;
        [ObservableProperty] private bool _cascadeIncludeExceptions = true;
        [ObservableProperty] private bool _cascadePreserveManual = true;
        [ObservableProperty] private bool _cascadeAutoCollections;
        [ObservableProperty] private decimal _cascadeCollectionsPercent = 100m;
        [ObservableProperty] private decimal _cascadeDistributableTotal;
        [ObservableProperty] private decimal _cascadeCustomPercentSum;
        [ObservableProperty] private int _cascadeCompanyExceptionsCount;
        [ObservableProperty] private bool _isApplyingCascade;
        [ObservableProperty] private bool _hasCascadeError;
        [ObservableProperty] private string _cascadeErrorMessage = string.Empty;
        [ObservableProperty] private string _cascadeInfoNote = string.Empty;

        public bool IsEqualCascadeMode
        {
            get => CascadeMode == "Equal";
            set { if (value) CascadeMode = "Equal"; }
        }

        public bool IsHistoricalCascadeMode
        {
            get => CascadeMode == "Historical";
            set { if (value) CascadeMode = "Historical"; }
        }

        public bool IsCustomCascadeMode
        {
            get => CascadeMode == "Custom";
            set { if (value) CascadeMode = "Custom"; }
        }

        public bool IsNotCustomCascadeMode => CascadeMode != "Custom";
        public bool IsNotApplyingCascade => !IsApplyingCascade;

        public bool UsePrevYearHistory
        {
            get => HistoricalReferenceYear == "Prev";
            set { if (value) HistoricalReferenceYear = "Prev"; }
        }

        public bool UseCurrentYearHistory
        {
            get => HistoricalReferenceYear == "Current";
            set { if (value) HistoricalReferenceYear = "Current"; }
        }

        public bool PreserveManualTargets
        {
            get => CascadePreserveManual;
            set { if (value) CascadePreserveManual = true; }
        }

        public bool ReplaceAllDriverTargets
        {
            get => !CascadePreserveManual;
            set { if (value) CascadePreserveManual = false; }
        }

        public string CascadeCustomSumText =>
            $"Total personnalisé : {CascadeCustomPercentSum.ToString("0.##", FrCulture)} %";

        public string CascadeCustomSumColorHex =>
            Math.Abs(CascadeCustomPercentSum - 100m) <= 0.05m ? "#059669" : "#D97706";

        public bool HasCascadeInfoNote => !string.IsNullOrWhiteSpace(CascadeInfoNote);

        partial void OnCascadeInfoNoteChanged(string value) => OnPropertyChanged(nameof(HasCascadeInfoNote));

        public string AllocationStatusText
        {
            get
            {
                if (AnnualTarget == 0 && AllocatedTotal == 0) return "Non défini";
                if (RemainingTarget == 0) return "Équilibré (100% alloué)";
                return RemainingTarget > 0
                    ? $"Sous-alloué (Reste {RemainingTarget.ToString("N0", FrCulture)} DA)"
                    : $"Sur-alloué (+{Math.Abs(RemainingTarget).ToString("N0", FrCulture)} DA)";
            }
        }

        public string AllocationBadgeBgHex
        {
            get
            {
                if (AnnualTarget == 0 && AllocatedTotal == 0) return "#F1F5F9";
                if (RemainingTarget == 0) return "#DCFCE7";
                return RemainingTarget > 0 ? "#DBEAFE" : "#FEE2E2";
            }
        }

        public string AllocationBadgeFgHex
        {
            get
            {
                if (AnnualTarget == 0 && AllocatedTotal == 0) return "#64748B";
                if (RemainingTarget == 0) return "#166534";
                return RemainingTarget > 0 ? "#1D4ED8" : "#B91C1C";
            }
        }

        public string AnnualAchievementText => AnnualTarget > 0
            ? $"{Math.Round((AnnualCurrentActual / AnnualTarget) * 100m, 1).ToString("0.#", FrCulture)}% atteint"
            : "—";

        public double AnnualProgressValue => AnnualTarget > 0
            ? (double)Math.Min(Math.Max((AnnualCurrentActual / AnnualTarget) * 100m, 0m), 100m)
            : 0;

        partial void OnSelectedScopeChanged(KpiScopeOption value)
        {
            if (!_isInitialized || value == null) return;

            _isSwitchingScope = true;
            try
            {
                var targetMetrics = value.IsCompany ? CompanyMetrics : DriverMetrics;
                var prevCode = SelectedMetricOption?.Code ?? "Revenue";

                MetricsList.Clear();
                foreach (var m in targetMetrics) MetricsList.Add(m);

                SelectedMetricOption = MetricsList.FirstOrDefault(m => m.Code == prevCode) ?? MetricsList[0];
            }
            finally
            {
                _isSwitchingScope = false;
            }

            _ = LoadYearDataAsync(forceRefreshHistory: true);
            OnPropertyChanged(nameof(CanCascadeToDrivers));
        }

        partial void OnSelectedMetricOptionChanged(KpiMetricOption value)
        {
            OnPropertyChanged(nameof(CanCascadeToDrivers));
            if (_isInitialized && !_isSwitchingScope && value != null)
            {
                _ = LoadYearDataAsync(forceRefreshHistory: false);
            }
        }

        partial void OnCascadeModeChanged(string value)
        {
            OnPropertyChanged(nameof(IsEqualCascadeMode));
            OnPropertyChanged(nameof(IsHistoricalCascadeMode));
            OnPropertyChanged(nameof(IsCustomCascadeMode));
            OnPropertyChanged(nameof(IsNotCustomCascadeMode));
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnIsApplyingCascadeChanged(bool value)
        {
            OnPropertyChanged(nameof(IsNotApplyingCascade));
        }

        partial void OnHistoricalReferenceYearChanged(string value)
        {
            OnPropertyChanged(nameof(UsePrevYearHistory));
            OnPropertyChanged(nameof(UseCurrentYearHistory));
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnHistoricalMinFloorPercentChanged(decimal value)
        {
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnCascadeTeamPoolPercentChanged(decimal value)
        {
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnCascadeIncludeExceptionsChanged(bool value)
        {
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnCascadePreserveManualChanged(bool value)
        {
            OnPropertyChanged(nameof(PreserveManualTargets));
            OnPropertyChanged(nameof(ReplaceAllDriverTargets));
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnCascadeAutoCollectionsChanged(bool value)
        {
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnCascadeCollectionsPercentChanged(decimal value)
        {
            if (!_isUpdatingCascadeMath && IsCascadeModalOpen) RecalculateCascadePreview();
        }

        partial void OnSelectedYearChanged(int value)
        {
            if (_isInitialized)
            {
                _ = LoadYearDataAsync(forceRefreshHistory: true);
            }
        }

        partial void OnAnnualTargetChanged(decimal value)
        {
            if (!_isUpdatingMath)
            {
                RecalculateAllocation();
            }
        }

        partial void OnAnnualCurrentActualChanged(decimal value)
        {
            OnPropertyChanged(nameof(AnnualAchievementText));
            OnPropertyChanged(nameof(AnnualProgressValue));
        }

        public async Task EnsureLoadedAsync()
        {
            if (_isInitialized) return;
            _isInitialized = true;
            await LoadDriversListAsync();
            await LoadYearDataAsync(forceRefreshHistory: true);
        }

        private async Task LoadDriversListAsync()
        {
            try
            {
                var drivers = await _kpiTargetService.GetDriversAsync();
                var currentSelection = SelectedScope?.DriverId;

                ScopesList.Clear();
                ScopesList.Add(new KpiScopeOption(null, "🏢 Entreprise (Global)"));
                foreach (var d in drivers)
                {
                    if (!string.IsNullOrWhiteSpace(d.Id))
                    {
                        var label = string.IsNullOrWhiteSpace(d.Name) ? (d.Email ?? "Livreur") : d.Name.Trim();
                        ScopesList.Add(new KpiScopeOption(d.Id, $"🚚 {label}"));
                    }
                }

                SelectedScope = ScopesList.FirstOrDefault(s =>
                    string.Equals(s.DriverId, currentSelection, StringComparison.OrdinalIgnoreCase)) ?? ScopesList[0];
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"LoadDriversListAsync warning: {ex.Message}");
            }
        }

        private void InitializeMonths()
        {
            MonthlyTargets.Clear();
            var monthNames = new[]
            {
                "Janvier", "Février", "Mars", "Avril", "Mai", "Juin",
                "Juillet", "Août", "Septembre", "Octobre", "Novembre", "Décembre"
            };

            for (int i = 0; i < 12; i++)
            {
                var item = new MonthlyTargetItem
                {
                    MonthNumber = i + 1,
                    MonthName = monthNames[i]
                };
                item.PropertyChanged += MonthlyTarget_PropertyChanged;
                MonthlyTargets.Add(item);
            }
        }

        private void MonthlyTarget_PropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName == nameof(MonthlyTargetItem.TargetValue) && !_isUpdatingMath)
            {
                RecalculateAllocation();
            }
        }

        private void RecalculateAllocation()
        {
            AllocatedTotal = MonthlyTargets.Sum(m => m.TargetValue);
            RemainingTarget = AnnualTarget - AllocatedTotal;

            OnPropertyChanged(nameof(AllocationStatusText));
            OnPropertyChanged(nameof(AllocationBadgeBgHex));
            OnPropertyChanged(nameof(AllocationBadgeFgHex));
            OnPropertyChanged(nameof(AnnualAchievementText));
            OnPropertyChanged(nameof(AnnualProgressValue));
        }

        [RelayCommand]
        public async Task ReloadAsync()
        {
            await LoadDriversListAsync();
            await LoadYearDataAsync(forceRefreshHistory: true);
        }

        public async Task LoadYearDataAsync(bool forceRefreshHistory = false)
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;
            var seq = Interlocked.Increment(ref _loadSequence);

            IsLoading = true;
            HasErrorMessage = false;
            ErrorMessage = string.Empty;

            try
            {
                var scopeDriverId = SelectedDriverId;
                var scopeKey = $"{SelectedYear}:{scopeDriverId ?? "COMPANY"}";
                bool needHistoryRefresh = forceRefreshHistory || _cachedHistoryScopeKey != scopeKey;

                Task companyHistTask = needHistoryRefresh && string.IsNullOrWhiteSpace(scopeDriverId)
                    ? _kpiTargetService.GetMonthlyKpiHistoryAsync(SelectedYear)
                    : Task.CompletedTask;

                Task driverHistTask = needHistoryRefresh && !string.IsNullOrWhiteSpace(scopeDriverId)
                    ? _kpiTargetService.GetDriverMonthlyKpiHistoryAsync(scopeDriverId, SelectedYear)
                    : Task.CompletedTask;

                var targetsTask = _kpiTargetService.GetAllTargetsAsync();
                await Task.WhenAll(companyHistTask, driverHistTask, targetsTask);

                if (ct.IsCancellationRequested || seq != _loadSequence) return;

                if (needHistoryRefresh)
                {
                    if (string.IsNullOrWhiteSpace(scopeDriverId))
                    {
                        _cachedCompanySnapshots = await (Task<List<MonthlyKpiSnapshot>>)companyHistTask;
                        _cachedDriverSnapshots = new();
                    }
                    else
                    {
                        _cachedDriverSnapshots = await (Task<List<DriverMonthlyKpiSnapshot>>)driverHistTask;
                        _cachedCompanySnapshots = new();
                    }
                    _cachedHistoryScopeKey = scopeKey;
                }

                var allTargets = await targetsTask;
                _cachedAllTargets = allTargets;
                var metricCode = SelectedMetric;

                var yearStart = new DateTime(SelectedYear, 1, 1);
                var yearEnd = new DateTime(SelectedYear, 12, 31);

                var scopedTargetsForYear = allTargets
                    .Where(t =>
                        t.MetricType == metricCode &&
                        string.Equals(t.DriverId, scopeDriverId, StringComparison.OrdinalIgnoreCase) &&
                        t.StartDate.Date <= yearEnd &&
                        t.EndDate.Date >= yearStart)
                    .ToList();

                _isUpdatingMath = true;
                try
                {
                    foreach (var month in MonthlyTargets)
                    {
                        month.TargetValue = 0m;
                        month.KpiTargetId = null;

                        if (string.IsNullOrWhiteSpace(scopeDriverId))
                        {
                            var snap = _cachedCompanySnapshots.FirstOrDefault(s => s.Month == month.MonthNumber);
                            month.CurrentActualValue = snap != null ? (metricCode == "Revenue" ? snap.Revenue : snap.NetProfit) : 0m;
                            month.HistoricalValue = snap != null ? (metricCode == "Revenue" ? snap.PrevRevenue : snap.PrevNetProfit) : 0m;
                        }
                        else
                        {
                            var snap = _cachedDriverSnapshots.FirstOrDefault(s => s.Month == month.MonthNumber);
                            month.CurrentActualValue = snap != null ? (metricCode == "Revenue" ? snap.Revenue : snap.Collections) : 0m;
                            month.HistoricalValue = snap != null ? (metricCode == "Revenue" ? snap.PrevRevenue : snap.PrevCollections) : 0m;
                        }

                        var mStart = new DateTime(SelectedYear, month.MonthNumber, 1);
                        var mEnd = mStart.AddMonths(1).AddDays(-1);
                        var exactMonthTarget = scopedTargetsForYear.FirstOrDefault(t =>
                            t.StartDate.Date == mStart && t.EndDate.Date == mEnd);

                        if (exactMonthTarget != null)
                        {
                            month.TargetValue = exactMonthTarget.TargetValue;
                            month.KpiTargetId = exactMonthTarget.Id;
                        }
                    }

                    AnnualCurrentActual = MonthlyTargets.Sum(m => m.CurrentActualValue);
                    AnnualHistoricalValue = MonthlyTargets.Sum(m => m.HistoricalValue);
                    AnnualTarget = MonthlyTargets.Sum(m => m.TargetValue);
                    RecalculateAllocation();

                    Targets.Clear();
                    foreach (var t in scopedTargetsForYear.Where(t => !IsExactCalendarMonth(t, SelectedYear)))
                    {
                        Targets.Add(t);
                    }

                    UpdateTeamAlignmentSummary(allTargets, yearStart, yearEnd, metricCode);
                }
                finally
                {
                    _isUpdatingMath = false;
                }
            }
            catch (OperationCanceledException)
            {
                // Superseded by newer selection.
            }
            catch (Exception ex)
            {
                if (seq == _loadSequence)
                {
                    HasErrorMessage = true;
                    ErrorMessage = $"Impossible de charger les objectifs KPI : {ex.Message}";
                }
            }
            finally
            {
                if (seq == _loadSequence)
                {
                    IsLoading = false;
                }
            }
        }

        private void UpdateTeamAlignmentSummary(List<KpiTarget> allTargets, DateTime yearStart, DateTime yearEnd, string metricCode)
        {
            if (metricCode == "NetProfit")
            {
                HasTeamAlignment = false;
                TeamAlignmentText = string.Empty;
                return;
            }

            var driverSum = allTargets
                .Where(t => !string.IsNullOrWhiteSpace(t.DriverId) &&
                            t.MetricType == metricCode &&
                            IsExactCalendarMonth(t, SelectedYear))
                .Sum(t => t.TargetValue);

            var companySum = allTargets
                .Where(t => string.IsNullOrWhiteSpace(t.DriverId) &&
                            t.MetricType == "Revenue" &&
                            IsExactCalendarMonth(t, SelectedYear))
                .Sum(t => t.TargetValue);

            var driverExceptions = allTargets.Count(t =>
                !string.IsNullOrWhiteSpace(t.DriverId) &&
                t.MetricType == metricCode &&
                t.StartDate.Date <= yearEnd &&
                t.EndDate.Date >= yearStart &&
                !IsExactCalendarMonth(t, SelectedYear));

            HasTeamAlignment = true;
            var exSuffix = driverExceptions > 0 ? $"  •  +{driverExceptions} exception(s)" : string.Empty;
            if (metricCode == "Revenue" && companySum > 0)
            {
                var coverage = Math.Round((driverSum / companySum) * 100m, 0);
                TeamAlignmentText = $"Quotas Équipe Livreurs ({SelectedYear}) : {driverSum.ToString("N0", FrCulture)} DA / {companySum.ToString("N0", FrCulture)} DA Entreprise ({coverage:0}%){exSuffix}";
            }
            else
            {
                TeamAlignmentText = $"Total Quotas Équipe Livreurs ({SelectedMetricOption.DisplayName}) : {driverSum.ToString("N0", FrCulture)} DA{exSuffix}";
            }
        }

        // ==================== ALLOCATION ASSISTANTS ====================

        [RelayCommand]
        private void DistributeEqually()
        {
            if (AnnualTarget <= 0)
            {
                ShowError("Saisissez d'abord un Objectif Annuel Total supérieur à 0 DA avant de répartir.");
                return;
            }

            _isUpdatingMath = true;
            try
            {
                decimal baseMonth = Math.Round(AnnualTarget / 12m, 2, MidpointRounding.AwayFromZero);
                decimal allocated = 0m;
                for (int i = 0; i < 12; i++)
                {
                    if (i < 11)
                    {
                        MonthlyTargets[i].TargetValue = baseMonth;
                        allocated += baseMonth;
                    }
                    else
                    {
                        MonthlyTargets[i].TargetValue = Math.Max(0m, Math.Round(AnnualTarget - allocated, 2));
                    }
                }
                RecalculateAllocation();
            }
            finally
            {
                _isUpdatingMath = false;
            }
            ShowStatus("Objectif annuel réparti équitablement sur les 12 mois.");
        }

        [RelayCommand]
        private void ProjectFromLastYear()
        {
            decimal totalHistory = MonthlyTargets.Sum(m => m.HistoricalValue);
            if (totalHistory <= 0)
            {
                ShowError("Aucune donnée réalisée en N-1 disponible pour projeter les objectifs.");
                return;
            }

            var multiplier = 1m + (GrowthProjectionPercent / 100m);
            if (multiplier < 0) multiplier = 0m;

            _isUpdatingMath = true;
            try
            {
                foreach (var month in MonthlyTargets)
                {
                    month.TargetValue = Math.Max(0m, Math.Round(month.HistoricalValue * multiplier, 2));
                }
                AnnualTarget = MonthlyTargets.Sum(m => m.TargetValue);
                RecalculateAllocation();
            }
            finally
            {
                _isUpdatingMath = false;
            }
            ShowStatus($"Objectifs projetés depuis N-1 ({(GrowthProjectionPercent >= 0 ? "+" : "")}{GrowthProjectionPercent:0.#}%).");
        }

        [RelayCommand]
        private void SyncAnnualFromMonths()
        {
            _isUpdatingMath = true;
            try
            {
                AnnualTarget = MonthlyTargets.Sum(m => m.TargetValue);
                RecalculateAllocation();
            }
            finally
            {
                _isUpdatingMath = false;
            }
        }

        [RelayCommand]
        private void ClearMonths()
        {
            _isUpdatingMath = true;
            try
            {
                foreach (var m in MonthlyTargets)
                {
                    m.TargetValue = 0m;
                }
                RecalculateAllocation();
            }
            finally
            {
                _isUpdatingMath = false;
            }
            ShowStatus("Cibles mensuelles remises à zéro (cliquez Enregistrer pour valider).");
        }

        // ==================== SAVE & EXCEPTION CRUD ====================

        [RelayCommand]
        public async Task SaveTargetsAsync()
        {
            IsLoading = true;
            HasErrorMessage = false;
            ErrorMessage = string.Empty;

            try
            {
                await PersistCurrentScopeMonthsAsync();
                await LoadYearDataAsync(forceRefreshHistory: false);
                ShowStatus($"Objectifs {SelectedScope.DisplayName} — {SelectedMetricOption.DisplayName} ({SelectedYear}) enregistrés.");
            }
            catch (Exception ex)
            {
                ShowError($"Erreur lors de l'enregistrement : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        private async Task PersistCurrentScopeMonthsAsync()
        {
            var metricCode = SelectedMetric;
            var driverId = SelectedDriverId;
            var upsertList = new List<KpiTarget>();
            var deleteIds = new List<string>();

            foreach (var month in MonthlyTargets)
            {
                if (month.TargetValue > 0)
                {
                    var start = new DateTime(SelectedYear, month.MonthNumber, 1);
                    var end = start.AddMonths(1).AddDays(-1);
                    upsertList.Add(new KpiTarget
                    {
                        Id = string.IsNullOrEmpty(month.KpiTargetId) ? Guid.NewGuid().ToString() : month.KpiTargetId,
                        MetricType = metricCode,
                        DriverId = driverId,
                        TargetValue = Math.Round(month.TargetValue, 2),
                        StartDate = start,
                        EndDate = end
                    });
                }
                else if (!string.IsNullOrEmpty(month.KpiTargetId))
                {
                    deleteIds.Add(month.KpiTargetId);
                }
            }

            if (upsertList.Count > 0)
            {
                await _kpiTargetService.UpsertTargetsAsync(upsertList);
            }

            foreach (var id in deleteIds)
            {
                await _kpiTargetService.DeleteTargetAsync(id);
            }
        }

        // ==================== AUTOMATIC DRIVER CASCADE ====================

        [RelayCommand]
        private async Task OpenCascadeModalAsync()
        {
            if (!CanCascadeToDrivers) return;

            var hasMonthlyBudget = MonthlyTargets.Any(m => m.TargetValue > 0);
            var hasExceptionBudget = Targets.Any(t => t.TargetValue > 0);
            if (!hasMonthlyBudget && !hasExceptionBudget)
            {
                ShowError("Définissez d'abord au moins un objectif mensuel ou une période exceptionnelle Entreprise (> 0 DA) avant de distribuer aux livreurs.");
                return;
            }

            HasErrorMessage = false;
            HasCascadeError = false;
            CascadeErrorMessage = string.Empty;
            IsLoading = true;

            try
            {
                var sharesTask = _kpiTargetService.GetDriverRevenueSharesAsync(SelectedYear);
                var targetsTask = _kpiTargetService.GetAllTargetsAsync();
                await Task.WhenAll(sharesTask, targetsTask);

                var shares = await sharesTask;
                _cachedAllTargets = await targetsTask;

                if (shares.Count == 0)
                {
                    ShowError("Aucun compte livreur actif (role = 'driver') trouvé dans la base.");
                    return;
                }

                _isUpdatingCascadeMath = true;
                try
                {
                    foreach (var existingItem in CascadeDrivers)
                    {
                        existingItem.PropertyChanged -= CascadeDriver_PropertyChanged;
                    }
                    CascadeDrivers.Clear();

                    CascadeMode = "Equal";
                    CascadeTeamPoolPercent = 100m;
                    CascadeIncludeExceptions = true;
                    CascadePreserveManual = true;
                    CascadeAutoCollections = false;
                    CascadeCollectionsPercent = 100m;
                    HistoricalMinFloorPercent = 0m;
                    HistoricalReferenceYear = shares.Sum(s => s.PrevRevenue) > 0 ? "Prev" : "Current";

                    decimal equalBase = Math.Round(100m / shares.Count, 2, MidpointRounding.AwayFromZero);
                    decimal usedPct = 0m;

                    for (int i = 0; i < shares.Count; i++)
                    {
                        var s = shares[i];
                        decimal initialCustom = (i < shares.Count - 1)
                            ? equalBase
                            : Math.Max(0m, Math.Round(100m - usedPct, 2));
                        usedPct += initialCustom;

                        var existingDriverMonths = _cachedAllTargets
                            .Where(t => string.Equals(t.DriverId, s.DriverId, StringComparison.OrdinalIgnoreCase)
                                     && t.MetricType == "Revenue"
                                     && t.TargetValue > 0
                                     && IsExactCalendarMonth(t, SelectedYear))
                            .ToDictionary(t => t.StartDate.Month, t => t.TargetValue);

                        var row = new DriverAllocationItem
                        {
                            DriverId = s.DriverId,
                            DriverName = s.DriverName,
                            DriverEmail = s.DriverEmail,
                            HistoricalRevenue = s.PrevRevenue,
                            CurrentRevenue = s.Revenue,
                            ExistingMonthlyTargets = existingDriverMonths,
                            CurrentAssignedAnnual = existingDriverMonths.Values.Sum(),
                            IsIncluded = true,
                            CustomPercent = initialCustom
                        };
                        row.PropertyChanged += CascadeDriver_PropertyChanged;
                        CascadeDrivers.Add(row);
                    }
                }
                finally
                {
                    _isUpdatingCascadeMath = false;
                }

                RecalculateCascadePreview();
                IsCascadeModalOpen = true;
            }
            catch (Exception ex)
            {
                ShowError($"Impossible de préparer la répartition : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void CloseCascadeModal()
        {
            IsCascadeModalOpen = false;
            HasCascadeError = false;
            CascadeErrorMessage = string.Empty;
        }

        [RelayCommand]
        private void NormalizeCustomPercentages()
        {
            var included = CascadeDrivers.Where(d => d.IsIncluded).ToList();
            if (included.Count == 0) return;

            _isUpdatingCascadeMath = true;
            try
            {
                var rawSum = included.Sum(d => Math.Max(0m, d.CustomPercent));
                decimal allocated = 0m;
                for (int i = 0; i < included.Count; i++)
                {
                    if (i < included.Count - 1)
                    {
                        var pct = rawSum > 0
                            ? Math.Round((Math.Max(0m, included[i].CustomPercent) / rawSum) * 100m, 2, MidpointRounding.AwayFromZero)
                            : Math.Round(100m / included.Count, 2, MidpointRounding.AwayFromZero);
                        included[i].CustomPercent = pct;
                        allocated += pct;
                    }
                    else
                    {
                        included[i].CustomPercent = Math.Max(0m, Math.Round(100m - allocated, 2));
                    }
                }

                foreach (var excluded in CascadeDrivers.Where(d => !d.IsIncluded))
                {
                    excluded.CustomPercent = 0m;
                }
            }
            finally
            {
                _isUpdatingCascadeMath = false;
            }

            RecalculateCascadePreview();
        }

        private void CascadeDriver_PropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (_isUpdatingCascadeMath || !IsCascadeModalOpen) return;
            if (e.PropertyName is nameof(DriverAllocationItem.IsIncluded) or nameof(DriverAllocationItem.CustomPercent))
            {
                RecalculateCascadePreview();
            }
        }

        private Dictionary<string, decimal> ComputeDriverNormalizedWeights(out string infoNote)
        {
            infoNote = string.Empty;
            var weights = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            var included = CascadeDrivers.Where(d => d.IsIncluded).ToList();
            if (included.Count == 0) return weights;

            if (CascadeMode == "Equal")
            {
                decimal eq = 1m / included.Count;
                foreach (var d in included) weights[d.DriverId] = eq;
                return weights;
            }

            if (CascadeMode == "Historical")
            {
                var histValues = included.ToDictionary(
                    d => d.DriverId,
                    d => Math.Max(0m, HistoricalReferenceYear == "Prev" ? d.HistoricalRevenue : d.CurrentRevenue));

                decimal totalHist = histValues.Values.Sum();
                if (totalHist <= 0m)
                {
                    decimal eq = 1m / included.Count;
                    foreach (var d in included) weights[d.DriverId] = eq;
                    infoNote = $"Historique {(HistoricalReferenceYear == "Prev" ? "N-1" : "N")} nul : bascule automatique sur répartition équitable (1/{included.Count}).";
                    return weights;
                }

                decimal maxFloorPct = Math.Floor((100m / included.Count) * 100m) / 100m;
                decimal floorRatio = Math.Clamp(HistoricalMinFloorPercent, 0m, maxFloorPct) / 100m;
                if (floorRatio * included.Count >= 1m)
                {
                    decimal eq = 1m / included.Count;
                    foreach (var d in included) weights[d.DriverId] = eq;
                    return weights;
                }

                decimal remainingFactor = 1m - (included.Count * floorRatio);
                foreach (var d in included)
                {
                    decimal rawShare = histValues[d.DriverId] / totalHist;
                    weights[d.DriverId] = floorRatio + (remainingFactor * rawShare);
                }

                if (HistoricalReferenceYear == "Prev")
                {
                    infoNote = $"Pondéré sur le CA réalisé N-1 ({totalHist.ToString("N0", FrCulture)} DA).";
                }
                else
                {
                    infoNote = $"Pondéré sur le CA réalisé N en cours ({totalHist.ToString("N0", FrCulture)} DA).";
                }
                return weights;
            }

            // Custom mode
            var customSum = included.Sum(d => Math.Max(0m, d.CustomPercent));
            if (customSum <= 0m) return weights;

            foreach (var d in included)
            {
                var pct = Math.Max(0m, d.CustomPercent);
                if (pct > 0m) weights[d.DriverId] = pct / customSum;
            }

            if (Math.Abs(customSum - 100m) > 0.05m)
            {
                infoNote = $"La somme saisie vaut {customSum:0.##}% — les quotas sont normalisés proportionnellement à 100%.";
            }
            return weights;
        }

        private void RecalculateCascadePreview()
        {
            HasCascadeError = false;
            CascadeErrorMessage = string.Empty;

            var poolRatio = Math.Clamp(CascadeTeamPoolPercent, 0m, 200m) / 100m;
            var activeMonths = MonthlyTargets.Where(m => m.TargetValue > 0m).ToList();
            CascadeCompanyExceptionsCount = Targets.Count(t => t.TargetValue > 0m);

            var baseMonthlySum = activeMonths.Sum(m => Math.Round(m.TargetValue * poolRatio, 2, MidpointRounding.AwayFromZero));
            var baseExceptionsSum = CascadeIncludeExceptions
                ? Targets.Where(t => t.TargetValue > 0m).Sum(t => Math.Round(t.TargetValue * poolRatio, 2, MidpointRounding.AwayFromZero))
                : 0m;
            CascadeDistributableTotal = baseMonthlySum + baseExceptionsSum;

            CascadeCustomPercentSum = CascadeDrivers.Where(d => d.IsIncluded).Sum(d => Math.Max(0m, d.CustomPercent));
            OnPropertyChanged(nameof(CascadeCustomSumText));
            OnPropertyChanged(nameof(CascadeCustomSumColorHex));

            var normWeights = ComputeDriverNormalizedWeights(out var infoNote);
            int protectedMonthsCount = 0;

            _isUpdatingCascadeMath = true;
            try
            {
                foreach (var d in CascadeDrivers)
                {
                    d.EffectivePercent = normWeights.TryGetValue(d.DriverId, out var w) ? Math.Round(w * 100m, 2) : 0m;
                    var histVal = HistoricalReferenceYear == "Prev" ? d.HistoricalRevenue : d.CurrentRevenue;
                    d.ReferenceHistoryText = $"{histVal.ToString("N0", FrCulture)} DA";
                    if (!d.IsIncluded || !normWeights.ContainsKey(d.DriverId))
                    {
                        d.PreviewAnnualQuota = d.CurrentAssignedAnnual;
                    }
                    else
                    {
                        d.PreviewAnnualQuota = 0m;
                    }
                }

                if (normWeights.Count > 0)
                {
                    var weightedDrivers = CascadeDrivers.Where(d => normWeights.ContainsKey(d.DriverId)).ToList();

                    // Exact month-by-month Largest-Remainder preview matching SQL RPC
                    foreach (var m in activeMonths)
                    {
                        decimal monthPool = Math.Round(m.TargetValue * poolRatio, 2, MidpointRounding.AwayFromZero);
                        var periodShares = AllocateLargestRemainder(monthPool, weightedDrivers, normWeights);

                        foreach (var d in weightedDrivers)
                        {
                            decimal share = periodShares[d.DriverId];
                            if (CascadePreserveManual &&
                                d.ExistingMonthlyTargets.TryGetValue(m.MonthNumber, out var existingVal) &&
                                existingVal > 0m)
                            {
                                d.PreviewAnnualQuota += existingVal;
                                protectedMonthsCount++;
                            }
                            else
                            {
                                d.PreviewAnnualQuota += share;
                            }
                        }
                    }

                    // Keep existing targets for months where company budget is 0 when PreserveManual = true
                    if (CascadePreserveManual)
                    {
                        var zeroCompanyMonths = MonthlyTargets.Where(m => m.TargetValue <= 0m).Select(m => m.MonthNumber).ToHashSet();
                        foreach (var d in weightedDrivers)
                        {
                            foreach (var kvp in d.ExistingMonthlyTargets)
                            {
                                if (zeroCompanyMonths.Contains(kvp.Key))
                                {
                                    d.PreviewAnnualQuota += kvp.Value;
                                }
                            }
                        }
                    }

                    // Add exceptional period allocations if enabled
                    if (CascadeIncludeExceptions)
                    {
                        foreach (var ex in Targets.Where(t => t.TargetValue > 0m))
                        {
                            decimal exPool = Math.Round(ex.TargetValue * poolRatio, 2, MidpointRounding.AwayFromZero);
                            var periodShares = AllocateLargestRemainder(exPool, weightedDrivers, normWeights);
                            foreach (var d in weightedDrivers)
                            {
                                d.PreviewAnnualQuota += periodShares[d.DriverId];
                            }
                        }
                    }
                }
            }
            finally
            {
                _isUpdatingCascadeMath = false;
            }

            if (CascadePreserveManual && protectedMonthsCount > 0)
            {
                var guardMsg = $"{protectedMonthsCount} mois déjà saisi(s) (> 0 DA) seront conservés sans écrasement.";
                CascadeInfoNote = string.IsNullOrEmpty(infoNote) ? guardMsg : $"{infoNote}  •  {guardMsg}";
            }
            else
            {
                CascadeInfoNote = infoNote;
            }
        }

        private static Dictionary<string, decimal> AllocateLargestRemainder(
            decimal periodPool,
            List<DriverAllocationItem> drivers,
            Dictionary<string, decimal> normalizedWeights)
        {
            var result = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            if (drivers.Count == 0 || periodPool <= 0m) return result;

            decimal weightSum = drivers.Sum(d => normalizedWeights[d.DriverId]);
            if (weightSum <= 0m) return result;

            var calc = new List<(string DriverId, long FloorCents, decimal RemainderFraction)>(drivers.Count);
            long floorSum = 0;

            foreach (var d in drivers)
            {
                decimal exactCents = (periodPool * normalizedWeights[d.DriverId] * 100m) / weightSum;
                long floorCents = (long)Math.Floor(exactCents);
                calc.Add((d.DriverId, floorCents, exactCents - floorCents));
                floorSum += floorCents;
            }

            long totalCents = (long)Math.Round(periodPool * 100m, MidpointRounding.AwayFromZero);
            int extraCents = (int)Math.Clamp(totalCents - floorSum, 0, calc.Count);

            var ranked = calc
                .OrderByDescending(x => x.RemainderFraction)
                .ThenBy(x => x.DriverId, StringComparer.OrdinalIgnoreCase)
                .ToList();

            for (int i = 0; i < ranked.Count; i++)
            {
                long cents = ranked[i].FloorCents + (i < extraCents ? 1 : 0);
                result[ranked[i].DriverId] = Math.Round(cents / 100m, 2);
            }

            return result;
        }

        [RelayCommand]
        private async Task ApplyCascadeAsync()
        {
            HasCascadeError = false;
            CascadeErrorMessage = string.Empty;

            if (CascadeTeamPoolPercent <= 0m || CascadeTeamPoolPercent > 200m)
            {
                HasCascadeError = true;
                CascadeErrorMessage = "La part de l'équipe livreurs doit être comprise entre 1 % et 200 %.";
                return;
            }

            decimal? colRatio = null;
            if (CascadeAutoCollections)
            {
                if (CascadeCollectionsPercent <= 0m || CascadeCollectionsPercent > 200m)
                {
                    HasCascadeError = true;
                    CascadeErrorMessage = "Le taux d'encaissement cible doit être compris entre 1 % et 200 %.";
                    return;
                }
                colRatio = CascadeCollectionsPercent / 100m;
            }

            var normWeights = ComputeDriverNormalizedWeights(out _);
            if (normWeights.Count == 0)
            {
                HasCascadeError = true;
                CascadeErrorMessage = "Sélectionnez au moins un livreur avec une part supérieure à 0 %.";
                return;
            }

            IsApplyingCascade = true;
            try
            {
                // Persist any unsaved Company monthly Revenue edits first so SQL & UI stay 100% in sync
                await PersistCurrentScopeMonthsAsync();

                var weightInputs = normWeights
                    .Select(kvp => new DriverWeightInput(kvp.Key, kvp.Value))
                    .ToList();

                var result = await _kpiTargetService.CascadeCompanyTargetsAsync(
                    year: SelectedYear,
                    teamPoolRatio: CascadeTeamPoolPercent / 100m,
                    driverWeights: weightInputs,
                    includeExceptions: CascadeIncludeExceptions,
                    preserveManual: CascadePreserveManual,
                    collectionsRatio: colRatio);

                IsCascadeModalOpen = false;
                await LoadYearDataAsync(forceRefreshHistory: false);

                var parts = new List<string>
                {
                    $"Répartition réussie sur {result.DriverCount} livreur(s)",
                    $"{result.AppliedRevenueRows} cible(s) CA créées/mises à jour ({result.DistributedTotal.ToString("N0", FrCulture)} DA)"
                };

                if (result.SkippedManualRevenueRows > 0)
                {
                    parts.Add($"{result.SkippedManualRevenueRows} saisie(s) existante(s) préservée(s)");
                }
                if (result.AppliedCollectionsRows > 0)
                {
                    parts.Add($"{result.AppliedCollectionsRows} cible(s) Encaissements générée(s)");
                }

                ShowStatus(string.Join(" • ", parts) + ".");
            }
            catch (Exception ex)
            {
                HasCascadeError = true;
                CascadeErrorMessage = $"Échec de la répartition : {ex.Message}";
            }
            finally
            {
                IsApplyingCascade = false;
            }
        }

        [RelayCommand]
        private async Task AddExceptionAsync()
        {
            HasErrorMessage = false;
            ErrorMessage = string.Empty;

            var start = NewExceptionStartDate.Date;
            var end = NewExceptionEndDate.Date;

            if (end < start)
            {
                ShowError("La date de fin de l'exception doit être postérieure ou égale à la date de début.");
                return;
            }

            if (NewExceptionTargetValue <= 0)
            {
                ShowError("La cible de la période exceptionnelle doit être strictement positive.");
                return;
            }

            var exactMonthlyMatch = start.Day == 1 && end == start.AddMonths(1).AddDays(-1);
            if (exactMonthlyMatch)
            {
                ShowError("Pour un mois calendaire complet, utilisez directement la carte mensuelle correspondante.");
                return;
            }

            IsLoading = true;
            try
            {
                var duplicate = Targets.FirstOrDefault(t =>
                    t.MetricType == SelectedMetric &&
                    string.Equals(t.DriverId, SelectedDriverId, StringComparison.OrdinalIgnoreCase) &&
                    t.StartDate.Date == start &&
                    t.EndDate.Date == end);

                if (duplicate != null)
                {
                    ShowError($"Une exception existe déjà pour la période du {start:dd/MM/yyyy} au {end:dd/MM/yyyy}. Supprimez-la d'abord pour la modifier.");
                    return;
                }

                await _kpiTargetService.AddTargetAsync(new KpiTarget
                {
                    Id = Guid.NewGuid().ToString(),
                    MetricType = SelectedMetric,
                    DriverId = SelectedDriverId,
                    TargetValue = Math.Round(NewExceptionTargetValue, 2),
                    StartDate = start,
                    EndDate = end
                });

                NewExceptionTargetValue = 0m;
                await LoadYearDataAsync(forceRefreshHistory: false);
                ShowStatus($"Période exceptionnelle ajoutée ({start:dd/MM/yyyy} → {end:dd/MM/yyyy}) pour {SelectedScope.DisplayName}.");
            }
            catch (Exception ex)
            {
                ShowError($"Erreur lors de l'ajout de l'exception : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        public async Task DeleteTargetAsync(KpiTarget? target)
        {
            if (target == null) return;

            IsLoading = true;
            HasErrorMessage = false;
            try
            {
                var success = await _kpiTargetService.DeleteTargetAsync(target.Id);
                if (success)
                {
                    Targets.Remove(target);
                    ShowStatus($"Exception supprimée ({target.StartDate:dd/MM/yyyy} → {target.EndDate:dd/MM/yyyy}).");
                }
            }
            catch (Exception ex)
            {
                ShowError($"Erreur lors de la suppression : {ex.Message}");
            }
            finally
            {
                IsLoading = false;
            }
        }

        // ==================== HELPERS ====================

        private static bool IsExactCalendarMonth(KpiTarget t, int year)
        {
            var s = t.StartDate.Date;
            var e = t.EndDate.Date;
            return s.Year == year && s.Day == 1 && e == s.AddMonths(1).AddDays(-1);
        }

        private void ShowError(string message)
        {
            HasStatusMessage = false;
            HasErrorMessage = true;
            ErrorMessage = message;
        }

        private void ShowStatus(string message) => _ = ShowStatusAsync(message);

        private async Task ShowStatusAsync(string message)
        {
            try
            {
                HasErrorMessage = false;
                StatusMessage = message;
                HasStatusMessage = true;
                await Task.Delay(4500);
                if (StatusMessage == message)
                {
                    HasStatusMessage = false;
                }
            }
            catch
            {
                // Ignore transient status timing errors.
            }
        }
    }

    public partial class DriverAllocationItem : ObservableObject
    {
        private static readonly CultureInfo FrCulture = CultureInfo.GetCultureInfo("fr-FR");

        public string DriverId { get; init; } = string.Empty;
        public string DriverName { get; init; } = string.Empty;
        public string DriverEmail { get; init; } = string.Empty;
        public decimal HistoricalRevenue { get; init; }
        public decimal CurrentRevenue { get; init; }
        public decimal CurrentAssignedAnnual { get; init; }
        public Dictionary<int, decimal> ExistingMonthlyTargets { get; init; } = new();

        [ObservableProperty] private bool _isIncluded = true;
        [ObservableProperty] private decimal _customPercent;
        [ObservableProperty] private decimal _effectivePercent;
        [ObservableProperty] private decimal _previewAnnualQuota;
        [ObservableProperty] private string _referenceHistoryText = "0 DA";

        public string CurrentAssignedText => CurrentAssignedAnnual > 0
            ? $"{CurrentAssignedAnnual.ToString("N0", FrCulture)} DA"
            : "0 DA";

        public string PreviewQuotaText => $"{PreviewAnnualQuota.ToString("N2", FrCulture)} DA";
        public string EffectivePercentText => $"{EffectivePercent.ToString("0.##", FrCulture)} %";
        public bool HasExistingTargets => CurrentAssignedAnnual > 0;

        partial void OnPreviewAnnualQuotaChanged(decimal value) => OnPropertyChanged(nameof(PreviewQuotaText));
        partial void OnEffectivePercentChanged(decimal value) => OnPropertyChanged(nameof(EffectivePercentText));
    }
}
