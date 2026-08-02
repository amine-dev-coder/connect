import sys
import re

file_path = r'd:\dev1\my app TEST\desktop_erp\StoreFlow.Desktop\ViewModels\DashboardViewModel.cs'

with open(file_path, 'r', encoding='utf-8') as f:
    content = f.read()

# Helper Method to Insert
helper_method = """
        private (SeriesCollection series, string[] labels) BuildLineSeries(System.Text.Json.JsonElement lineChart, string interval, DateTime sDate, DateTime eDate, string valueProp1, string valueProp2, string seriesTitle1, string seriesTitle2, string color1, string color2)
        {
            var values1 = new ChartValues<decimal>();
            var values2 = new ChartValues<decimal>();
            var labelsList = new List<string>();

            var dataMap = new Dictionary<string, (decimal v1, decimal v2)>();
            if (lineChart.ValueKind == System.Text.Json.JsonValueKind.Array)
            {
                foreach (var element in lineChart.EnumerateArray())
                {
                    var dateStr = element.GetProperty("date").GetString();
                    
                    decimal v1 = 0m;
                    if (element.TryGetProperty(valueProp1, out var prop1))
                    {
                        v1 = prop1.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop1.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop1.GetDecimal();
                    }

                    decimal v2 = 0m;
                    if (!string.IsNullOrEmpty(valueProp2) && element.TryGetProperty(valueProp2, out var prop2))
                    {
                        v2 = prop2.ValueKind == System.Text.Json.JsonValueKind.String 
                            ? (decimal.TryParse(prop2.GetString(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : 0m) 
                            : prop2.GetDecimal();
                    }

                    if (DateTime.TryParse(dateStr, out DateTime dt))
                    {
                        string key = "";
                        if (interval == "hour") key = dt.ToString("yyyy-MM-dd HH:00");
                        else if (interval == "month") key = dt.ToString("yyyy-MM");
                        else key = dt.ToString("yyyy-MM-dd");
                        dataMap[key] = (v1, v2);
                    }
                }
            }

            if (interval == "hour")
            {
                for (DateTime d = sDate; d <= eDate.AddDays(1).AddTicks(-1); d = d.AddHours(1))
                {
                    string key = d.ToString("yyyy-MM-dd HH:00");
                    labelsList.Add(d.ToString("HH:mm"));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                }
            }
            else if (interval == "month")
            {
                DateTime current = new DateTime(sDate.Year, sDate.Month, 1);
                DateTime endM = new DateTime(eDate.Year, eDate.Month, 1);
                while (current <= endM)
                {
                    string key = current.ToString("yyyy-MM");
                    labelsList.Add(current.ToString("MMM yyyy", new System.Globalization.CultureInfo("fr-FR")));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                    current = current.AddMonths(1);
                }
            }
            else // day
            {
                for (DateTime d = sDate; d <= eDate; d = d.AddDays(1))
                {
                    string key = d.ToString("yyyy-MM-dd");
                    labelsList.Add(d.ToString("dd MMM", new System.Globalization.CultureInfo("fr-FR")));
                    if (dataMap.TryGetValue(key, out var vals)) { values1.Add(vals.v1); values2.Add(vals.v2); }
                    else { values1.Add(0m); values2.Add(0m); }
                }
            }

            var seriesCollection = new SeriesCollection();
            
            var col1 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color1);
            seriesCollection.Add(new LineSeries
            {
                Title = seriesTitle1,
                Values = values1,
                PointGeometrySize = 8,
                LineSmoothness = 0.6,
                StrokeThickness = 3,
                Stroke = new System.Windows.Media.SolidColorBrush(col1),
                Fill = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(60, col1.R, col1.G, col1.B))
            });

            if (!string.IsNullOrEmpty(valueProp2))
            {
                var col2 = (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color2);
                seriesCollection.Add(new LineSeries
                {
                    Title = seriesTitle2,
                    Values = values2,
                    PointGeometrySize = 8,
                    LineSmoothness = 0.6,
                    StrokeThickness = 3,
                    Stroke = new System.Windows.Media.SolidColorBrush(col2),
                    Fill = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromArgb(60, col2.R, col2.G, col2.B))
                });
            }

            return (seriesCollection, labelsList.ToArray());
        }
"""

new_update_method = """
        private async Task UpdateBiAnalyticsAsync()
        {
            try
            {
                var dateRange = GetCurrentDateRange();
                string startDate = dateRange.StartDate;
                string endDate = dateRange.EndDate;
                string interval = dateRange.Interval;

                // Adaptive filters logic will go here in Phase 3. For now, pass null or default.
                var parameters = new Dictionary<string, object>
                {
                    { "p_start_date", startDate },
                    { "p_end_date", endDate },
                    { "p_interval", interval }
                };

                // Add adaptive filters if selected (Phase 1 RPC accepts UUIDs)
                if (SelectedCustomer != null && !string.IsNullOrEmpty(SelectedCustomer.Id)) parameters.Add("p_target_client_id", SelectedCustomer.Id);
                // In Phase 3 we will add supplier and account bindings.

                var response = await _supabaseService.Client.Rpc("get_360_bi_analytics", parameters);
                if (response.Content != null)
                {
                    try { System.IO.File.WriteAllText(System.IO.Path.Combine(System.IO.Path.GetTempPath(), "bi_360_response.txt"), response.Content); } catch {}
                    var doc = System.Text.Json.JsonDocument.Parse(response.Content);
                    var root = doc.RootElement;

                    DateTime sDate = DateTime.Parse(startDate);
                    DateTime eDate = DateTime.Parse(endDate);

                    // 1. Sales
                    if (root.TryGetProperty("sales", out var salesElem))
                    {
                        var res = BuildLineSeries(salesElem.GetProperty("line_chart"), interval, sDate, eDate, "revenue", "profit", "Sales Revenue", "FIFO Net Profit", "#3B82F6", "#10B981");
                        _salesSeriesCache = res.series;
                        _salesLabelsCache = res.labels;
                    }

                    // 2. Purchases
                    if (root.TryGetProperty("purchases", out var purchasesElem))
                    {
                        var res = BuildLineSeries(purchasesElem.GetProperty("line_chart"), interval, sDate, eDate, "cost", null, "Volume des Achats", null, "#F59E0B", null);
                        _purchasesSeriesCache = res.series;
                        _purchasesLabelsCache = res.labels;
                    }

                    // 3. Liquidity
                    if (root.TryGetProperty("liquidity", out var liquidityElem))
                    {
                        var res = BuildLineSeries(liquidityElem.GetProperty("line_chart"), interval, sDate, eDate, "balance", null, "Liquidité Totale", null, "#14B8A6", null);
                        _liquiditySeriesCache = res.series;
                        _liquidityLabelsCache = res.labels;
                    }

                    // 4. Stock
                    if (root.TryGetProperty("stock", out var stockElem))
                    {
                        var res = BuildLineSeries(stockElem.GetProperty("line_chart"), interval, sDate, eDate, "stock_value", null, "Valeur du Stock", null, "#8B5CF6", null);
                        _stockSeriesCache = res.series;
                        _stockLabelsCache = res.labels;
                    }

                    // 5. Expenses
                    if (root.TryGetProperty("expenses", out var expensesElem))
                    {
                        var res = BuildLineSeries(expensesElem.GetProperty("line_chart"), interval, sDate, eDate, "expense_cost", null, "Dépenses", null, "#EF4444", null);
                        _expensesSeriesCache = res.series;
                        _expensesLabelsCache = res.labels;
                    }

                    // 6. Debts
                    if (root.TryGetProperty("debts", out var debtsElem))
                    {
                        var res = BuildLineSeries(debtsElem.GetProperty("line_chart"), interval, sDate, eDate, "debt_amount", null, "Créances / Dettes", null, "#EC4899", null);
                        _debtsSeriesCache = res.series;
                        _debtsLabelsCache = res.labels;
                    }

                    // Trigger the instant context swap to render the active one
                    System.Windows.Application.Current.Dispatcher.Invoke(() =>
                    {
                        SelectContext(ActiveContext);
                    });
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"BI Analytics error: {ex.Message}");
                try { System.IO.File.WriteAllText(System.IO.Path.Combine(System.IO.Path.GetTempPath(), "bi_error.txt"), ex.ToString()); } catch {}
            }
        }
"""

# Regex to find and replace UpdateBiAnalyticsAsync
pattern = r'private async Task UpdateBiAnalyticsAsync\(\).*?^        }'
new_content = re.sub(pattern, helper_method.lstrip() + "\n" + new_update_method.lstrip(), content, flags=re.DOTALL | re.MULTILINE)

with open(file_path, 'w', encoding='utf-8') as f:
    f.write(new_content)

print("Refactored DashboardViewModel.cs successfully.")
