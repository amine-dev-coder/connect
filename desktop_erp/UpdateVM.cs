using System;
using System.IO;
using System.Text.RegularExpressions;

class Program
{
    static void Main()
    {
        string path = @"D:\dev1\my app TEST\desktop_erp\StoreFlow.Desktop\ViewModels\DashboardViewModel.cs";
        string cs = File.ReadAllText(path);

        // 1. YFormatter
        string oldFormatter = "YFormatter = value => value.ToString(\"N0\") + \" DA\";";
        string newFormatter = @"YFormatter = value => 
            {
                if (value >= 1000000) return (value / 1000000D).ToString(\"0.##\") + \"M DA\";
                if (value >= 1000) return (value / 1000D).ToString(\"0.##\") + \"K DA\";
                return value.ToString(\"N0\") + \" DA\";
            };";
        cs = cs.Replace(oldFormatter, newFormatter);

        // 2. BuildLineSeries
        string lineSeriesPattern = @"(?s)var col1 =.*?seriesCollection\.Add.*?\}\);(?:\s*if \(\!string\.IsNullOrEmpty\(valueProp2\)\)\s*\{\s*var col2 =.*?seriesCollection\.Add.*?\}\);\s*\})?";
        
        string newLineSeries = @"var col1 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color1);
            var brush1 = new System.Windows.Media.LinearGradientBrush(new System.Windows.Point(0,0), new System.Windows.Point(0,1));
            brush1.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(102, col1.R, col1.G, col1.B), 0));
            brush1.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(0, col1.R, col1.G, col1.B), 1));
            seriesCollection.Add(new LiveCharts.Wpf.LineSeries
            {
                Title = seriesTitle1,
                Values = values1,
                PointGeometrySize = 6,
                LineSmoothness = 0.75,
                StrokeThickness = 3,
                Stroke = new System.Windows.Media.SolidColorBrush(col1),
                Fill = brush1
            });

            if (!string.IsNullOrEmpty(valueProp2))
            {
                var col2 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color2);
                var brush2 = new System.Windows.Media.LinearGradientBrush(new System.Windows.Point(0,0), new System.Windows.Point(0,1));
                brush2.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(102, col2.R, col2.G, col2.B), 0));
                brush2.GradientStops.Add(new System.Windows.Media.GradientStop(System.Windows.Media.Color.FromArgb(0, col2.R, col2.G, col2.B), 1));
                seriesCollection.Add(new LiveCharts.Wpf.LineSeries
                {
                    Title = seriesTitle2,
                    Values = values2,
                    PointGeometrySize = 6,
                    LineSmoothness = 0.75,
                    StrokeThickness = 3,
                    Stroke = new System.Windows.Media.SolidColorBrush(col2),
                    Fill = brush2
                });
            }";
            
        cs = Regex.Replace(cs, lineSeriesPattern, newLineSeries);

        // 3. Colors
        cs = cs.Replace("\"#3B82F6\"", "\"#4F46E5\"");
        cs = cs.Replace("\"#0EA5E9\"", "\"#06B6D4\"");
        cs = cs.Replace("MaxRowHeigth = 25", "MaxRowHeigth = 30, RowPadding = 2");
        cs = cs.Replace("\"#6366F1\"", "\"#F59E0B\"");
        cs = cs.Replace("MaxColumnWidth = 40", "MaxColumnWidth = 45, ColumnPadding = 2");

        File.WriteAllText(path, cs);
        Console.WriteLine("C# updated.");
    }
}
