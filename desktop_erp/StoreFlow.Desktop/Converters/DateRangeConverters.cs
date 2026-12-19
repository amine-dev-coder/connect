using System;
using System.Globalization;
using System.Windows.Data;
using System.Windows.Media;

namespace StoreFlow.Desktop.Converters
{
    public class CalendarDayToBackgroundConverter : IMultiValueConverter
    {
        public Brush StartEndBrush { get; set; } = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#6D28D9"));
        public Brush InBetweenBrush { get; set; } = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#EBE5F7"));
        public Brush DefaultBrush { get; set; } = Brushes.Transparent;

        public object Convert(object[] values, Type targetType, object parameter, CultureInfo culture)
        {
            if (values.Length < 3 || !(values[0] is DateTime date))
                return DefaultBrush;

            DateTime? startDate = values[1] as DateTime?;
            DateTime? endDate = values[2] as DateTime?;

            if (startDate.HasValue && date.Date == startDate.Value.Date)
                return StartEndBrush;

            if (endDate.HasValue && date.Date == endDate.Value.Date)
                return StartEndBrush;

            if (startDate.HasValue && endDate.HasValue)
            {
                var min = startDate.Value < endDate.Value ? startDate.Value : endDate.Value;
                var max = startDate.Value > endDate.Value ? startDate.Value : endDate.Value;
                if (date.Date > min.Date && date.Date < max.Date)
                    return InBetweenBrush;
            }

            return DefaultBrush;
        }

        public object[] ConvertBack(object value, Type[] targetTypes, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }

    public class CalendarDayToForegroundConverter : IMultiValueConverter
    {
        public Brush StartEndBrush { get; set; } = Brushes.White;
        public Brush DefaultBrush { get; set; } = new SolidColorBrush((Color)ColorConverter.ConvertFromString("#1E293B"));

        public object Convert(object[] values, Type targetType, object parameter, CultureInfo culture)
        {
            if (values.Length < 3 || !(values[0] is DateTime date))
                return DefaultBrush;

            DateTime? startDate = values[1] as DateTime?;
            DateTime? endDate = values[2] as DateTime?;

            if (startDate.HasValue && date.Date == startDate.Value.Date)
                return StartEndBrush;

            if (endDate.HasValue && date.Date == endDate.Value.Date)
                return StartEndBrush;

            return DefaultBrush;
        }

        public object[] ConvertBack(object value, Type[] targetTypes, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
