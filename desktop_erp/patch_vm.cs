using System;
using System.IO;
using System.Text.RegularExpressions;

class Program
{
    static void Main()
    {
        string path = @""D:\dev1\my app TEST\desktop_erp\StoreFlow.Desktop\ViewModels\DashboardViewModel.cs"";
        string cs = File.ReadAllText(path);

        // 1. Fix the custom period string
        cs = cs.Replace(""P?riode Personnalis?e"", ""Période Personnalisée"");

        // 2. Add Modal Properties
        string newProps = @""
        [ObservableProperty]
        private bool _isTopProductsModalOpen;

        [ObservableProperty]
        private SeriesCollection _expandedTopProductsSeries;

        [ObservableProperty]
        private string[] _expandedTopProductsLabels;

        [ObservableProperty]
        private double _expandedTopProductsChartHeight = 400;

        [RelayCommand]
        private void OpenTopProductsModal() => IsTopProductsModalOpen = true;

        [RelayCommand]
        private void CloseTopProductsModal() => IsTopProductsModalOpen = false;
"";
        cs = Regex.Replace(cs, @"(private string\[\] _topClientsLabels;)", ""\n"" + newProps);

        // 3. Modify BuildTopProductsSeries signature and logic
        cs = cs.Replace(""private (SeriesCollection series, string[] labels) BuildTopProductsSeries(System.Text.Json.JsonElement topProductsNode)"", ""private (SeriesCollection series, string[] labels) BuildTopProductsSeries(System.Text.Json.JsonElement topProductsNode, int? limit = null)"");
        
        string oldElementLogic = @""var elements = topProductsNode.EnumerateArray().ToList();
                elements.Reverse();"";
        string newElementLogic = @""var elements = topProductsNode.EnumerateArray().ToList();
                if (limit.HasValue) elements = elements.Take(limit.Value).ToList();
                elements.Reverse();"";
        cs = cs.Replace(oldElementLogic, newElementLogic);

        // 4. Update the calls in UpdateBiAnalyticsAsync
        string oldCall = @""var topProducts = BuildTopProductsSeries(root.GetProperty(""""top_products""""));"";
        string newCall = @""var topProducts = BuildTopProductsSeries(root.GetProperty(""""top_products""""), 5);
                    var allTopProducts = BuildTopProductsSeries(root.GetProperty(""""top_products""""), null);"";
        cs = cs.Replace(oldCall, newCall);

        string oldSetters = @""TopProductsSeries = topProducts.series;
                        TopProductsLabels = topProducts.labels;"";
        string newSetters = @""TopProductsSeries = topProducts.series;
                        TopProductsLabels = topProducts.labels;
                        ExpandedTopProductsSeries = allTopProducts.series;
                        ExpandedTopProductsLabels = allTopProducts.labels;
                        ExpandedTopProductsChartHeight = Math.Max(400, ExpandedTopProductsLabels.Length * 35);"";
        cs = cs.Replace(oldSetters, newSetters);

        // 5. Update initialization in UpdateBiAnalyticsAsync
        string oldInit = @""TopProductsSeries = new SeriesCollection();
                    TopProductsLabels = new string[0];"";
        string newInit = @""TopProductsSeries = new SeriesCollection();
                    TopProductsLabels = new string[0];
                    ExpandedTopProductsSeries = new SeriesCollection();
                    ExpandedTopProductsLabels = new string[0];"";
        cs = cs.Replace(oldInit, newInit);

        File.WriteAllText(path, cs);
    }
}
