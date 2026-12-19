using System;
using System.Collections.Generic;
using ClosedXML.Excel;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public static class DebtExcelExporter
    {
        public static void BuildWorkbook(
            string filePath,
            bool isClientContext,
            List<DebtorWorkspaceItemDto> parties)
        {
            using var workbook = new XLWorkbook();

            var partyLabel = isClientContext ? "Client" : "Fournisseur";
            var s1 = workbook.Worksheets.Add(isClientContext ? "Creances_Clients" : "Dettes_Fournisseurs");

            string[] h1 =
            {
                partyLabel, "Téléphone", "Wilaya", "Nb Factures Impayées",
                "Retard Max (Jours)", "Solde Compte (DA)", "Factures Ouvertes (DA)",
                "Écart Réconcil. (DA)", "Dernier Règlement"
            };

            for (int c = 0; c < h1.Length; c++)
            {
                var cell = s1.Cell(1, c + 1);
                cell.Value = h1[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c is >= 3 and <= 7 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r1 = 2;
            decimal sumDebt = 0m, sumInv = 0m;
            int sumCount = 0;

            foreach (var p in parties)
            {
                s1.Cell(r1, 1).Value = p.Name;
                s1.Cell(r1, 2).Value = p.Phone ?? "—";
                s1.Cell(r1, 3).Value = string.IsNullOrWhiteSpace(p.WilayaName) ? "—" : p.WilayaName;
                s1.Cell(r1, 4).Value = p.OpenInvoicesCount;
                s1.Cell(r1, 5).Value = p.MaxAgeDays;
                s1.Cell(r1, 6).Value = (double)p.TotalDebt;
                s1.Cell(r1, 6).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 7).Value = (double)p.ReconciledOpenInvoicesTotal;
                s1.Cell(r1, 7).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 8).Value = (double)p.ReconciliationDelta;
                s1.Cell(r1, 8).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 9).Value = p.LastPaymentDisplay;

                sumCount += p.OpenInvoicesCount;
                sumDebt += p.TotalDebt;
                sumInv += p.ReconciledOpenInvoicesTotal;
                r1++;
            }

            s1.Cell(r1, 1).Value = $"TOTAL ({parties.Count} {partyLabel.ToLowerInvariant()}(s))";
            s1.Cell(r1, 4).Value = sumCount;
            s1.Cell(r1, 6).Value = (double)Math.Round(sumDebt, 2);
            s1.Cell(r1, 6).Style.NumberFormat.Format = "#,##0.00";
            s1.Cell(r1, 7).Value = (double)Math.Round(sumInv, 2);
            s1.Cell(r1, 7).Style.NumberFormat.Format = "#,##0.00";
            s1.Range(r1, 1, r1, h1.Length).Style.Font.Bold = true;
            s1.Range(r1, 1, r1, h1.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s1.SheetView.FreezeRows(1);
            s1.Columns().AdjustToContents();

            // Sheet 2: Open Unpaid Invoices Detail
            var s2 = workbook.Worksheets.Add("Factures_Impayees");
            string[] h2 =
            {
                partyLabel, "Réf. Facture", "Date", "Âge (Jours)", "Opérateur",
                "Montant Facture (DA)", "Déjà Payé (DA)", "Reste à Payer (DA)"
            };

            for (int c = 0; c < h2.Length; c++)
            {
                var cell = s2.Cell(1, c + 1);
                cell.Value = h2[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c is 3 or >= 5 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r2 = 2;
            decimal sumOrig = 0m, sumPaid = 0m, sumRem = 0m;
            foreach (var p in parties)
            {
                foreach (var inv in p.OpenInvoices)
                {
                    s2.Cell(r2, 1).Value = p.Name;
                    s2.Cell(r2, 2).Value = inv.DocRef;
                    s2.Cell(r2, 3).Value = inv.LocalCreatedAt;
                    s2.Cell(r2, 3).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                    s2.Cell(r2, 4).Value = inv.AgeDays;
                    s2.Cell(r2, 5).Value = inv.DriverName;
                    s2.Cell(r2, 6).Value = (double)inv.TotalAmount;
                    s2.Cell(r2, 6).Style.NumberFormat.Format = "#,##0.00";
                    s2.Cell(r2, 7).Value = (double)inv.AmountPaid;
                    s2.Cell(r2, 7).Style.NumberFormat.Format = "#,##0.00";
                    s2.Cell(r2, 8).Value = (double)inv.RemainingAmount;
                    s2.Cell(r2, 8).Style.NumberFormat.Format = "#,##0.00";

                    sumOrig += inv.TotalAmount;
                    sumPaid += inv.AmountPaid;
                    sumRem += inv.RemainingAmount;
                    r2++;
                }
            }

            s2.Cell(r2, 1).Value = "TOTAL IMPAYÉES";
            s2.Cell(r2, 6).Value = (double)Math.Round(sumOrig, 2);
            s2.Cell(r2, 6).Style.NumberFormat.Format = "#,##0.00";
            s2.Cell(r2, 7).Value = (double)Math.Round(sumPaid, 2);
            s2.Cell(r2, 7).Style.NumberFormat.Format = "#,##0.00";
            s2.Cell(r2, 8).Value = (double)Math.Round(sumRem, 2);
            s2.Cell(r2, 8).Style.NumberFormat.Format = "#,##0.00";
            s2.Range(r2, 1, r2, h2.Length).Style.Font.Bold = true;
            s2.Range(r2, 1, r2, h2.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s2.SheetView.FreezeRows(1);
            s2.Columns().AdjustToContents();

            workbook.SaveAs(filePath);
        }
    }
}
