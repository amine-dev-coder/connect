using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace StoreFlow.Desktop.Controls
{
    public partial class DateRangePicker : UserControl, INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;
        protected void OnPropertyChanged(string propertyName) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));

        public static readonly DependencyProperty StartDateProperty = DependencyProperty.Register(
            nameof(StartDate), typeof(DateTime?), typeof(DateRangePicker),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, OnDatesChanged));

        public static readonly DependencyProperty EndDateProperty = DependencyProperty.Register(
            nameof(EndDate), typeof(DateTime?), typeof(DateRangePicker),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, OnDatesChanged));

        public DateTime? StartDate
        {
            get => (DateTime?)GetValue(StartDateProperty);
            set => SetValue(StartDateProperty, value);
        }

        public DateTime? EndDate
        {
            get => (DateTime?)GetValue(EndDateProperty);
            set => SetValue(EndDateProperty, value);
        }

        private static void OnDatesChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is DateRangePicker picker)
            {
                picker.UpdateDisplayText();
                picker.RefreshCalendar();
            }
        }

        private string _displayText = "Sélectionner une date";
        public string DisplayText
        {
            get => _displayText;
            set { _displayText = value; OnPropertyChanged(nameof(DisplayText)); }
        }

        private DateTime _currentDisplayMonth = DateTime.Today;
        public string CurrentMonthYearText => _currentDisplayMonth.ToString("MMMM yyyy", new CultureInfo("fr-FR")).ToUpper();

        public ObservableCollection<CalendarDayViewModel> CalendarDays { get; } = new ObservableCollection<CalendarDayViewModel>();

        public DateRangePicker()
        {
            InitializeComponent();
            DataContext = this;
            Loaded += DateRangePicker_Loaded;
        }

        private void DateRangePicker_Loaded(object sender, RoutedEventArgs e)
        {
            UpdateDisplayText();
            _currentDisplayMonth = StartDate ?? DateTime.Today;
            _currentDisplayMonth = new DateTime(_currentDisplayMonth.Year, _currentDisplayMonth.Month, 1);
            GenerateCalendar();
        }

        private void UpdateDisplayText()
        {
            if (StartDate.HasValue && EndDate.HasValue)
            {
                DisplayText = $"{StartDate.Value:dd/MM/yyyy} - {EndDate.Value:dd/MM/yyyy}";
            }
            else if (StartDate.HasValue)
            {
                DisplayText = $"{StartDate.Value:dd/MM/yyyy}";
            }
            else
            {
                DisplayText = "Sélectionner une date";
            }
        }

        private void GenerateCalendar()
        {
            CalendarDays.Clear();
            OnPropertyChanged(nameof(CurrentMonthYearText));

            var firstDayOfMonth = new DateTime(_currentDisplayMonth.Year, _currentDisplayMonth.Month, 1);
            var daysInMonth = DateTime.DaysInMonth(_currentDisplayMonth.Year, _currentDisplayMonth.Month);
            
            // Monday is first day of week
            int dayOfWeek = (int)firstDayOfMonth.DayOfWeek;
            int offset = dayOfWeek == 0 ? 6 : dayOfWeek - 1; // 0 is Sunday, so offset 6. Monday is 1, offset 0.

            var previousMonth = firstDayOfMonth.AddMonths(-1);
            var daysInPrevMonth = DateTime.DaysInMonth(previousMonth.Year, previousMonth.Month);

            // Add leading empty days (from previous month)
            for (int i = offset - 1; i >= 0; i--)
            {
                CalendarDays.Add(new CalendarDayViewModel
                {
                    Date = new DateTime(previousMonth.Year, previousMonth.Month, daysInPrevMonth - i),
                    IsOtherMonth = true,
                    DayNumber = (daysInPrevMonth - i).ToString()
                });
            }

            // Add current month days
            for (int i = 1; i <= daysInMonth; i++)
            {
                CalendarDays.Add(new CalendarDayViewModel
                {
                    Date = new DateTime(_currentDisplayMonth.Year, _currentDisplayMonth.Month, i),
                    IsOtherMonth = false,
                    DayNumber = i.ToString()
                });
            }

            // Add trailing empty days to complete 42 cells (6 rows * 7 days)
            int remainingCells = 42 - CalendarDays.Count;
            var nextMonth = firstDayOfMonth.AddMonths(1);
            for (int i = 1; i <= remainingCells; i++)
            {
                CalendarDays.Add(new CalendarDayViewModel
                {
                    Date = new DateTime(nextMonth.Year, nextMonth.Month, i),
                    IsOtherMonth = true,
                    DayNumber = i.ToString()
                });
            }

            RefreshCalendar();
        }

        private void RefreshCalendar()
        {
            DateTime? minDate = null;
            DateTime? maxDate = null;

            if (StartDate.HasValue && EndDate.HasValue)
            {
                minDate = StartDate.Value < EndDate.Value ? StartDate.Value : EndDate.Value;
                maxDate = StartDate.Value > EndDate.Value ? StartDate.Value : EndDate.Value;
            }

            foreach (var day in CalendarDays)
            {
                day.IsSelectedStart = StartDate.HasValue && day.Date.Date == StartDate.Value.Date;
                day.IsSelectedEnd = EndDate.HasValue && day.Date.Date == EndDate.Value.Date;
                
                // If both selected but same day, only highlight start visually
                if (day.IsSelectedStart && day.IsSelectedEnd)
                {
                    day.IsSelectedEnd = false;
                }

                day.IsInRange = false;
                day.IsSelected = day.IsSelectedStart || day.IsSelectedEnd;

                if (minDate.HasValue && maxDate.HasValue)
                {
                    if (day.Date.Date > minDate.Value.Date && day.Date.Date < maxDate.Value.Date)
                    {
                        day.IsInRange = true;
                    }
                }
            }
        }

        private bool _isSelectingStartDate = true;

        private void DayBorder_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (sender is FrameworkElement fe && fe.DataContext is CalendarDayViewModel day)
            {
                if (StartDate.HasValue && EndDate.HasValue)
                {
                    // Reset selection
                    StartDate = day.Date;
                    EndDate = null;
                    _isSelectingStartDate = false;
                }
                else if (StartDate.HasValue && !EndDate.HasValue)
                {
                    // Selecting second date
                    EndDate = day.Date;
                    
                    // Auto-sort
                    if (EndDate.Value < StartDate.Value)
                    {
                        var temp = StartDate;
                        StartDate = EndDate;
                        EndDate = temp;
                    }
                    _isSelectingStartDate = true;
                    MainPopup.IsOpen = false; // Close on complete selection
                }
                else
                {
                    // Selecting first date (null state)
                    StartDate = day.Date;
                    EndDate = null;
                    _isSelectingStartDate = false;
                }
            }
        }

        private void PrevMonth_Click(object sender, RoutedEventArgs e)
        {
            _currentDisplayMonth = _currentDisplayMonth.AddMonths(-1);
            GenerateCalendar();
        }

        private void NextMonth_Click(object sender, RoutedEventArgs e)
        {
            _currentDisplayMonth = _currentDisplayMonth.AddMonths(1);
            GenerateCalendar();
        }

        private void TriggerButton_Click(object sender, RoutedEventArgs e)
        {
            MainPopup.IsOpen = !MainPopup.IsOpen;
            if (MainPopup.IsOpen)
            {
                _currentDisplayMonth = StartDate ?? DateTime.Today;
                _currentDisplayMonth = new DateTime(_currentDisplayMonth.Year, _currentDisplayMonth.Month, 1);
                GenerateCalendar();
            }
        }
    }

    public class CalendarDayViewModel : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;
        protected void OnPropertyChanged(string propertyName) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));

        public DateTime Date { get; set; }
        public string DayNumber { get; set; } = string.Empty;
        public bool IsOtherMonth { get; set; }
        
        private bool _isSelected;
        public bool IsSelected { get => _isSelected; set { _isSelected = value; OnPropertyChanged(nameof(IsSelected)); } }

        private bool _isSelectedStart;
        public bool IsSelectedStart { get => _isSelectedStart; set { _isSelectedStart = value; OnPropertyChanged(nameof(IsSelectedStart)); } }

        private bool _isSelectedEnd;
        public bool IsSelectedEnd { get => _isSelectedEnd; set { _isSelectedEnd = value; OnPropertyChanged(nameof(IsSelectedEnd)); } }

        private bool _isInRange;
        public bool IsInRange { get => _isInRange; set { _isInRange = value; OnPropertyChanged(nameof(IsInRange)); } }
    }
}
