using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using ClosedXML.Excel;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class BackupExportService : IBackupExportService
    {
        private static readonly HashSet<string> TextPreserveColumns = new(StringComparer.OrdinalIgnoreCase)
        {
            "id", "party_id", "driver_id", "created_by", "user_id",
            "product_id", "transaction_id", "parent_transaction_id",
            "original_transaction_id", "original_transaction_item_id",
            "pre_order_id", "converted_transaction_id", "order_id",
            "register_id", "cash_register_id", "expense_category_id",
            "linked_transaction_id", "category_id", "target_id",
            "phone", "barcode", "reference", "product_reference",
            "rc", "nif", "nis", "ai"
        };

        private static readonly (string JsonKey, string SheetName)[] SheetOrder =
        {
            ("profiles", "Profiles"),
            ("products", "Products"),
            ("categories", "Categories"),
            ("transactions", "Transactions"),
            ("transaction_items", "Transaction_Items"),
            ("inventory_batches", "Inventory_Batches"),
            ("inventory_consumptions", "Inventory_Consumptions"),
            ("cash_registers", "Cash_Registers"),
            ("cash_transactions", "Cash_Transactions"),
            ("cash_register_audit_log", "Cash_Audit_Log"),
            ("pre_orders", "Pre_Orders"),
            ("pre_order_items", "Pre_Order_Items"),
            ("expense_categories", "Expense_Categories"),
            ("kpi_targets", "KPI_Targets"),
            ("collection_reminders", "Collection_Reminders"),
            ("transaction_logs", "Transaction_Logs"),
            ("company_settings", "Company_Settings"),
            ("orders", "Orders"),
            ("wilayas", "Wilayas"),
            ("communes", "Communes")
        };

        private readonly SupabaseService _supabaseService;

        public BackupExportService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<ExcelBackupExportResult> ExportFullExcelSnapshotAsync(string destinationFilePath, CancellationToken cancellationToken = default)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(destinationFilePath);
            cancellationToken.ThrowIfCancellationRequested();

            var response = await _supabaseService.Client.Rpc("get_admin_excel_backup_snapshot", null);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                throw new InvalidOperationException("Le serveur a retourné un snapshot vide.");

            var root = JObject.Parse(response.Content);
            var tablesObj = root["tables"] as JObject
                ?? throw new InvalidOperationException("Format de snapshot invalide (clé 'tables' manquante).");

            string exportedAt = root.Value<string>("exported_at_algiers")
                ?? AlgiersTimeHelper.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);

            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(destinationFilePath))!);

            int tableCount = 0;
            int totalRows = 0;

            using var wb = new XLWorkbook();
            var metaWs = wb.Worksheets.Add("_METADATA");
            metaWs.Cell(1, 1).Value = "CONNECT — Snapshot Excel Complet";
            metaWs.Cell(1, 1).Style.Font.Bold = true;
            metaWs.Cell(1, 1).Style.Font.FontSize = 13;
            metaWs.Cell(2, 1).Value = "Exporté le (Africa/Algiers)";
            metaWs.Cell(2, 2).Value = exportedAt;

            metaWs.Cell(4, 1).Value = "Table / Onglet";
            metaWs.Cell(4, 2).Value = "Nombre de lignes";
            metaWs.Range(4, 1, 4, 2).Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
            metaWs.Range(4, 1, 4, 2).Style.Font.FontColor = XLColor.White;
            metaWs.Range(4, 1, 4, 2).Style.Font.Bold = true;

            int metaRow = 5;

            foreach (var (jsonKey, sheetName) in SheetOrder)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var rowsArr = tablesObj[jsonKey] as JArray ?? new JArray();
                var ws = wb.Worksheets.Add(sheetName);
                tableCount++;
                totalRows += rowsArr.Count;

                metaWs.Cell(metaRow, 1).Value = sheetName;
                metaWs.Cell(metaRow, 2).Value = rowsArr.Count;
                metaRow++;

                var firstObj = rowsArr.OfType<JObject>().FirstOrDefault();
                if (firstObj == null)
                {
                    ws.Cell(1, 1).Value = "Aucune donnée";
                    continue;
                }

                var columns = firstObj.Properties().Select(p => p.Name).ToList();
                for (int c = 0; c < columns.Count; c++)
                {
                    var hdrCell = ws.Cell(1, c + 1);
                    hdrCell.Value = columns[c];
                    hdrCell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                    hdrCell.Style.Font.FontColor = XLColor.White;
                    hdrCell.Style.Font.Bold = true;
                }

                ws.SheetView.FreezeRows(1);

                int r = 2;
                foreach (var obj in rowsArr.OfType<JObject>())
                {
                    for (int c = 0; c < columns.Count; c++)
                    {
                        string colName = columns[c];
                        var cell = ws.Cell(r, c + 1);
                        WriteCell(cell, obj[colName], colName);
                    }
                    r++;
                }

                if (rowsArr.Count > 0)
                {
                    ws.Range(1, 1, rowsArr.Count + 1, columns.Count).SetAutoFilter();
                }

                ws.Columns(1, columns.Count).AdjustToContents(1, 50);
                for (int c = 1; c <= columns.Count; c++)
                {
                    if (ws.Column(c).Width > 48) ws.Column(c).Width = 48;
                    if (ws.Column(c).Width < 12) ws.Column(c).Width = 12;
                }
            }

            AppendBusinessSummary(metaWs, tablesObj, metaRow + 1);
            metaWs.Columns(1, 2).AdjustToContents();

            wb.SaveAs(destinationFilePath);

            return new ExcelBackupExportResult
            {
                FilePath = destinationFilePath,
                TableCount = tableCount,
                TotalRows = totalRows
            };
        }

        private static void WriteCell(IXLCell cell, JToken? token, string colName)
        {
            bool preserveAsText = TextPreserveColumns.Contains(colName);

            if (token == null || token.Type == JTokenType.Null || token.Type == JTokenType.Undefined)
            {
                cell.Value = string.Empty;
                if (preserveAsText) cell.Style.NumberFormat.Format = "@";
                return;
            }

            if (preserveAsText)
            {
                cell.Style.NumberFormat.Format = "@";
                cell.Value = token.Type == JTokenType.String ? token.Value<string>() ?? string.Empty : token.ToString();
                return;
            }

            switch (token.Type)
            {
                case JTokenType.Date:
                    cell.Value = AlgiersTimeHelper.ToAlgiersTime(token.Value<DateTime>());
                    cell.Style.DateFormat.Format = "dd/MM/yyyy HH:mm:ss";
                    break;
                case JTokenType.Integer:
                    cell.Value = token.Value<long>();
                    break;
                case JTokenType.Float:
                    cell.Value = token.Value<decimal>();
                    cell.Style.NumberFormat.Format = "#,##0.00";
                    break;
                case JTokenType.Boolean:
                    cell.Value = token.Value<bool>();
                    break;
                case JTokenType.Object:
                case JTokenType.Array:
                    cell.Style.NumberFormat.Format = "@";
                    cell.Value = token.ToString(Newtonsoft.Json.Formatting.None);
                    break;
                default:
                    string s = token.Value<string>() ?? string.Empty;
                    if (DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var parsedDt) &&
                        (colName.EndsWith("_at", StringComparison.OrdinalIgnoreCase) || colName == "timestamp"))
                    {
                        cell.Value = AlgiersTimeHelper.ToAlgiersTime(parsedDt);
                        cell.Style.DateFormat.Format = "dd/MM/yyyy HH:mm:ss";
                    }
                    else
                    {
                        cell.Value = s;
                    }
                    break;
            }
        }

        private static void AppendBusinessSummary(IXLWorksheet metaWs, JObject tablesObj, int startRow)
        {
            var profiles = (tablesObj["profiles"] as JArray)?.OfType<JObject>().ToList() ?? new();
            var products = (tablesObj["products"] as JArray)?.OfType<JObject>().ToList() ?? new();
            var batches = (tablesObj["inventory_batches"] as JArray)?.OfType<JObject>().ToList() ?? new();

            int customerCount = profiles.Count(p => string.Equals(p.Value<string>("role"), "customer", StringComparison.OrdinalIgnoreCase));
            decimal customerDebt = profiles
                .Where(p => string.Equals(p.Value<string>("role"), "customer", StringComparison.OrdinalIgnoreCase))
                .Sum(p => p.Value<decimal?>("total_debt") ?? 0m);

            int supplierCount = profiles.Count(p => string.Equals(p.Value<string>("role"), "supplier", StringComparison.OrdinalIgnoreCase));
            decimal supplierDebt = profiles
                .Where(p => string.Equals(p.Value<string>("role"), "supplier", StringComparison.OrdinalIgnoreCase))
                .Sum(p => p.Value<decimal?>("total_debt") ?? 0m);

            decimal fifoValue = batches
                .Where(b => (b.Value<int?>("remaining_quantity") ?? 0) > 0)
                .Sum(b => (b.Value<int?>("remaining_quantity") ?? 0) * (b.Value<decimal?>("unit_cost") ?? 0m));

            metaWs.Cell(startRow, 1).Value = "Résumé Financier Rapide";
            metaWs.Cell(startRow, 2).Value = "Valeur";
            metaWs.Range(startRow, 1, startRow, 2).Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
            metaWs.Range(startRow, 1, startRow, 2).Style.Font.FontColor = XLColor.White;
            metaWs.Range(startRow, 1, startRow, 2).Style.Font.Bold = true;

            void AddKpi(int row, string label, object val, string? numFmt = null)
            {
                metaWs.Cell(row, 1).Value = label;
                metaWs.Cell(row, 2).Value = XLCellValue.FromObject(val);
                if (!string.IsNullOrEmpty(numFmt))
                    metaWs.Cell(row, 2).Style.NumberFormat.Format = numFmt;
            }

            AddKpi(startRow + 1, "Clients (Nombre)", customerCount);
            AddKpi(startRow + 2, "Total Créances Clients (DA)", customerDebt, "#,##0.00");
            AddKpi(startRow + 3, "Fournisseurs (Nombre)", supplierCount);
            AddKpi(startRow + 4, "Total Dettes Fournisseurs (DA)", supplierDebt, "#,##0.00");
            AddKpi(startRow + 5, "Produits au Catalogue", products.Count);
            AddKpi(startRow + 6, "Valorisation Stock FIFO (DA)", fifoValue, "#,##0.00");
        }
    }
}
