using System;
using System.Collections.Generic;
using System.Linq;
using ClosedXML.Excel;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public static class PreOrderExcelExporter
    {
        public static void BuildWorkbook(
            string filePath,
            string summarySheetName,
            string partyColumnHeader,
            string docTitleLabel,
            List<PreOrder> docs)
        {
            using var workbook = new XLWorkbook();

            // Sheet 1: Document Summary
            var s1 = workbook.Worksheets.Add(summarySheetName);
            string[] h1 =
            {
                "Référence", "Date", partyColumnHeader, "Téléphone", "Statut",
                "Expiré ?", "Validité", "Nb Articles", "Sous-total (DA)", "Remise (DA)",
                "Total Net (DA)", "Pièce Liée", "Notes"
            };

            for (int c = 0; c < h1.Length; c++)
            {
                var cell = s1.Cell(1, c + 1);
                cell.Value = h1[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c is >= 7 and <= 10 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r1 = 2;
            decimal sumSub = 0m, sumDisc = 0m, sumNet = 0m;
            foreach (var d in docs)
            {
                decimal sub = Math.Round(d.TotalAmount + d.Discount, 2);
                s1.Cell(r1, 1).Value = d.ShortId;
                s1.Cell(r1, 2).Value = d.LocalCreatedAt;
                s1.Cell(r1, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                s1.Cell(r1, 3).Value = d.PartyName ?? "-";
                s1.Cell(r1, 4).Value = d.PartyPhone ?? "-";
                s1.Cell(r1, 5).Value = d.Status ?? "Brouillon";
                s1.Cell(r1, 6).Value = d.IsExpired ? "Oui" : "Non";
                s1.Cell(r1, 7).Value = d.DisplayValidUntil;
                s1.Cell(r1, 8).Value = d.DisplayItemsCount;
                s1.Cell(r1, 9).Value = (double)sub;
                s1.Cell(r1, 9).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 10).Value = (double)d.Discount;
                s1.Cell(r1, 10).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 11).Value = (double)d.TotalAmount;
                s1.Cell(r1, 11).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 12).Value = d.ConvertedDocRef ?? "—";
                s1.Cell(r1, 13).Value = d.Notes ?? "";

                sumSub += sub;
                sumDisc += d.Discount;
                sumNet += d.TotalAmount;
                r1++;
            }

            s1.Cell(r1, 1).Value = $"TOTAL ({docs.Count} {docTitleLabel})";
            s1.Cell(r1, 1).Style.Font.Bold = true;
            s1.Cell(r1, 9).Value = (double)Math.Round(sumSub, 2);
            s1.Cell(r1, 9).Style.NumberFormat.Format = "#,##0.00";
            s1.Cell(r1, 10).Value = (double)Math.Round(sumDisc, 2);
            s1.Cell(r1, 10).Style.NumberFormat.Format = "#,##0.00";
            s1.Cell(r1, 11).Value = (double)Math.Round(sumNet, 2);
            s1.Cell(r1, 11).Style.NumberFormat.Format = "#,##0.00";
            s1.Range(r1, 1, r1, h1.Length).Style.Font.Bold = true;
            s1.Range(r1, 1, r1, h1.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s1.SheetView.FreezeRows(1);
            s1.Columns().AdjustToContents();

            // Sheet 2: Line Item Details
            var s2 = workbook.Worksheets.Add("Detail_Lignes_Produits");
            string[] h2 =
            {
                "Référence", "Date", partyColumnHeader, "Statut",
                "Réf. Produit", "Marque", "Désignation Produit",
                "Quantité", "Prix Unitaire (DA)", "Remise %", "Total Ligne (DA)"
            };

            for (int c = 0; c < h2.Length; c++)
            {
                var cell = s2.Cell(1, c + 1);
                cell.Value = h2[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c >= 7 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r2 = 2;
            decimal sumQty = 0m, sumLines = 0m;
            foreach (var d in docs)
            {
                if (d.Items == null || d.Items.Count == 0)
                {
                    s2.Cell(r2, 1).Value = d.ShortId;
                    s2.Cell(r2, 2).Value = d.LocalCreatedAt;
                    s2.Cell(r2, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                    s2.Cell(r2, 3).Value = d.PartyName ?? "-";
                    s2.Cell(r2, 4).Value = d.Status ?? "Brouillon";
                    s2.Cell(r2, 7).Value = "(Aucun détail article)";
                    r2++;
                    continue;
                }

                foreach (var it in d.Items)
                {
                    s2.Cell(r2, 1).Value = d.ShortId;
                    s2.Cell(r2, 2).Value = d.LocalCreatedAt;
                    s2.Cell(r2, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                    s2.Cell(r2, 3).Value = d.PartyName ?? "-";
                    s2.Cell(r2, 4).Value = d.Status ?? "Brouillon";
                    s2.Cell(r2, 5).Value = it.ProductReference ?? "—";
                    s2.Cell(r2, 6).Value = it.ProductBrand ?? "—";
                    s2.Cell(r2, 7).Value = it.ProductName ?? "-";
                    s2.Cell(r2, 8).Value = (double)it.Quantity;
                    s2.Cell(r2, 8).Style.NumberFormat.Format = "#,##0.##";
                    s2.Cell(r2, 9).Value = (double)it.UnitPrice;
                    s2.Cell(r2, 9).Style.NumberFormat.Format = "#,##0.00";
                    s2.Cell(r2, 10).Value = (double)it.DiscountPercent;
                    s2.Cell(r2, 10).Style.NumberFormat.Format = "#,##0.##";
                    s2.Cell(r2, 11).Value = (double)it.TotalPrice;
                    s2.Cell(r2, 11).Style.NumberFormat.Format = "#,##0.00";

                    sumQty += it.Quantity;
                    sumLines += it.TotalPrice;
                    r2++;
                }
            }

            s2.Cell(r2, 1).Value = "TOTAL LIGNES";
            s2.Cell(r2, 8).Value = (double)Math.Round(sumQty, 2);
            s2.Cell(r2, 8).Style.NumberFormat.Format = "#,##0.##";
            s2.Cell(r2, 11).Value = (double)Math.Round(sumLines, 2);
            s2.Cell(r2, 11).Style.NumberFormat.Format = "#,##0.00";
            s2.Range(r2, 1, r2, h2.Length).Style.Font.Bold = true;
            s2.Range(r2, 1, r2, h2.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s2.SheetView.FreezeRows(1);
            s2.Columns().AdjustToContents();

            workbook.SaveAs(filePath);
        }

        public static void BuildAvoirsWorkbook(
            string filePath,
            string summarySheetName,
            string partyColumnHeader,
            string docTitleLabel,
            List<PreOrder> docs)
        {
            using var workbook = new XLWorkbook();

            var s1 = workbook.Worksheets.Add(summarySheetName);
            string[] h1 =
            {
                "Référence", "Date", partyColumnHeader, "Téléphone", "Origine",
                "Mode Règlement", "Statut", "Nb Articles", "Montant Avoir (DA)",
                "Opérateur", "Notes"
            };

            for (int c = 0; c < h1.Length; c++)
            {
                var cell = s1.Cell(1, c + 1);
                cell.Value = h1[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c is 7 or 8 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r1 = 2;
            decimal sumActiveNet = 0m;
            int activeCount = 0;
            foreach (var d in docs)
            {
                s1.Cell(r1, 1).Value = d.ShortId;
                s1.Cell(r1, 2).Value = d.LocalCreatedAt;
                s1.Cell(r1, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                s1.Cell(r1, 3).Value = d.PartyName ?? "-";
                s1.Cell(r1, 4).Value = d.PartyPhone ?? "-";
                s1.Cell(r1, 5).Value = d.DisplayFactureOrigine;
                s1.Cell(r1, 6).Value = d.SettlementLabel;
                s1.Cell(r1, 7).Value = d.Status ?? "Brouillon";
                s1.Cell(r1, 8).Value = d.DisplayItemsCount;
                s1.Cell(r1, 9).Value = (double)d.TotalAmount;
                s1.Cell(r1, 9).Style.NumberFormat.Format = "#,##0.00";
                s1.Cell(r1, 10).Value = d.CreatedByName ?? "-";
                s1.Cell(r1, 11).Value = d.Notes ?? "";

                if (!d.IsCancelledAvoir)
                {
                    sumActiveNet += d.TotalAmount;
                    activeCount++;
                }
                else
                {
                    s1.Range(r1, 1, r1, h1.Length).Style.Font.FontColor = XLColor.FromHtml("#94A3B8");
                }
                r1++;
            }

            s1.Cell(r1, 1).Value = $"TOTAL ACTIFS ({activeCount} {docTitleLabel})";
            s1.Cell(r1, 9).Value = (double)Math.Round(sumActiveNet, 2);
            s1.Cell(r1, 9).Style.NumberFormat.Format = "#,##0.00";
            s1.Range(r1, 1, r1, h1.Length).Style.Font.Bold = true;
            s1.Range(r1, 1, r1, h1.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s1.SheetView.FreezeRows(1);
            s1.Columns().AdjustToContents();

            var s2 = workbook.Worksheets.Add("Detail_Articles_Retournes");
            string[] h2 =
            {
                "Référence Avoir", "Date", partyColumnHeader, "Statut",
                "Facture / Achat Origine", "Réf. Produit", "Marque", "Désignation Produit",
                "Qté Retournée", "Prix Net Retour (DA)", "Total Ligne (DA)"
            };

            for (int c = 0; c < h2.Length; c++)
            {
                var cell = s2.Cell(1, c + 1);
                cell.Value = h2[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = c >= 8 ? XLAlignmentHorizontalValues.Right : XLAlignmentHorizontalValues.Left;
            }

            int r2 = 2;
            decimal sumQty = 0m, sumLines = 0m;
            foreach (var d in docs)
            {
                if (d.Items == null || d.Items.Count == 0)
                {
                    s2.Cell(r2, 1).Value = d.ShortId;
                    s2.Cell(r2, 2).Value = d.LocalCreatedAt;
                    s2.Cell(r2, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                    s2.Cell(r2, 3).Value = d.PartyName ?? "-";
                    s2.Cell(r2, 4).Value = d.Status ?? "Brouillon";
                    s2.Cell(r2, 5).Value = d.DisplayFactureOrigine;
                    s2.Cell(r2, 8).Value = "(Aucun détail article)";
                    r2++;
                    continue;
                }

                foreach (var it in d.Items)
                {
                    s2.Cell(r2, 1).Value = d.ShortId;
                    s2.Cell(r2, 2).Value = d.LocalCreatedAt;
                    s2.Cell(r2, 2).Style.NumberFormat.Format = "dd/MM/yyyy HH:mm";
                    s2.Cell(r2, 3).Value = d.PartyName ?? "-";
                    s2.Cell(r2, 4).Value = d.Status ?? "Brouillon";
                    s2.Cell(r2, 5).Value = !string.IsNullOrWhiteSpace(it.OriginalTransactionNumber) ? it.OriginalTransactionNumber : d.DisplayFactureOrigine;
                    s2.Cell(r2, 6).Value = it.ProductReference ?? "—";
                    s2.Cell(r2, 7).Value = it.ProductBrand ?? "—";
                    s2.Cell(r2, 8).Value = it.ProductName ?? "-";
                    s2.Cell(r2, 9).Value = (double)it.Quantity;
                    s2.Cell(r2, 9).Style.NumberFormat.Format = "#,##0.##";
                    s2.Cell(r2, 10).Value = (double)it.UnitPrice;
                    s2.Cell(r2, 10).Style.NumberFormat.Format = "#,##0.00";
                    s2.Cell(r2, 11).Value = (double)it.TotalPrice;
                    s2.Cell(r2, 11).Style.NumberFormat.Format = "#,##0.00";

                    if (!d.IsCancelledAvoir)
                    {
                        sumQty += it.Quantity;
                        sumLines += it.TotalPrice;
                    }
                    r2++;
                }
            }

            s2.Cell(r2, 1).Value = "TOTAL LIGNES ACTIVES";
            s2.Cell(r2, 9).Value = (double)Math.Round(sumQty, 2);
            s2.Cell(r2, 9).Style.NumberFormat.Format = "#,##0.##";
            s2.Cell(r2, 11).Value = (double)Math.Round(sumLines, 2);
            s2.Cell(r2, 11).Style.NumberFormat.Format = "#,##0.00";
            s2.Range(r2, 1, r2, h2.Length).Style.Font.Bold = true;
            s2.Range(r2, 1, r2, h2.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#EFF6FF");

            s2.SheetView.FreezeRows(1);
            s2.Columns().AdjustToContents();

            workbook.SaveAs(filePath);
        }
    }
}
