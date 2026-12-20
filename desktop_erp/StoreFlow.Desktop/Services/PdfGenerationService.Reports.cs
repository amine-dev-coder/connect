using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using QuestPDF.Fluent;
using QuestPDF.Helpers;
using QuestPDF.Infrastructure;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public partial class PdfGenerationService
    {
        public async Task<string> GenerateCashRegisterReportPdfAsync(
            CashRegister register,
            List<CashTransaction> transactions,
            List<CashRegisterAuditLog> auditLogs,
            decimal totalInflows,
            decimal totalOutflows,
            DateTime? closedAt)
        {
            ArgumentNullException.ThrowIfNull(register);
            var settings = await _settingsService.GetSettingsAsync();
            var registerTitle = register.IsAdminRegister
                ? "RAPPORT DE CAISSE ADMIN PERMANENTE"
                : "FICHE DE CAISSE / REMISE LIVREUR";
            var statusText = register.IsAdminRegister
                ? "Permanente (Active)"
                : (register.IsClosed ? "Fermée" : "Ouverte");

            var safeTxs = transactions ?? new List<CashTransaction>();
            var safeLogs = auditLogs ?? new List<CashRegisterAuditLog>();

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.4f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9.5f));

                    page.Header().Element(c => ComposeReportHeader(
                        c,
                        settings,
                        registerTitle,
                        $"Caissier : {register.DriverName ?? "Inconnu"}  •  Statut : {statusText}",
                        "#4F46E5"));

                    page.Content().PaddingVertical(10).Column(col =>
                    {
                        col.Spacing(10);

                        // Summary Card
                        col.Item().Background("#F8FAFC").Border(0.6f).BorderColor("#CBD5E1").Padding(10).Column(summary =>
                        {
                            summary.Spacing(4);
                            summary.Item().Row(r =>
                            {
                                WritePrefixedLocalizedText(r.RelativeItem(), "Caissier : ", register.DriverName ?? "Inconnu");
                                r.RelativeItem().Text(t =>
                                {
                                    t.Span("Statut : ").SemiBold();
                                    t.Span(statusText);
                                });
                            });
                            summary.Item().Row(r =>
                            {
                                r.RelativeItem().Text(t =>
                                {
                                    t.Span("Ouverture : ").SemiBold();
                                    t.Span(register.OpenedAt.HasValue ? AlgiersTimeHelper.FormatDateTime(register.OpenedAt.Value) : "—");
                                });
                                r.RelativeItem().Text(t =>
                                {
                                    t.Span("Clôture : ").SemiBold();
                                    t.Span(closedAt.HasValue ? AlgiersTimeHelper.FormatDateTime(closedAt.Value) : (register.IsClosed ? "Clôturée" : "En cours"));
                                });
                            });
                            summary.Item().PaddingTop(4).LineHorizontal(0.5f).LineColor("#CBD5E1");
                            summary.Item().PaddingTop(4).Row(r =>
                            {
                                r.RelativeItem().Text($"Ouverture : {FormatMoney(register.OpeningBalance)}").FontSize(9).SemiBold();
                                r.RelativeItem().Text($"Entrées : + {FormatMoney(totalInflows)}").FontSize(9).SemiBold().FontColor("#059669");
                                r.RelativeItem().Text($"Sorties : - {FormatMoney(totalOutflows)}").FontSize(9).SemiBold().FontColor("#DC2626");
                                r.RelativeItem().AlignRight().Text(register.IsClosed && register.ActualClosingBalance.HasValue
                                    ? $"Remis : {FormatMoney(register.ActualClosingBalance.Value)}"
                                    : $"Solde Actif : {FormatMoney(register.DisplayBalance)}").FontSize(9.5f).Bold();
                            });

                            if (register.DiscrepancyAmount.HasValue && register.DiscrepancyAmount.Value != 0)
                            {
                                summary.Item().PaddingTop(4).Background("#FFFBEB").Padding(6).Text(
                                    $"Écart constaté : {register.DiscrepancyAmount.Value:+#,##0.00;-#,##0.00;0.00} DA" +
                                    (!string.IsNullOrWhiteSpace(register.DiscrepancyReason) ? $"  |  Motif : {register.DiscrepancyReason}" : string.Empty)
                                ).FontSize(9).SemiBold().FontColor("#B45309");
                            }
                        });

                        // Transactions Table
                        col.Item().Text($"Mouvements de Caisse ({safeTxs.Count})").FontSize(11).Bold().FontColor("#0F172A");
                        col.Item().Table(table =>
                        {
                            table.ColumnsDefinition(columns =>
                            {
                                columns.ConstantColumn(82);
                                columns.ConstantColumn(100);
                                columns.RelativeColumn(2);
                                columns.ConstantColumn(95);
                                columns.ConstantColumn(95);
                            });

                            table.Header(header =>
                            {
                                static IContainer HeaderCell(IContainer c) =>
                                    c.Background("#1E293B").Padding(5).DefaultTextStyle(s => s.SemiBold().FontSize(8.5f).FontColor(Colors.White));

                                header.Cell().Element(HeaderCell).Text("Date / Heure");
                                header.Cell().Element(HeaderCell).Text("Type");
                                header.Cell().Element(HeaderCell).Text("Libellé & Tiers");
                                header.Cell().Element(HeaderCell).AlignRight().Text("Montant (DA)");
                                header.Cell().Element(HeaderCell).AlignRight().Text("Solde Après");
                            });

                            foreach (var tx in safeTxs)
                            {
                                static IContainer BodyCell(IContainer c) =>
                                    c.ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").PaddingVertical(4).PaddingHorizontal(5);

                                var signed = (tx.IsInflow ? "+ " : "- ") + $"{tx.Amount:N2} DA";
                                table.Cell().Element(BodyCell).Text(AlgiersTimeHelper.FormatDateTime(tx.Timestamp)).FontSize(8.5f);
                                table.Cell().Element(BodyCell).Text(tx.DisplayCategoryLabel).FontSize(8.5f);
                                WriteLocalizedText(table.Cell().Element(BodyCell), tx.DisplayTitleWithCounterparty, s => s.FontSize(8.5f));
                                table.Cell().Element(BodyCell).AlignRight().Text(signed)
                                    .FontSize(8.5f).SemiBold().FontColor(tx.IsInflow ? "#059669" : "#DC2626");
                                table.Cell().Element(BodyCell).AlignRight().Text(FormatMoney(tx.RunningBalance)).FontSize(8.5f);
                            }
                        });

                        // Audit Log Table
                        if (safeLogs.Count > 0)
                        {
                            col.Item().PaddingTop(8).Text($"Journal d'Audit ({safeLogs.Count})").FontSize(11).Bold().FontColor("#0F172A");
                            col.Item().Table(table =>
                            {
                                table.ColumnsDefinition(columns =>
                                {
                                    columns.ConstantColumn(82);
                                    columns.ConstantColumn(120);
                                    columns.ConstantColumn(90);
                                    columns.RelativeColumn();
                                });

                                table.Header(header =>
                                {
                                    static IContainer HeaderCell(IContainer c) =>
                                        c.Background("#334155").Padding(5).DefaultTextStyle(s => s.SemiBold().FontSize(8.5f).FontColor(Colors.White));

                                    header.Cell().Element(HeaderCell).Text("Date / Heure");
                                    header.Cell().Element(HeaderCell).Text("Action");
                                    header.Cell().Element(HeaderCell).Text("Effectué par");
                                    header.Cell().Element(HeaderCell).Text("Motif & Détails");
                                });

                                foreach (var log in safeLogs)
                                {
                                    static IContainer BodyCell(IContainer c) =>
                                        c.ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").PaddingVertical(4).PaddingHorizontal(5);

                                    table.Cell().Element(BodyCell).Text(log.DisplayDateTime).FontSize(8.5f);
                                    table.Cell().Element(BodyCell).Text(log.DisplayActionLabel).FontSize(8.5f).SemiBold();
                                    WriteLocalizedText(table.Cell().Element(BodyCell), log.PerformedByName, s => s.FontSize(8.5f));
                                    WriteLocalizedText(table.Cell().Element(BodyCell), $"{log.Reason}\n{log.MetadataSummary}".Trim(), s => s.FontSize(8f));
                                }
                            });
                        }
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {registerTitle}"));
                });
            });

            var safeId = (register.Id ?? "caisse").Length >= 8 ? register.Id![..8] : (register.Id ?? "caisse");
            return await SaveAndOpenPdfAsync(document, $"Caisse_{safeId}_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf");
        }

        public async Task<string> GenerateFinancialPnlPdfAsync(PnlPdfReportData data)
        {
            ArgumentNullException.ThrowIfNull(data);
            var settings = await _settingsService.GetSettingsAsync();

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.4f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9.5f));

                    page.Header().Element(c => ComposeReportHeader(
                        c,
                        settings,
                        "COMPTE DE RÉSULTAT (P&L)",
                        $"Période : {data.StartDate:dd/MM/yyyy} au {data.EndDate:dd/MM/yyyy}",
                        "#4F46E5"));

                    page.Content().PaddingVertical(12).Column(col =>
                    {
                        col.Spacing(12);

                        static void AddRow(TableDescriptor table, string label, decimal amount, bool isTotal = false, bool isNegative = false, string? hexColor = null)
                        {
                            table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").PaddingVertical(5).PaddingHorizontal(6)
                                .Text(label).FontSize(isTotal ? 10f : 9f).Bold();
                            var formatted = isNegative && amount > 0 ? $"-{FormatMoney(amount)}" : FormatMoney(amount);
                            var valText = table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").PaddingVertical(5).PaddingHorizontal(6)
                                .AlignRight().Text(formatted).FontSize(isTotal ? 10f : 9f);
                            if (isTotal) valText.Bold();
                            if (!string.IsNullOrEmpty(hexColor)) valText.FontColor(hexColor);
                        }

                        col.Item().Text("1. PRODUITS & CHIFFRE D'AFFAIRES").FontSize(10.5f).Bold().FontColor("#4F46E5");
                        col.Item().Table(t =>
                        {
                            t.ColumnsDefinition(c => { c.RelativeColumn(3); c.RelativeColumn(1.5f); });
                            AddRow(t, "Ventes Brutes (Nettes de Remises)", data.GrossSales);
                            AddRow(t, "Retours sur Ventes (-)", data.SalesReturns, isNegative: true, hexColor: "#DC2626");
                            AddRow(t, "Chiffre d'Affaires Net", data.NetSales, isTotal: true);
                            AddRow(t, "Frais de Retours Clients (+)", data.CustomerReturnFees);
                            AddRow(t, "Gains d'Inventaire (+)", data.InventoryGains);
                            AddRow(t, "Excédents de Caisse (+)", data.RegisterSurpluses);
                            AddRow(t, "Autres Revenus (+)", data.OtherIncome);
                            AddRow(t, "TOTAL REVENUS", data.TotalRevenue, isTotal: true, hexColor: "#047857");
                        });

                        col.Item().Text("2. COÛT DES VENTES (FIFO) & MARGE BRUTE").FontSize(10.5f).Bold().FontColor("#C2410C");
                        col.Item().Table(t =>
                        {
                            t.ColumnsDefinition(c => { c.RelativeColumn(3); c.RelativeColumn(1.5f); });
                            AddRow(t, "Coût des Ventes Brut (FIFO)", data.GrossCogs);
                            AddRow(t, "Coût des Retours Clients (-)", data.ReturnsCogs, isNegative: true);
                            if (data.CogsVariance != 0)
                                AddRow(t, "Écart Coût FIFO (Déficits comblés)", Math.Abs(data.CogsVariance), isNegative: data.CogsVariance < 0);
                            AddRow(t, "Coût des Ventes Net (FIFO)", data.NetCogs, isTotal: true);
                            AddRow(t, $"Marge Brute FIFO ({data.GrossMarginPercent:0.#}% du CA Net)", data.GrossProfit, isTotal: true, hexColor: "#C2410C");
                        });

                        col.Item().Text("3. CHARGES & DÉPENSES D'EXPLOITATION").FontSize(10.5f).Bold().FontColor("#DC2626");
                        col.Item().Table(t =>
                        {
                            t.ColumnsDefinition(c => { c.RelativeColumn(3); c.RelativeColumn(1.5f); });
                            AddRow(t, "Frais Opérationnels", data.OperatingExpenses, isNegative: true);
                            AddRow(t, "Manquants de Caisse", data.RegisterShortages, isNegative: true);
                            AddRow(t, "Pertes d'Inventaire", data.InventoryLosses, isNegative: true);
                            AddRow(t, "Frais / Écarts Retours Fournisseurs", data.SupplierReturnVariances, isNegative: true);
                            AddRow(t, "TOTAL DÉPENSES & PERTES", data.TotalExpenses, isTotal: true, isNegative: true, hexColor: "#DC2626");
                        });

                        col.Item().Background("#0F172A").Padding(12).Row(r =>
                        {
                            r.RelativeItem().Column(c =>
                            {
                                c.Item().Text("RÉSULTAT NET DE LA PÉRIODE").FontSize(11.5f).Bold().FontColor(Colors.White);
                                c.Item().Text($"Marge Nette : {data.NetMarginPercent:0.#}% du CA Net").FontSize(9).FontColor("#CBD5E1");
                            });
                            r.RelativeItem().AlignRight().AlignMiddle()
                                .Text(FormatMoney(data.NetProfit))
                                .FontSize(16.5f).Bold().FontColor(data.NetProfit >= 0 ? "#4ADE80" : "#F87171");
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, "CONNECT  •  Compte de Résultat (P&L)"));
                });
            });

            return await SaveAndOpenPdfAsync(document, $"Compte_Resultat_{data.StartDate:yyyyMMdd}_{data.EndDate:yyyyMMdd}_{AlgiersTimeHelper.Now:HHmmss}.pdf");
        }

        public async Task<string> GenerateProductLabelsPdfAsync(List<Product> products)
        {
            var settings = await _settingsService.GetSettingsAsync();
            var list = (products ?? new List<Product>()).Where(p => p != null).ToList();
            if (list.Count == 0)
                throw new InvalidOperationException("Aucun produit à imprimer.");

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.0f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9f));

                    page.Header().PaddingBottom(8).Row(r =>
                    {
                        WriteLocalizedText(r.RelativeItem(), $"{settings?.CompanyName ?? "CONNECT"} — Planche d'Étiquettes Code-Barres ({list.Count} produit(s))",
                            s => s.FontSize(10).SemiBold().FontColor("#334155"));
                        r.ConstantItem(130).AlignRight().Text($"{AlgiersTimeHelper.Now:dd/MM/yyyy HH:mm}")
                            .FontSize(8.5f).FontColor("#64748B");
                    });

                    page.Content().Table(table =>
                    {
                        table.ColumnsDefinition(cols =>
                        {
                            cols.RelativeColumn();
                            cols.RelativeColumn();
                            cols.RelativeColumn();
                        });

                        foreach (var prod in list)
                        {
                            string codeText = !string.IsNullOrWhiteSpace(prod.Barcode)
                                ? prod.Barcode.Trim()
                                : (!string.IsNullOrWhiteSpace(prod.Reference)
                                    ? prod.Reference.Trim()
                                    : prod.Id.ToString("N")[..10].ToUpperInvariant());

                            string svg = BarcodeHelper.BuildCode128Svg(codeText, 24);
                            string retailPriceText = prod.PricePerUnit.HasValue ? FormatMoney(prod.PricePerUnit.Value) : "—";
                            string metaText = !string.IsNullOrWhiteSpace(prod.Brand) ? prod.Brand.Trim() : prod.DisplayCategory;

                            table.Cell().Padding(4).ShowEntire().Border(0.75f).BorderColor("#CBD5E1").Padding(6).Column(col =>
                            {
                                col.Item().Row(top =>
                                {
                                    WriteLocalizedText(top.RelativeItem(), metaText, s => s.FontSize(7).FontColor("#64748B"));
                                    if (!string.IsNullOrWhiteSpace(prod.Reference))
                                    {
                                        top.ConstantItem(70).AlignRight().Text($"Réf: {prod.Reference.Trim()}").FontSize(7).SemiBold().FontColor("#3730A3");
                                    }
                                });

                                WriteLocalizedText(col.Item().PaddingTop(2), prod.Name ?? "Produit",
                                    s => s.FontSize(8.5f).Bold().FontColor("#0F172A"));

                                col.Item().PaddingTop(2).Row(priceRow =>
                                {
                                    priceRow.RelativeItem().Text(retailPriceText).FontSize(11.5f).Bold().FontColor("#059669");
                                    if (prod.PricePerCarton.HasValue && prod.PricePerCarton.Value > 0 && prod.PricePerCarton != prod.PricePerUnit)
                                    {
                                        priceRow.ConstantItem(82).AlignRight().AlignMiddle()
                                            .Text($"Gros: {FormatMoney(prod.PricePerCarton.Value)}").FontSize(7.5f).SemiBold().FontColor("#475569");
                                    }
                                });

                                col.Item().PaddingTop(3).Height(22).AlignCenter().Svg(svg).FitArea();
                                col.Item().PaddingTop(1).AlignCenter().Text(codeText).FontSize(7.5f).SemiBold().FontColor("#1E293B");
                            });
                        }

                        int rem = list.Count % 3;
                        if (rem != 0)
                        {
                            for (int i = 0; i < 3 - rem; i++)
                                table.Cell().Padding(4);
                        }
                    });

                    page.Footer().Element(c => ComposePageFooter(c, "CONNECT  •  Planche d'Étiquettes"));
                });
            });

            return await SaveAndOpenPdfAsync(document, $"Etiquettes_Produits_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf");
        }

        public async Task<string> GenerateProductStockCardPdfAsync(
            ProductStockCardResult card,
            DateTime? startDate,
            DateTime? endDate,
            string movementType)
        {
            ArgumentNullException.ThrowIfNull(card);
            var settings = await _settingsService.GetSettingsAsync();
            var prod = card.Product;
            var sum = card.Summary;
            var moves = card.Movements ?? new List<ProductStockMovementDto>();
            var activeBatches = (card.FifoBatches ?? new List<ProductFifoBatchDto>())
                .Where(b => !b.IsDepleted)
                .ToList();

            string periodLabel = (startDate.HasValue || endDate.HasValue)
                ? $"Période : {(startDate.HasValue ? startDate.Value.ToString("dd/MM/yyyy") : "Origine")} → {(endDate.HasValue ? endDate.Value.ToString("dd/MM/yyyy") : "Aujourd'hui")}"
                : "Période : Historique complet";

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4.Landscape());
                    page.Margin(1.2f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 8.5f));

                    page.Header().Element(c => ComposeReportHeader(
                        c,
                        settings,
                        "FICHE DE STOCK & TRAÇABILITÉ PRODUIT",
                        $"{periodLabel}  •  Filtre : {movementType}",
                        "#1D4ED8"));

                    page.Content().PaddingVertical(10).Column(col =>
                    {
                        col.Spacing(10);

                        col.Item().Background("#F8FAFC").Border(0.5f).BorderColor("#CBD5E1").Padding(10).Row(r =>
                        {
                            r.RelativeItem(2).Column(c =>
                            {
                                WriteLocalizedText(c.Item(), prod.Name, s => s.FontSize(11.5f).Bold().FontColor("#0F172A"));
                                c.Item().Text(prod.DisplayMeta).FontSize(8.5f).FontColor("#475569");
                            });
                            r.RelativeItem().Column(c =>
                            {
                                c.Item().Text($"Référence : {prod.DisplayRef}").FontSize(8.5f).SemiBold();
                                c.Item().Text($"Code-barres : {prod.DisplayBarcode}").FontSize(8.5f).FontColor("#475569");
                            });
                            r.RelativeItem().Column(c =>
                            {
                                c.Item().Text($"Prix Achat : {prod.BuyingPrice:N2} DA").FontSize(8.5f);
                                c.Item().Text($"Détail / Gros : {prod.PricePerUnit:N2} / {prod.PricePerCarton:N2} DA").FontSize(8.5f).FontColor("#475569");
                            });
                        });

                        col.Item().Row(row =>
                        {
                            row.Spacing(6);
                            void AddKpi(string title, string main, string sub, string fg)
                            {
                                row.RelativeItem().Border(0.6f).BorderColor("#E2E8F0").Background(Colors.White).Padding(7).Column(c =>
                                {
                                    c.Item().Text(title).FontSize(7).Bold().FontColor("#64748B");
                                    c.Item().PaddingTop(2).Text(main).FontSize(11).Bold().FontColor(fg);
                                    c.Item().PaddingTop(1).Text(sub).FontSize(7).FontColor("#64748B");
                                });
                            }

                            AddKpi("STOCK PHYSIQUE", $"{prod.StockActuel:N0} u", $"Seuil min: {prod.StockMinimum} • {prod.StockBadgeText}", prod.StockBadgeFg);
                            AddKpi("ENTRÉES (+)", $"+{sum.TotalInQty:N0} u", $"{sum.InOpsCount} opération(s) • Initial: {sum.OpeningQty:N0} u", "#059669");
                            AddKpi("SORTIES (-)", $"-{sum.TotalOutQty:N0} u", $"{sum.OutOpsCount} opération(s) • Variation: {(sum.NetVariationQty >= 0 ? "+" : "")}{sum.NetVariationQty:N0} u", "#DC2626");
                            AddKpi("RÉSERVÉ / ATTENTE", $"{sum.TotalReservedQty:N0} u", $"Cmd: {sum.ReservedOrdersQty:N0} • Pré-cmd: {sum.PendingPreOrdersQty:N0}", "#1D4ED8");
                            AddKpi("FIFO & MARGE VENTES", FormatMoney(sum.FifoValue), $"CMUP: {sum.FifoAvgCost:N2} DA • Marge: {sum.SalesMarginTotal:N2} DA", "#047857");
                        });

                        col.Item().Text($"Grand Livre des Mouvements ({moves.Count} ligne(s))").FontSize(10).Bold().FontColor("#1E293B");
                        col.Item().Table(table =>
                        {
                            table.ColumnsDefinition(columns =>
                            {
                                columns.ConstantColumn(74);
                                columns.ConstantColumn(70);
                                columns.ConstantColumn(68);
                                columns.RelativeColumn(1.4f);
                                columns.RelativeColumn(1.0f);
                                columns.ConstantColumn(44);
                                columns.ConstantColumn(62);
                                columns.ConstantColumn(66);
                                columns.ConstantColumn(66);
                                columns.ConstantColumn(52);
                            });

                            table.Header(header =>
                            {
                                void HCell(string text, bool right = false)
                                {
                                    var cell = header.Cell().Background("#1E293B").Padding(5);
                                    if (right) cell.AlignRight().Text(text).FontSize(7.5f).Bold().FontColor(Colors.White);
                                    else cell.Text(text).FontSize(7.5f).Bold().FontColor(Colors.White);
                                }
                                HCell("Date & Heure");
                                HCell("Mouvement");
                                HCell("Pièce");
                                HCell("Client / Fournisseur");
                                HCell("Opérateur");
                                HCell("Qté", true);
                                HCell("Prix U.", true);
                                HCell("Coût FIFO", true);
                                HCell("Marge", true);
                                HCell("Solde", true);
                            });

                            foreach (var m in moves)
                            {
                                string rowBg = m.IsCancelled ? "#F8FAFC" : Colors.White;
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(AlgiersTimeHelper.FormatDateTime(m.CreatedAt)).FontSize(7.5f);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(m.DisplayTypeLabel).FontSize(7.5f).SemiBold().FontColor(m.TypeBadgeFg);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(m.DocRef).FontSize(7.5f).SemiBold().FontColor("#3730A3");
                                WriteLocalizedText(table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), m.PartyName, s => s.FontSize(7.5f));
                                WriteLocalizedText(table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), m.OperatorName, s => s.FontSize(7.5f).FontColor("#475569"));
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(m.DisplaySignedQty).FontSize(7.5f).Bold().FontColor(m.QtyColor);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{m.UnitPrice:N2}").FontSize(7.5f);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{m.FifoCost:N2}").FontSize(7.5f);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(m.MarginAmount.HasValue ? $"{m.MarginAmount.Value:N2}" : "—").FontSize(7.5f).SemiBold().FontColor(m.MarginColor);
                                table.Cell().ShowEntire().Background(rowBg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(m.DisplayRunningBalance).FontSize(7.5f).Bold().FontColor(m.RunningBalanceColor);
                            }

                            table.Cell().ColumnSpan(5).Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5)
                                .Text($"TOTAUX ACTIFS PÉRIODE  •  CA Net Ventes : {FormatMoney(sum.SalesRevenueTotal)}").FontSize(8).Bold().FontColor("#0F172A");
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight()
                                .Text($"{(sum.NetVariationQty >= 0 ? "+" : "")}{sum.NetVariationQty:N0}").FontSize(8).Bold().FontColor(sum.NetVariationQty >= 0 ? "#059669" : "#DC2626");
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight().Text("—").FontSize(8);
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight()
                                .Text($"{sum.SalesFifoCostTotal:N2}").FontSize(8).Bold().FontColor("#0F172A");
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight()
                                .Text($"{sum.SalesMarginTotal:N2}").FontSize(8).Bold().FontColor(sum.SalesMarginTotal >= 0 ? "#059669" : "#DC2626");
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight()
                                .Text($"{sum.ClosingQty:N0} u").FontSize(8).Bold().FontColor("#0F172A");
                        });

                        if (activeBatches.Count > 0)
                        {
                            col.Item().PaddingTop(6).Text($"Lots FIFO Actifs / Déficitaires ({activeBatches.Count})").FontSize(9.5f).Bold().FontColor("#1E293B");
                            col.Item().Table(bt =>
                            {
                                bt.ColumnsDefinition(c =>
                                {
                                    c.ConstantColumn(85);
                                    c.ConstantColumn(75);
                                    c.RelativeColumn();
                                    c.RelativeColumn();
                                    c.ConstantColumn(60);
                                    c.ConstantColumn(65);
                                    c.ConstantColumn(75);
                                    c.ConstantColumn(85);
                                });
                                bt.Header(h =>
                                {
                                    void BH(string t, bool r = false)
                                    {
                                        var c = h.Cell().Background("#334155").Padding(4);
                                        if (r) c.AlignRight().Text(t).FontSize(7.5f).Bold().FontColor(Colors.White);
                                        else c.Text(t).FontSize(7.5f).Bold().FontColor(Colors.White);
                                    }
                                    BH("Date Lot");
                                    BH("Réf. Source");
                                    BH("Origine");
                                    BH("Tiers");
                                    BH("Qté Init.", true);
                                    BH("Qté Rest.", true);
                                    BH("Coût U. FIFO", true);
                                    BH("Valeur Rest.", true);
                                });
                                foreach (var b in activeBatches)
                                {
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(b.DisplayBatchDate).FontSize(7.5f);
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(b.SourceRef).FontSize(7.5f).SemiBold();
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(b.SourceType).FontSize(7.5f);
                                    WriteLocalizedText(bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), b.PartyName, s => s.FontSize(7.5f));
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{b.OriginalQuantity:N0}").FontSize(7.5f);
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{b.RemainingQuantity:N0}").FontSize(7.5f).Bold().FontColor(b.RemainingColor);
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(FormatMoney(b.UnitCost)).FontSize(7.5f);
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(FormatMoney(b.RemainingValue)).FontSize(7.5f).SemiBold().FontColor(b.RemainingValueColor);
                                }
                            });
                        }
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  Fiche de Stock : {prod.Name}"));
                });
            });

            var safeName = string.Join("_", (prod.Name ?? "Produit").Split(System.IO.Path.GetInvalidFileNameChars(), StringSplitOptions.RemoveEmptyEntries));
            if (safeName.Length > 32) safeName = safeName[..32];
            return await SaveAndOpenPdfAsync(document, $"Fiche_Stock_{safeName}_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf");
        }

        public async Task<string> GenerateExpensesReportPdfAsync(
            ExpensesWorkspaceResult report,
            DateTime? startDate,
            DateTime? endDate,
            string categoryFilter,
            string registerFilter)
        {
            ArgumentNullException.ThrowIfNull(report);
            var settings = await _settingsService.GetSettingsAsync();
            var sum = report.Summary;
            var items = report.Items ?? new List<ExpenseWorkspaceItemDto>();
            var breakdown = report.CategoryBreakdown ?? new List<ExpenseCategoryBreakdownDto>();

            string periodLabel = (startDate.HasValue || endDate.HasValue)
                ? $"Période : {(startDate.HasValue ? startDate.Value.ToString("dd/MM/yyyy") : "Origine")} → {(endDate.HasValue ? endDate.Value.ToString("dd/MM/yyyy") : "Aujourd'hui")}"
                : "Période : Toutes les dépenses";

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4.Landscape());
                    page.Margin(1.3f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 8.5f));

                    page.Header().Element(c => ComposeReportHeader(
                        c,
                        settings,
                        "RAPPORT DES DÉPENSES D'EXPLOITATION",
                        $"{periodLabel}  •  Catégorie : {categoryFilter}  •  Caisse : {registerFilter}",
                        "#DC2626"));

                    page.Content().PaddingVertical(10).Column(col =>
                    {
                        col.Spacing(10);

                        col.Item().Row(row =>
                        {
                            row.Spacing(8);
                            void Kpi(string title, string val, string sub, string fg)
                            {
                                row.RelativeItem().Border(0.6f).BorderColor("#E2E8F0").Background("#F8FAFC").Padding(8).Column(c =>
                                {
                                    c.Item().Text(title).FontSize(7).Bold().FontColor("#64748B");
                                    c.Item().PaddingTop(2).Text(val).FontSize(12).Bold().FontColor(fg);
                                    c.Item().PaddingTop(1).Text(sub).FontSize(7.5f).FontColor("#475569");
                                });
                            }

                            Kpi("TOTAL DÉPENSES ACTIVES", FormatMoney(sum.TotalAmount), $"{sum.ExpenseCount} dépense(s) • {sum.ReversedCount} contre-passée(s)", "#DC2626");
                            Kpi("TICKET MOYEN", FormatMoney(sum.AvgAmount), "Moyenne par opération", "#0F172A");
                            Kpi("MOIS EN COURS", FormatMoney(sum.CurrentMonthTotal), $"Mois précédent : {FormatMoney(sum.PrevMonthTotal)}", "#1D4ED8");
                            Kpi("CATÉGORIE PRINCIPALE", sum.TopCategoryName, $"{FormatMoney(sum.TopCategoryAmount)} ({sum.TopCategorySharePct:N1} %)", "#B45309");
                        });

                        if (breakdown.Count > 0)
                        {
                            col.Item().Text("Ventilation par Catégorie (Actives)").FontSize(10).Bold().FontColor("#1E293B");
                            col.Item().Table(bt =>
                            {
                                bt.ColumnsDefinition(c =>
                                {
                                    c.RelativeColumn(2);
                                    c.ConstantColumn(80);
                                    c.ConstantColumn(120);
                                    c.ConstantColumn(80);
                                });
                                bt.Header(h =>
                                {
                                    h.Cell().Background("#334155").Padding(5).Text("Catégorie").FontSize(8).Bold().FontColor(Colors.White);
                                    h.Cell().Background("#334155").Padding(5).AlignRight().Text("Opérations").FontSize(8).Bold().FontColor(Colors.White);
                                    h.Cell().Background("#334155").Padding(5).AlignRight().Text("Montant Total (DA)").FontSize(8).Bold().FontColor(Colors.White);
                                    h.Cell().Background("#334155").Padding(5).AlignRight().Text("Part %").FontSize(8).Bold().FontColor(Colors.White);
                                });
                                foreach (var b in breakdown)
                                {
                                    WriteLocalizedText(bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), b.CategoryName, s => s.FontSize(8).SemiBold());
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{b.ExpenseCount}").FontSize(8);
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(FormatMoney(b.TotalAmount)).FontSize(8).Bold().FontColor("#DC2626");
                                    bt.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text($"{b.SharePct:N1} %").FontSize(8).FontColor("#475569");
                                }
                            });
                        }

                        col.Item().Text($"Journal Détaillé des Dépenses ({items.Count} ligne(s))").FontSize(10).Bold().FontColor("#1E293B");
                        col.Item().Table(table =>
                        {
                            table.ColumnsDefinition(columns =>
                            {
                                columns.ConstantColumn(86);
                                columns.ConstantColumn(115);
                                columns.ConstantColumn(110);
                                columns.ConstantColumn(95);
                                columns.RelativeColumn();
                                columns.ConstantColumn(72);
                                columns.ConstantColumn(92);
                            });

                            table.Header(h =>
                            {
                                void H(string t, bool r = false)
                                {
                                    var c = h.Cell().Background("#1E293B").Padding(5);
                                    if (r) c.AlignRight().Text(t).FontSize(7.5f).Bold().FontColor(Colors.White);
                                    else c.Text(t).FontSize(7.5f).Bold().FontColor(Colors.White);
                                }
                                H("Date & Heure");
                                H("Catégorie");
                                H("Caisse Source");
                                H("Opérateur");
                                H("Description / Motif");
                                H("Statut");
                                H("Montant (DA)", true);
                            });

                            foreach (var e in items)
                            {
                                string bg = e.IsReversed ? "#F8FAFC" : Colors.White;
                                table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(AlgiersTimeHelper.FormatDateTime(e.Timestamp)).FontSize(7.5f);
                                WriteLocalizedText(table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), e.ExpenseCategoryName, s => s.FontSize(7.5f).SemiBold());
                                WriteLocalizedText(table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), e.RegisterLabel, s => s.FontSize(7.5f));
                                WriteLocalizedText(table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), e.DriverName, s => s.FontSize(7.5f).FontColor("#475569"));
                                WriteLocalizedText(table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4), e.Title, s => s.FontSize(7.5f));
                                table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).Text(e.StatusLabel).FontSize(7.5f).SemiBold().FontColor(e.StatusFg);
                                table.Cell().ShowEntire().Background(bg).BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4).AlignRight().Text(e.DisplayAmount).FontSize(7.5f).Bold().FontColor(e.AmountColor);
                            }

                            table.Cell().ColumnSpan(6).Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5)
                                .Text($"TOTAL DÉPENSES ACTIVES ({sum.ExpenseCount} opération(s))").FontSize(8).Bold().FontColor("#0F172A");
                            table.Cell().Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5).AlignRight()
                                .Text($"-{FormatMoney(sum.TotalAmount)}").FontSize(8.5f).Bold().FontColor("#DC2626");
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, "CONNECT  •  Rapport des Dépenses"));
                });
            });

            return await SaveAndOpenPdfAsync(document, $"Rapport_Depenses_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf");
        }
    }
}
