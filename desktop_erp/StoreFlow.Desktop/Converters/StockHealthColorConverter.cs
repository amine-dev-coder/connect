using System;
using System.Globalization;
using System.Windows.Data;
using System.Windows.Media;

namespace StoreFlow.Desktop.Converters
{
    public class StockHealthColorConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            if (value is decimal qty)
            {
                if (qty <= 0) return new SolidColorBrush((Color)ColorConverter.ConvertFromString("#EF4444")); // Red
                if (qty < 10) return new SolidColorBrush((Color)ColorConverter.ConvertFromString("#F59E0B")); // Orange
                return new SolidColorBrush((Color)ColorConverter.ConvertFromString("#10B981")); // Green
            }
            return new SolidColorBrush(Colors.Black);
        }

        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
