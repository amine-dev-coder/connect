using System;
using System.Globalization;
using System.Windows.Data;
using System.Windows.Media;
using LiveChartsCore.SkiaSharpView.Painting;
using LiveChartsCore.SkiaSharpView.WPF;

namespace StoreFlow.Desktop.Converters
{
    public class SkiaPaintToBrushConverter : IValueConverter
    {
        public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
        {
            if (value is SolidColorPaint paint)
            {
                var skColor = paint.Color;
                var wpfColor = Color.FromArgb(skColor.Alpha, skColor.Red, skColor.Green, skColor.Blue);
                return new SolidColorBrush(wpfColor);
            }
            return Brushes.Transparent;
        }

        public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        {
            throw new NotImplementedException();
        }
    }
}
