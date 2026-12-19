using System;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace StoreFlow.Desktop.Controls
{
    public partial class DateRangePickerControl : UserControl, INotifyPropertyChanged
    {
        public static readonly DependencyProperty StartDateProperty =
            DependencyProperty.Register("StartDate", typeof(DateTime?), typeof(DateRangePickerControl), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, OnDatesChanged));

        public static readonly DependencyProperty EndDateProperty =
            DependencyProperty.Register("EndDate", typeof(DateTime?), typeof(DateRangePickerControl), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, OnDatesChanged));

        public static readonly DependencyProperty ApplyCommandProperty =
            DependencyProperty.Register("ApplyCommand", typeof(ICommand), typeof(DateRangePickerControl), new PropertyMetadata(null));

        public DateTime? StartDate
        {
            get { return (DateTime?)GetValue(StartDateProperty); }
            set { SetValue(StartDateProperty, value); }
        }

        public DateTime? EndDate
        {
            get { return (DateTime?)GetValue(EndDateProperty); }
            set { SetValue(EndDateProperty, value); }
        }

        public ICommand ApplyCommand
        {
            get { return (ICommand)GetValue(ApplyCommandProperty); }
            set { SetValue(ApplyCommandProperty, value); }
        }

        private static void OnDatesChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            var control = (DateRangePickerControl)d;
            control.UpdateDisplayString();
        }

        private DateTime? _tempStartDate;
        public DateTime? TempStartDate
        {
            get => _tempStartDate;
            set { _tempStartDate = value; OnPropertyChanged(); UpdateCalendarSelection(); }
        }

        private DateTime? _tempEndDate;
        public DateTime? TempEndDate
        {
            get => _tempEndDate;
            set { _tempEndDate = value; OnPropertyChanged(); UpdateCalendarSelection(); }
        }

        private string _displayString = "Aujourd'hui";
        public string DisplayString
        {
            get => _displayString;
            set { _displayString = value; OnPropertyChanged(); }
        }

        private bool _isSelectingStartDate = true;

        public DateRangePickerControl()
        {
            InitializeComponent();
            (this.Content as FrameworkElement).DataContext = this;
            UpdateDisplayString();
        }

        private void UpdateDisplayString()
        {
            if (StartDate.HasValue && EndDate.HasValue)
            {
                if (StartDate.Value.Date == DateTime.Today && EndDate.Value.Date == DateTime.Today)
                {
                    DisplayString = "Aujourd'hui";
                }
                else
                {
                    DisplayString = $"{StartDate.Value:dd/MM/yyyy} → {EndDate.Value:dd/MM/yyyy}";
                }
            }
            else
            {
                DisplayString = "Aujourd'hui";
            }
        }

        private void MainButton_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = StartDate;
            TempEndDate = EndDate;
            _isSelectingStartDate = true; // reset behavior
            
            if (TempStartDate.HasValue)
            {
                MainCalendar.DisplayDate = TempStartDate.Value;
            }
            
            PopupPicker.IsOpen = true;
        }

        private void Calendar_PreviewMouseUp(object sender, MouseButtonEventArgs e)
        {
            if (Mouse.Captured is CalendarItem)
            {
                Mouse.Capture(null);
            }
        }

        private void Calendar_SelectedDatesChanged(object sender, SelectionChangedEventArgs e)
        {
            if (MainCalendar.SelectedDate.HasValue)
            {
                var selected = MainCalendar.SelectedDate.Value;
                
                // Clear the built-in selection so we can style it purely through our custom bindings
                MainCalendar.SelectedDate = null; 

                if (_isSelectingStartDate)
                {
                    TempStartDate = selected;
                    TempEndDate = null;
                    _isSelectingStartDate = false;
                }
                else
                {
                    if (selected < TempStartDate)
                    {
                        // User clicked a date before the start date, make this the new start date
                        TempStartDate = selected;
                        TempEndDate = null;
                    }
                    else
                    {
                        TempEndDate = selected;
                        _isSelectingStartDate = true; // next click will reset start date
                    }
                }
                
                // Force UI refresh for bindings
                OnPropertyChanged(nameof(TempStartDate));
                OnPropertyChanged(nameof(TempEndDate));
            }
        }

        private void UpdateCalendarSelection()
        {
            // Just for forcing UI updates on the custom CalendarDayButton style
            // Because the binding uses IMultiValueConverter on TempStartDate and TempEndDate
        }

        private void BtnApply_Click(object sender, RoutedEventArgs e)
        {
            if (TempStartDate.HasValue && TempEndDate.HasValue)
            {
                StartDate = TempStartDate;
                EndDate = TempEndDate;
                UpdateDisplayString();
                PopupPicker.IsOpen = false;
                
                if (ApplyCommand != null && ApplyCommand.CanExecute(null))
                {
                    ApplyCommand.Execute(null);
                }
            }
        }

        private void BtnCancel_Click(object sender, RoutedEventArgs e)
        {
            PopupPicker.IsOpen = false;
        }

        private void BtnReset_Click(object sender, RoutedEventArgs e)
        {
            // Preset for "Ce mois"
            var today = DateTime.Today;
            TempStartDate = new DateTime(today.Year, today.Month, 1);
            TempEndDate = TempStartDate.Value.AddMonths(1).AddDays(-1);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        // --- Presets ---
        private void PresetToday_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = DateTime.Today;
            TempEndDate = DateTime.Today;
            MainCalendar.DisplayDate = DateTime.Today;
        }

        private void PresetYesterday_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = DateTime.Today.AddDays(-1);
            TempEndDate = DateTime.Today.AddDays(-1);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetThisWeek_Click(object sender, RoutedEventArgs e)
        {
            var diff = (int)DateTime.Today.DayOfWeek - (int)DayOfWeek.Saturday;
            if (diff < 0) diff += 7;
            TempStartDate = DateTime.Today.AddDays(-diff);
            TempEndDate = TempStartDate.Value.AddDays(6);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetLastWeek_Click(object sender, RoutedEventArgs e)
        {
            var diff = (int)DateTime.Today.DayOfWeek - (int)DayOfWeek.Saturday;
            if (diff < 0) diff += 7;
            var startOfThisWeek = DateTime.Today.AddDays(-diff);
            TempStartDate = startOfThisWeek.AddDays(-7);
            TempEndDate = startOfThisWeek.AddDays(-1);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetThisMonth_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1);
            TempEndDate = TempStartDate.Value.AddMonths(1).AddDays(-1);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetLastMonth_Click(object sender, RoutedEventArgs e)
        {
            var prevMonth = DateTime.Today.AddMonths(-1);
            TempStartDate = new DateTime(prevMonth.Year, prevMonth.Month, 1);
            TempEndDate = TempStartDate.Value.AddMonths(1).AddDays(-1);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetThisYear_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = new DateTime(DateTime.Today.Year, 1, 1);
            TempEndDate = new DateTime(DateTime.Today.Year, 12, 31);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        private void PresetLastYear_Click(object sender, RoutedEventArgs e)
        {
            TempStartDate = new DateTime(DateTime.Today.Year - 1, 1, 1);
            TempEndDate = new DateTime(DateTime.Today.Year - 1, 12, 31);
            MainCalendar.DisplayDate = TempStartDate.Value;
        }

        public event PropertyChangedEventHandler PropertyChanged;
        protected virtual void OnPropertyChanged([CallerMemberName] string propertyName = null)
        {
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
        }
    }
}
