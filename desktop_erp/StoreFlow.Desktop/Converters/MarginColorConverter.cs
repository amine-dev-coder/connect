using System;
using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Media;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Converters
{
    public class MarginColorConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            if (value is Product product)
            {
                string param = parameter as string ?? "Retail";
                decimal? marginValue = param == "Wholesale" ? product.WholesaleMarginValue : product.RetailMarginValue;

                if (marginValue.HasValue)
                {
                    if (marginValue.Value > 0)
                    {
                        return Application.Current.Resources["SuccessBrush"] as SolidColorBrush ?? Brushes.Green;
                    }
                    else if (marginValue.Value < 0)
                    {
                        return Application.Current.Resources["ErrorBrush"] as SolidColorBrush ?? Brushes.Red;
                    }
                }
            }
            return Application.Current.Resources["SecondaryBrush"] as SolidColorBrush ?? Brushes.Gray;
        }

        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
