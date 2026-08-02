using System;
using System.Globalization;
using System.Windows.Data;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Converters
{
    public class MarginConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            if (value is Product product)
            {
                string param = parameter as string ?? "Retail";
                
                decimal? marginValue = param == "Wholesale" ? product.WholesaleMarginValue : product.RetailMarginValue;
                decimal? marginPercent = param == "Wholesale" ? product.WholesaleMarginPercent : product.RetailMarginPercent;

                if (marginValue.HasValue && marginPercent.HasValue)
                {
                    return $"{marginValue.Value:N2} DA ({marginPercent.Value:N0}%)";
                }
            }
            return "-";
        }

        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
