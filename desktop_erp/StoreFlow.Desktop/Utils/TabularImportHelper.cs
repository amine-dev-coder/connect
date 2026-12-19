using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using ClosedXML.Excel;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Utils
{
    public static class TabularImportHelper
    {
        public static List<List<string>> ReadTabularRows(string filePath)
        {
            var ext = Path.GetExtension(filePath)?.ToLowerInvariant();
            if (ext is ".csv" or ".txt")
            {
                var lines = ReadAllLinesAutoEncoding(filePath)
                    .Where(l => !string.IsNullOrWhiteSpace(l))
                    .ToList();
                if (lines.Count == 0) return new List<List<string>>();

                char delimiter = DetectCsvDelimiter(lines[0]);
                return lines.Select(l => ParseCsvLine(l, delimiter)).ToList();
            }

            var rows = new List<List<string>>();
            using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var workbook = new XLWorkbook(fs);
            var ws = workbook.Worksheets.FirstOrDefault();
            var used = ws?.RangeUsed();
            if (used == null) return rows;

            int firstCol = used.FirstColumn().ColumnNumber();
            int lastCol = used.LastColumn().ColumnNumber();
            int firstRow = used.FirstRow().RowNumber();
            int lastRow = used.LastRow().RowNumber();

            for (int r = firstRow; r <= lastRow; r++)
            {
                var rowVals = new List<string>(lastCol - firstCol + 1);
                for (int c = firstCol; c <= lastCol; c++)
                {
                    var cell = ws!.Cell(r, c);
                    string text = cell.DataType == XLDataType.Number
                        ? Convert.ToDecimal(cell.GetDouble()).ToString(CultureInfo.InvariantCulture)
                        : cell.GetFormattedString().Trim();
                    rowVals.Add(text);
                }
                if (rowVals.Any(v => !string.IsNullOrWhiteSpace(v)))
                {
                    rows.Add(rowVals);
                }
            }

            return rows;
        }

        public static string EscapeCsv(string value)
        {
            if (string.IsNullOrEmpty(value)) return string.Empty;
            if (value.Contains(';') || value.Contains('"') || value.Contains('\n') || value.Contains('\r'))
            {
                return $"\"{value.Replace("\"", "\"\"")}\"";
            }
            return value;
        }

        public static string[] ReadAllLinesAutoEncoding(string path)
        {
            var bytes = File.ReadAllBytes(path);
            try
            {
                var utf8Strict = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);
                var text = utf8Strict.GetString(bytes);
                if (text.Length > 0 && text[0] == '\uFEFF') text = text[1..];
                return text.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
            }
            catch
            {
                var text = Encoding.Latin1.GetString(bytes);
                return text.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.None);
            }
        }

        public static char DetectCsvDelimiter(string headerLine)
        {
            int semi = headerLine.Count(ch => ch == ';');
            int comma = headerLine.Count(ch => ch == ',');
            int tab = headerLine.Count(ch => ch == '\t');
            if (tab > semi && tab > comma) return '\t';
            return semi >= comma ? ';' : ',';
        }

        public static List<string> ParseCsvLine(string line, char delimiter)
        {
            var result = new List<string>();
            if (line == null) return result;

            var sb = new StringBuilder();
            bool inQuotes = false;

            for (int i = 0; i < line.Length; i++)
            {
                char c = line[i];
                if (inQuotes)
                {
                    if (c == '"')
                    {
                        if (i + 1 < line.Length && line[i + 1] == '"')
                        {
                            sb.Append('"');
                            i++;
                        }
                        else
                        {
                            inQuotes = false;
                        }
                    }
                    else
                    {
                        sb.Append(c);
                    }
                }
                else
                {
                    if (c == '"')
                    {
                        inQuotes = true;
                    }
                    else if (c == delimiter)
                    {
                        result.Add(sb.ToString().Trim());
                        sb.Clear();
                    }
                    else
                    {
                        sb.Append(c);
                    }
                }
            }
            result.Add(sb.ToString().Trim());
            return result;
        }

        public static Dictionary<string, int> MapPartyCsvColumns(List<string> headers)
        {
            var map = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < headers.Count; i++)
            {
                string h = NormalizeToken(headers[i]);
                if (h is "nom" or "name" or "client" or "fournisseur" or "nomclient" or "nomfournisseur" or "nomcomplet" or "raisonsociale" or "nomdelentreprise" or "entreprise")
                    map.TryAdd("name", i);
                else if (h is "contact" or "nomcontact" or "nomdecontact" or "nomducontact" or "contactname")
                    map.TryAdd("contact", i);
                else if (h is "telephone" or "tel" or "phone" or "mobile" or "gsm" or "numerodetelephone" or "numero")
                    map.TryAdd("phone", i);
                else if (h is "email" or "mail" or "courriel" or "adresseemail")
                    map.TryAdd("email", i);
                else if (h is "rc" or "registrecommercial" or "nregistrecommercial")
                    map.TryAdd("rc", i);
                else if (h is "nif" or "idfiscal")
                    map.TryAdd("nif", i);
                else if (h is "adresse" or "address" or "rue" or "localisation")
                    map.TryAdd("address", i);
                else if (h is "wilaya" or "wilayaid" or "province")
                    map.TryAdd("wilaya", i);
                else if (h is "commune" or "communeid" or "ville")
                    map.TryAdd("commune", i);
                else if (h is "soldedzd" or "solde" or "dette" or "totaldebt" or "soldeinitial" or "balance")
                    map.TryAdd("debt", i);
            }
            return map;
        }

        public static string GetCell(List<string> cols, int index)
            => index >= 0 && index < cols.Count ? cols[index].Trim() : string.Empty;

        public static string NormalizeToken(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return string.Empty;
            var decomposed = raw.Trim().Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder();
            foreach (char c in decomposed)
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark) continue;
                if (char.IsLetterOrDigit(c)) sb.Append(char.ToLowerInvariant(c));
            }
            return sb.ToString();
        }

        public static string NormalizePhone(string? phone)
        {
            if (string.IsNullOrWhiteSpace(phone)) return string.Empty;
            return new string(phone.Where(char.IsDigit).ToArray());
        }

        public static int? ResolveWilayaId(string raw, List<Wilaya> wilayas)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            if (int.TryParse(raw.Trim(), out int id) && wilayas.Any(w => w.WilayaId == id)) return id;

            string token = NormalizeToken(raw);
            var match = wilayas.FirstOrDefault(w =>
                NormalizeToken(w.WilayaNameLatin ?? string.Empty) == token ||
                NormalizeToken(w.WilayaNameArabic ?? string.Empty) == token);
            return match?.WilayaId;
        }

        public static int? ResolveCommuneId(string raw, List<Commune> communes)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            if (int.TryParse(raw.Trim(), out int id) && communes.Any(c => c.CommuneId == id)) return id;

            string token = NormalizeToken(raw);
            var match = communes.FirstOrDefault(c =>
                NormalizeToken(c.CommuneNameLatin ?? string.Empty) == token ||
                NormalizeToken(c.CommuneNameArabic ?? string.Empty) == token);
            return match?.CommuneId;
        }

        public static decimal ParseFlexibleDecimal(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return 0m;
            string cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                                .Replace("DZD", "", StringComparison.OrdinalIgnoreCase)
                                .Replace("\u00A0", "")
                                .Replace(" ", "")
                                .Trim();
            if (string.IsNullOrEmpty(cleaned)) return 0m;

            if (cleaned.Contains(',') && !cleaned.Contains('.'))
            {
                cleaned = cleaned.Replace(',', '.');
            }
            else if (cleaned.Contains(',') && cleaned.Contains('.'))
            {
                int lastDot = cleaned.LastIndexOf('.');
                int lastComma = cleaned.LastIndexOf(',');
                cleaned = lastComma > lastDot
                    ? cleaned.Replace(".", "").Replace(',', '.')
                    : cleaned.Replace(",", "");
            }

            return decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out var val) ? Math.Round(val, 2) : 0m;
        }

        public static string ExtractReadableError(Exception ex)
        {
            var raw = ex.Message?.Trim() ?? "Erreur inconnue.";
            if (raw.StartsWith("{"))
            {
                try
                {
                    var obj = Newtonsoft.Json.Linq.JObject.Parse(raw);
                    var msg = obj.Value<string?>("message");
                    if (!string.IsNullOrWhiteSpace(msg)) return msg;
                }
                catch { }
            }
            return raw;
        }

        public static void ExportPartyStatementToExcel(
            string filePath,
            bool isSupplier,
            Profile party,
            IEnumerable<TransactionWithParty> activeTransactions)
        {
            using var workbook = new XLWorkbook();
            string sheetName = isSupplier ? "Relevé Fournisseur" : "Relevé Client";
            string titlePrefix = isSupplier ? "RELEVÉ DE COMPTE FOURNISSEUR" : "RELEVÉ DE COMPTE CLIENT";
            var ws = workbook.Worksheets.Add(sheetName);

            ws.Cell(1, 1).Value = $"{titlePrefix} — {party.Name}";
            ws.Cell(1, 1).Style.Font.Bold = true;
            ws.Cell(1, 1).Style.Font.FontSize = 13;

            string infoLine = $"Tél : {party.DisplayPhone}  |  Adresse : {party.DisplayAddress}  |  Solde Actuel : {party.TotalDebt ?? 0m:N2} DA";
            if (isSupplier && (!string.IsNullOrWhiteSpace(party.RC) || !string.IsNullOrWhiteSpace(party.NIF)))
            {
                infoLine += $"  |  RC : {party.DisplayRC}  |  NIF : {party.DisplayNIF}";
            }
            ws.Cell(2, 1).Value = infoLine;
            ws.Cell(2, 1).Style.Font.FontColor = XLColor.FromHtml("#475569");

            string[] headers = { "Date", "N° Pièce", "Type", "Mode / Opérateur", "Total (DZD)", "Payé (DZD)", "Dette Avant (DZD)", "Dette Après (DZD)", "Notes" };
            for (int c = 1; c <= headers.Length; c++)
            {
                var cell = ws.Cell(4, c);
                cell.Value = headers[c - 1];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
            }
            ws.Row(4).Height = 22;

            int r = 5;
            foreach (var tx in activeTransactions.Where(t => !t.IsCancelled).OrderByDescending(t => t.CreatedAt))
            {
                string actor = tx.DisplayDriverOrCreator;
                string meta = !string.IsNullOrWhiteSpace(tx.PaymentMethod)
                    ? tx.DisplayPaymentMethod + (actor != "—" ? $" ({actor})" : string.Empty)
                    : actor;

                ws.Cell(r, 1).Value = tx.LocalCreatedAt.ToString("dd/MM/yyyy HH:mm");
                ws.Cell(r, 2).Value = tx.DisplayReference;
                ws.Cell(r, 3).Value = tx.DisplayCategoryLabel;
                ws.Cell(r, 4).Value = meta;

                for (int colIdx = 5; colIdx <= 8; colIdx++)
                {
                    ws.Cell(r, colIdx).Style.NumberFormat.Format = "#,##0.00";
                    ws.Cell(r, colIdx).Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Right;
                }
                ws.Cell(r, 5).Value = tx.TotalAmount;
                ws.Cell(r, 6).Value = tx.AmountPaid;
                ws.Cell(r, 7).Value = tx.DebtBefore;
                ws.Cell(r, 8).Value = tx.DebtAfter;
                ws.Cell(r, 9).Value = tx.Notes ?? string.Empty;
                r++;
            }

            ws.SheetView.FreezeRows(4);
            try { ws.Columns(1, headers.Length).AdjustToContents(1, 50); } catch { }
            workbook.SaveAs(filePath);
        }
    }
}
