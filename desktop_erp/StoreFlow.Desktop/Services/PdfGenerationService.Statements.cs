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
        public async Task<string> GenerateThermalTicket80mmPdfAsync(TransactionWithParty transaction, List<TransactionItem> items)
        {
            ArgumentNullException.ThrowIfNull(transaction);
            var safeItems = items ?? transaction.Items ?? new List<TransactionItem>();
            var settings = await _settingsService.GetSettingsAsync();
            var cat = transaction.Category?.Trim().ToLowerInvariant();
            var isPurchase = cat is TransactionCategory.Purchase or TransactionCategory.PurchaseReturn or TransactionCategory.SupplierPayment;
            var isPayment = transaction.IsPaymentTransaction;
            var refNo = transaction.DisplayReference;

            var docTitle = cat switch
            {
                TransactionCategory.Sale => "TICKET DE VENTE",
                TransactionCategory.Purchase => "BON D'ACHAT",
                TransactionCategory.SaleReturn => "BON D'AVOIR CLIENT",
                TransactionCategory.PurchaseReturn => "BON D'AVOIR FOURN.",
                TransactionCategory.CustomerPayment => "REÇU DE PAIEMENT CLIENT",
                TransactionCategory.SupplierPayment => "REÇU RÈGLEMENT FOURN.",
                _ => "REÇU DE TRANSACTION"
            };

            var companyName = string.IsNullOrWhiteSpace(settings?.CompanyName) ? "CONNECT" : settings!.CompanyName.Trim();
            var legalParts = new List<string>();
            if (!string.IsNullOrWhiteSpace(settings?.Rc)) legalParts.Add($"RC:{settings!.Rc.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings?.Nif)) legalParts.Add($"NIF:{settings!.Nif.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings?.Nis)) legalParts.Add($"NIS:{settings!.Nis.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings?.Ai)) legalParts.Add($"AI:{settings!.Ai.Trim()}");

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.ContinuousSize(80, Unit.Millimetre);
                    page.Margin(4, Unit.Millimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 8f));

                    page.Content().Column(col =>
                    {
                        col.Spacing(4);

                        // Store Header
                        WriteLocalizedText(col.Item().AlignCenter(), companyName, s => s.FontSize(11).Bold().FontColor("#0F172A"));
                        if (!string.IsNullOrWhiteSpace(settings?.Address))
                            WriteLocalizedText(col.Item().AlignCenter(), settings.Address.Trim(), s => s.FontSize(7.5f).FontColor("#475569"));
                        if (!string.IsNullOrWhiteSpace(settings?.Phone))
                            col.Item().AlignCenter().Text($"Tél : {settings.Phone.Trim()}").FontSize(7.5f).FontColor("#475569");
                        if (legalParts.Count > 0)
                            col.Item().AlignCenter().Text(string.Join(" | ", legalParts)).FontSize(7f).FontColor("#475569");

                        col.Item().PaddingVertical(2).LineHorizontal(0.8f).LineColor("#0F172A");

                        // Document Title & Meta
                        col.Item().AlignCenter().Text(docTitle).FontSize(10).Bold().FontColor("#0F172A");
                        col.Item().AlignCenter().Text($"Réf : {refNo}").FontSize(9).SemiBold().FontColor("#1D4ED8");
                        if (transaction.IsCancelled)
                            col.Item().AlignCenter().Text("*** ANNULÉ ***").FontSize(9.5f).Bold().FontColor("#DC2626");

                        col.Item().Text($"Date : {AlgiersTimeHelper.FormatDateTime(transaction.CreatedAt)}").FontSize(7.5f);

                        if (!string.IsNullOrWhiteSpace(transaction.PartyName))
                        {
                            var role = isPurchase ? "Fournisseur" : "Client";
                            WritePrefixedLocalizedText(col.Item(), $"{role} : ", transaction.PartyName.Trim(), s => s.FontSize(8f).SemiBold());
                        }

                        if (transaction.DisplayDriverOrCreator != "—")
                            WritePrefixedLocalizedText(col.Item(), "Opérateur : ", transaction.DisplayDriverOrCreator, s => s.FontSize(7.5f).FontColor("#475569"));

                        col.Item().PaddingVertical(2).LineHorizontal(0.5f).LineColor("#94A3B8");

                        // Line Items (Sales / Purchases / Returns)
                        if (safeItems.Count > 0)
                        {
                            foreach (var item in safeItems)
                            {
                                col.Item().PaddingVertical(1.5f).Column(line =>
                                {
                                    WriteLocalizedText(line.Item(), string.IsNullOrWhiteSpace(item.ProductName) ? "Article" : item.ProductName,
                                        s => s.FontSize(8f).SemiBold().FontColor("#0F172A"));

                                    line.Item().Row(r =>
                                    {
                                        var discTxt = item.DiscountPercent > 0 ? $" (-{item.DiscountPercent:0.##}%)" : string.Empty;
                                        r.RelativeItem().Text($"{item.Quantity:N0} x {item.UnitPrice:N2}{discTxt}").FontSize(7.5f).FontColor("#475569");
                                        r.ConstantItem(65).AlignRight().Text($"{item.TotalPrice:N2} DA").FontSize(8f).SemiBold().FontColor("#0F172A");
                                    });
                                });
                            }
                            col.Item().PaddingVertical(2).LineHorizontal(0.5f).LineColor("#94A3B8");
                        }

                        // Totals / Payment Section
                        if (isPayment)
                        {
                            col.Item().Row(r =>
                            {
                                r.RelativeItem().Text("Mode :").FontSize(8f);
                                r.RelativeItem().AlignRight().Text(transaction.DisplayPaymentMethod).FontSize(8f).SemiBold();
                            });
                            col.Item().Row(r =>
                            {
                                r.RelativeItem().Text("Imputation :").FontSize(8f);
                                r.RelativeItem().AlignRight().Text(transaction.AllocationModeDetailLabel).FontSize(8f).Bold();
                            });
                            col.Item().PaddingTop(2).Row(r =>
                            {
                                r.RelativeItem().Text("Solde avant :").FontSize(8f);
                                r.RelativeItem().AlignRight().Text(FormatMoney(transaction.DebtBefore)).FontSize(8f);
                            });
                            col.Item().Row(r =>
                            {
                                r.RelativeItem().Text("MONTANT VERSÉ :").FontSize(9.5f).Bold();
                                r.RelativeItem().AlignRight().Text(FormatMoney(transaction.TotalAmount)).FontSize(9.5f).Bold().FontColor("#059669");
                            });
                            col.Item().Row(r =>
                            {
                                r.RelativeItem().Text("NOUVEAU SOLDE :").FontSize(8.5f).Bold();
                                r.RelativeItem().AlignRight().Text(FormatMoney(transaction.DebtAfter)).FontSize(8.5f).Bold();
                            });
                        }
                        else
                        {
                            var grossSubtotal = safeItems.Count > 0
                                ? Math.Round(safeItems.Sum(i => i.Quantity * i.UnitPrice), 2)
                                : Math.Round(transaction.TotalAmount + transaction.Discount, 2);
                            var totalDisc = Math.Max(0m, Math.Round(grossSubtotal - transaction.TotalAmount, 2));

                            if (totalDisc > 0)
                            {
                                col.Item().Row(r =>
                                {
                                    r.RelativeItem().Text("Sous-total Brut :").FontSize(8f);
                                    r.RelativeItem().AlignRight().Text(FormatMoney(grossSubtotal)).FontSize(8f);
                                });
                                col.Item().Row(r =>
                                {
                                    r.RelativeItem().Text("Remise :").FontSize(8f);
                                    r.RelativeItem().AlignRight().Text($"-{FormatMoney(totalDisc)}").FontSize(8f).FontColor("#DC2626");
                                });
                            }

                            col.Item().Row(r =>
                            {
                                r.RelativeItem().Text("TOTAL NET :").FontSize(10f).Bold();
                                r.RelativeItem().AlignRight().Text(FormatMoney(transaction.TotalAmount)).FontSize(10f).Bold();
                            });

                            if (!transaction.IsReturnTransaction)
                            {
                                col.Item().Row(r =>
                                {
                                    r.RelativeItem().Text($"Payé ({transaction.DisplayPaymentMethod}) :").FontSize(8f);
                                    r.RelativeItem().AlignRight().Text(FormatMoney(transaction.AmountPaid)).FontSize(8f).SemiBold();
                                });
                                col.Item().Row(r =>
                                {
                                    r.RelativeItem().Text("Reste à payer :").FontSize(8f).Bold();
                                    r.RelativeItem().AlignRight().Text(FormatMoney(transaction.RemainingAmount)).FontSize(8f).Bold();
                                });

                                if (transaction.DebtBefore != 0 || transaction.DebtAfter != 0)
                                {
                                    bool hasLaterAdjustments = Math.Abs(
                                        Math.Round(transaction.DebtAfter, 2) - Math.Round(transaction.DebtBefore + (transaction.TotalAmount - transaction.AmountPaid), 2)) >= 0.01m;

                                    col.Item().PaddingTop(2).Row(r =>
                                    {
                                        r.RelativeItem().Text(hasLaterAdjustments ? "Solde (création) :" : "Solde Compte :").FontSize(7.5f).FontColor("#475569");
                                        r.RelativeItem().AlignRight().Text($"{transaction.DebtBefore:N2} → {transaction.DebtAfter:N2} DA").FontSize(7.5f).SemiBold();
                                    });
                                }
                            }
                            else
                            {
                                col.Item().Row(r =>
                                {
                                    r.RelativeItem().Text("Règlement :").FontSize(8f);
                                    r.RelativeItem().AlignRight().Text(transaction.ReturnSettlementLabel).FontSize(8f).SemiBold();
                                });
                            }
                        }

                        if (!string.IsNullOrWhiteSpace(transaction.Notes))
                        {
                            col.Item().PaddingTop(2).LineHorizontal(0.5f).LineColor("#CBD5E1");
                            WritePrefixedLocalizedText(col.Item(), "Note : ", transaction.Notes.Trim(), s => s.FontSize(7.5f).Italic().FontColor("#475569"));
                        }

                        col.Item().PaddingTop(4).LineHorizontal(0.8f).LineColor("#0F172A");
                        col.Item().AlignCenter().Text("Merci de votre confiance !").FontSize(8f).Bold();
                        col.Item().AlignCenter().Text("CONNECT").FontSize(7f).FontColor("#64748B");
                    });
                });
            });

            var cleanRef = refNo.Replace("#", "");
            return await SaveAndOpenPdfAsync(document, $"Ticket_80mm_{cleanRef}.pdf");
        }

        public Task<string> GenerateCustomerStatementPdfAsync(
            Profile customer,
            List<TransactionWithParty> activeTransactions,
            List<TransactionWithParty> activeInvoices)
            => GeneratePartyStatementPdfAsync(isSupplier: false, customer, activeTransactions, activeInvoices);

        public Task<string> GenerateSupplierStatementPdfAsync(
            Profile supplier,
            List<TransactionWithParty> activeTransactions,
            List<TransactionWithParty> activeInvoices)
            => GeneratePartyStatementPdfAsync(isSupplier: true, supplier, activeTransactions, activeInvoices);

        private async Task<string> GeneratePartyStatementPdfAsync(
            bool isSupplier,
            Profile party,
            List<TransactionWithParty> activeTransactions,
            List<TransactionWithParty> activeInvoices)
        {
            ArgumentNullException.ThrowIfNull(party);
            var settings = await _settingsService.GetSettingsAsync();

            var partyTitle = isSupplier ? "RELEVÉ DE COMPTE FOURNISSEUR" : "RELEVÉ DE COMPTE CLIENT";
            var accentHex = isSupplier ? "#0F766E" : "#1D4ED8";
            var balance = party.TotalDebt ?? 0m;
            var volumeTitle = isSupplier ? "ACHATS NETS" : "VENTES NETTES (CA)";
            var settledTitle = isSupplier ? "RÉGLÉ SUR ACHATS" : "ENCAISSÉ SUR VENTES";
            var balanceLabel = isSupplier
                ? (balance < 0 ? "AVOIR / AVANCE FOURN." : "DETTE ACTUELLE")
                : (balance < 0 ? "AVANCE CLIENT" : "CRÉANCE ACTUELLE");

            var txList = (activeTransactions ?? new List<TransactionWithParty>()).Where(t => !t.IsCancelled).ToList();
            var invoiceCat = isSupplier ? TransactionCategory.Purchase : TransactionCategory.Sale;
            var returnCat = isSupplier ? TransactionCategory.PurchaseReturn : TransactionCategory.SaleReturn;

            var invOnly = (activeInvoices ?? new List<TransactionWithParty>())
                .Where(i => !i.IsCancelled && string.Equals(i.Category, invoiceCat, StringComparison.OrdinalIgnoreCase))
                .ToList();

            var returns = txList
                .Where(t => string.Equals(t.Category, returnCat, StringComparison.OrdinalIgnoreCase))
                .ToList();

            var openInvoices = invOnly
                .Where(i => i.RemainingAmount > 0m)
                .OrderByDescending(i => i.CreatedAt)
                .ToList();

            var grossVolume = invOnly.Sum(i => i.TotalAmount);
            var returnsTotal = returns.Sum(r => r.TotalAmount);
            var netVolume = Math.Round(grossVolume - returnsTotal, 2);
            var totalPaidOnInvoices = invOnly.Sum(i => i.AmountPaid);
            var netVolumeSubtitle = returns.Count > 0
                ? $"{invOnly.Count} fact. - {returns.Count} avoir(s) ({FormatMoney(returnsTotal)})"
                : $"{invOnly.Count} facture(s) active(s)";

            var historyRows = txList
                .OrderByDescending(t => t.CreatedAt)
                .Take(120)
                .ToList();

            var safeName = string.Join("_", (party.Name ?? (isSupplier ? "Fournisseur" : "Client")).Split(System.IO.Path.GetInvalidFileNameChars()));
            var prefix = isSupplier ? "Releve_Fournisseur" : "Releve_Client";

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.4f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9f));

                    page.Header().Element(c => ComposeReportHeader(
                        c,
                        settings,
                        partyTitle,
                        party.Name ?? "Tiers",
                        accentHex,
                        $"Tél : {party.Phone ?? "—"}  •  {txList.Count} opération(s) active(s)"));

                    page.Content().PaddingVertical(10).Column(col =>
                    {
                        col.Spacing(10);

                        // Party Info + 3 Financial KPI Cards
                        col.Item().Component(new AddressComponent(isSupplier ? "Fournisseur" : "Client", party));

                        col.Item().Row(kpis =>
                        {
                            kpis.Spacing(8);
                            void AddKpi(string label, string val, string sub, string fg)
                            {
                                kpis.RelativeItem().Border(0.6f).BorderColor("#CBD5E1").Background("#F8FAFC").Padding(8).Column(c =>
                                {
                                    c.Item().Text(label).FontSize(7.5f).Bold().FontColor("#64748B");
                                    c.Item().PaddingTop(2).Text(val).FontSize(12).Bold().FontColor(fg);
                                    c.Item().PaddingTop(1).Text(sub).FontSize(7.5f).FontColor("#475569");
                                });
                            }

                            AddKpi(volumeTitle, FormatMoney(netVolume), netVolumeSubtitle, "#0F172A");
                            AddKpi(settledTitle, FormatMoney(totalPaidOnInvoices), "Montant imputé sur factures", "#059669");
                            AddKpi(balanceLabel, FormatMoney(balance), $"{openInvoices.Count} facture(s) impayée(s)", balance > 0 ? "#DC2626" : "#059669");
                        });

                        // Open Invoices Table
                        if (openInvoices.Count > 0)
                        {
                            col.Item().Text($"Factures Ouvertes / Impayées ({openInvoices.Count})").FontSize(10.5f).Bold().FontColor("#DC2626");
                            col.Item().Table(table =>
                            {
                                table.ColumnsDefinition(c =>
                                {
                                    c.ConstantColumn(95);
                                    c.ConstantColumn(75);
                                    c.RelativeColumn();
                                    c.RelativeColumn();
                                    c.RelativeColumn();
                                });
                                table.Header(h =>
                                {
                                    static IContainer H(IContainer c) => c.Background("#1E293B").Padding(5);
                                    h.Cell().Element(H).Text("Réf. Facture").FontSize(8.5f).Bold().FontColor(Colors.White);
                                    h.Cell().Element(H).Text("Date").FontSize(8.5f).Bold().FontColor(Colors.White);
                                    h.Cell().Element(H).AlignRight().Text("Total Net (DA)").FontSize(8.5f).Bold().FontColor(Colors.White);
                                    h.Cell().Element(H).AlignRight().Text("Payé (DA)").FontSize(8.5f).Bold().FontColor(Colors.White);
                                    h.Cell().Element(H).AlignRight().Text("Reste Dû (DA)").FontSize(8.5f).Bold().FontColor(Colors.White);
                                });

                                foreach (var inv in openInvoices)
                                {
                                    static IContainer Cell(IContainer c) => c.ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4.5f);
                                    table.Cell().Element(Cell).Text(inv.DisplayReference).FontSize(8.5f).SemiBold().FontColor("#1D4ED8");
                                    table.Cell().Element(Cell).Text(AlgiersTimeHelper.FormatDate(inv.CreatedAt)).FontSize(8.5f);
                                    table.Cell().Element(Cell).AlignRight().Text($"{inv.TotalAmount:N2}").FontSize(8.5f);
                                    table.Cell().Element(Cell).AlignRight().Text($"{inv.AmountPaid:N2}").FontSize(8.5f).FontColor("#059669");
                                    table.Cell().Element(Cell).AlignRight().Text($"{inv.RemainingAmount:N2}").FontSize(8.5f).Bold().FontColor("#DC2626");
                                }

                                // Totals row
                                static IContainer Tot(IContainer c) => c.Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5);
                                table.Cell().ColumnSpan(2).Element(Tot).Text($"TOTAL FACTURES OUVERTES ({openInvoices.Count})").FontSize(8.5f).Bold().FontColor("#0F172A");
                                table.Cell().Element(Tot).AlignRight().Text($"{openInvoices.Sum(i => i.TotalAmount):N2}").FontSize(8.5f).Bold();
                                table.Cell().Element(Tot).AlignRight().Text($"{openInvoices.Sum(i => i.AmountPaid):N2}").FontSize(8.5f).Bold().FontColor("#059669");
                                table.Cell().Element(Tot).AlignRight().Text($"{openInvoices.Sum(i => i.RemainingAmount):N2}").FontSize(8.5f).Bold().FontColor("#DC2626");
                            });
                        }

                        // Full Ledger History
                        col.Item().PaddingTop(4).Text($"Historique des Opérations Actives ({txList.Count} total, {historyRows.Count} affichées)").FontSize(10.5f).Bold().FontColor("#1E293B");
                        col.Item().Table(table =>
                        {
                            table.ColumnsDefinition(c =>
                            {
                                c.ConstantColumn(80);
                                c.ConstantColumn(82);
                                c.RelativeColumn(1.45f);
                                c.ConstantColumn(60);
                                c.RelativeColumn();
                                c.RelativeColumn();
                                c.RelativeColumn();
                            });
                            table.Header(h =>
                            {
                                static IContainer H(IContainer c) => c.Background("#1E293B").Padding(5);
                                h.Cell().Element(H).Text("Réf.").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).Text("Date (Alger)").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).Text("Type & Imputation").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).Text("Mode").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).AlignRight().Text("Total (DA)").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).AlignRight().Text("Payé (DA)").FontSize(8).Bold().FontColor(Colors.White);
                                h.Cell().Element(H).AlignRight().Text("Reste (DA)").FontSize(8).Bold().FontColor(Colors.White);
                            });

                            foreach (var tx in historyRows)
                            {
                                static IContainer Cell(IContainer c) => c.ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(4);

                                var typeDesc = tx.DisplayCategoryLabel;
                                if (tx.IsPaymentTransaction)
                                    typeDesc = $"{typeDesc} • {tx.AllocationModeDetailLabel}";
                                else if (tx.IsReturnTransaction && !string.IsNullOrEmpty(tx.ParentDocRef))
                                    typeDesc = $"{typeDesc} ({tx.ParentDocRef})";

                                table.Cell().Element(Cell).Text(tx.DisplayReference).FontSize(8).SemiBold().FontColor("#3730A3");
                                table.Cell().Element(Cell).Text(AlgiersTimeHelper.FormatDateTime(tx.CreatedAt)).FontSize(7.8f);
                                WriteLocalizedText(table.Cell().Element(Cell), typeDesc, s => s.FontSize(8));
                                table.Cell().Element(Cell).Text(tx.DisplayPaymentMethod).FontSize(7.8f);
                                table.Cell().Element(Cell).AlignRight().Text($"{tx.TotalAmount:N2}").FontSize(8);
                                table.Cell().Element(Cell).AlignRight().Text($"{tx.AmountPaid:N2}").FontSize(8).FontColor("#059669");
                                table.Cell().Element(Cell).AlignRight().Text($"{tx.RemainingAmount:N2}").FontSize(8)
                                    .FontColor(tx.RemainingAmount > 0 ? "#DC2626" : "#475569");
                            }

                            static IContainer TotRow(IContainer c) => c.Background("#F1F5F9").BorderTop(1).BorderColor("#94A3B8").Padding(5);
                            table.Cell().ColumnSpan(4).Element(TotRow).Text($"TOTAUX SUR LIGNES AFFICHÉES ({historyRows.Count})").FontSize(8).Bold().FontColor("#0F172A");
                            table.Cell().Element(TotRow).AlignRight().Text($"{historyRows.Sum(t => t.TotalAmount):N2}").FontSize(8).Bold();
                            table.Cell().Element(TotRow).AlignRight().Text($"{historyRows.Sum(t => t.AmountPaid):N2}").FontSize(8).Bold().FontColor("#059669");
                            table.Cell().Element(TotRow).AlignRight().Text($"{historyRows.Sum(t => t.RemainingAmount):N2}").FontSize(8).Bold().FontColor("#DC2626");
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {partyTitle}  •  {party.Name}"));
                });
            });

            return await SaveAndOpenPdfAsync(document, $"{prefix}_{safeName}_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf");
        }
    }
}
