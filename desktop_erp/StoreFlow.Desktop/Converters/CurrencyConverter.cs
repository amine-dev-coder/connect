using System;
using System.Globalization;
using System.Windows.Data;

namespace StoreFlow.Desktop.Converters
{
    public class CurrencyConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            if (value is decimal d)
            {
                return $"{d:N2} DA/U";
            }
            if (value is double db)
            {
                return $"{db:N2} DA/U";
            }
            return "-";
        }

        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
