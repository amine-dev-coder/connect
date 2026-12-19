using System;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;

namespace StoreFlow.Desktop.Models
{
    public partial class MonthlyTargetItem : ObservableObject
    {
        private static readonly CultureInfo FrCulture = CultureInfo.GetCultureInfo("fr-FR");

        [ObservableProperty] private int _monthNumber;
        [ObservableProperty] private string _monthName = string.Empty;
        [ObservableProperty] private decimal _targetValue;
        [ObservableProperty] private decimal _currentActualValue;
        [ObservableProperty] private decimal _historicalValue;
        [ObservableProperty] private string? _kpiTargetId;

        public bool HasTarget => TargetValue > 0;

        public decimal AchievementPercent => TargetValue > 0
            ? Math.Round((CurrentActualValue / TargetValue) * 100m, 1)
            : 0m;

        public double ProgressBarValue => (double)Math.Min(Math.Max(AchievementPercent, 0m), 100m);

        public string AchievementText => TargetValue > 0
            ? $"{AchievementPercent.ToString("0.#", FrCulture)}% atteint"
            : "Aucune cible";

        public string ProgressColorHex
        {
            get
            {
                if (TargetValue <= 0) return "#CBD5E1";
                if (AchievementPercent >= 100m) return "#10B981";
                if (AchievementPercent >= 70m) return "#2563EB";
                return "#F59E0B";
            }
        }

        partial void OnTargetValueChanged(decimal value) => NotifyProgress();
        partial void OnCurrentActualValueChanged(decimal value) => NotifyProgress();

        private void NotifyProgress()
        {
            OnPropertyChanged(nameof(HasTarget));
            OnPropertyChanged(nameof(AchievementPercent));
            OnPropertyChanged(nameof(ProgressBarValue));
            OnPropertyChanged(nameof(AchievementText));
            OnPropertyChanged(nameof(ProgressColorHex));
        }
    }
}
