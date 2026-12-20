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
        private sealed class AvoirLineRenderItem
        {
            public string ProductName { get; init; } = "Produit inconnu";
            public string? Brand { get; init; }
            public string? Reference { get; init; }
            public string? OriginInfo { get; init; }
            public decimal Quantity { get; init; }
            public decimal UnitPrice { get; init; }
            public decimal DiscountPercent { get; init; }
            public decimal TotalPrice { get; init; }
        }

        public async Task<string> GenerateDevisPdfAsync(PreOrder devis, List<PreOrderItem> items, Profile client)
        {
            ArgumentNullException.ThrowIfNull(devis);
            if (string.Equals(devis.Type, "avoir_client", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(devis.Type, "avoir_fournisseur", StringComparison.OrdinalIgnoreCase))
            {
                return await GenerateAvoirPdfAsync(devis, items, client);
            }

            return await GeneratePreOrderPdfInternalAsync(devis, items ?? new List<PreOrderItem>(), client);
        }

        public async Task<string> GenerateBonDeCommandePdfAsync(PreOrder bon, List<PreOrderItem> items, Profile supplier)
        {
            ArgumentNullException.ThrowIfNull(bon);
            return await GeneratePreOrderPdfInternalAsync(bon, items ?? new List<PreOrderItem>(), supplier);
        }

        public async Task<string> GenerateAvoirPdfAsync(PreOrder avoir, List<PreOrderItem> items, Profile party)
        {
            ArgumentNullException.ThrowIfNull(avoir);
            var isSupplier = string.Equals(avoir.Type, "avoir_fournisseur", StringComparison.OrdinalIgnoreCase);
            var refNo = !string.IsNullOrWhiteSpace(avoir.ShortId)
                ? avoir.ShortId
                : (isSupplier ? "#AVF-" : "#AVR-") + ExtractShortHex(avoir.Id);

            var settlementText = string.Equals(avoir.SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
                ? (string.IsNullOrWhiteSpace(avoir.RegisterLabel) ? "Remboursement / Règlement en Espèces" : $"Espèces — {avoir.RegisterLabel}")
                : "Imputation sur Dette / Compte Tiers";

            var imputationLabel = string.Equals(avoir.SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
                ? "Espèces (Caisse)"
                : (isSupplier ? "Déduction Dette Fournisseur" : "Déduction Dette Client");

            var renderItems = (items ?? new List<PreOrderItem>()).Select(i =>
            {
                string? origin = null;
                if (!string.IsNullOrWhiteSpace(i.OriginalTransactionNumber))
                {
                    string dateStr = i.OriginalTransactionDate.HasValue
                        ? $" du {AlgiersTimeHelper.FormatDate(i.OriginalTransactionDate.Value)}"
                        : string.Empty;
                    origin = $"Facture: {i.OriginalTransactionNumber}{dateStr}";
                }
                else if (!string.IsNullOrWhiteSpace(i.OriginalTransactionId))
                {
                    var prefix = isSupplier ? "#ACH-" : "#FAC-";
                    origin = $"Origine: {prefix}{ExtractShortHex(i.OriginalTransactionId)}";
                }

                return new AvoirLineRenderItem
                {
                    ProductName = string.IsNullOrWhiteSpace(i.ProductName) ? "Produit inconnu" : i.ProductName,
                    Brand = i.ProductBrand,
                    Reference = i.ProductReference,
                    OriginInfo = origin,
                    Quantity = i.Quantity,
                    UnitPrice = i.UnitPrice,
                    DiscountPercent = i.DiscountPercent,
                    TotalPrice = i.TotalPrice
                };
            }).ToList();

            return await RenderAvoirPdfAsync(
                refNo: refNo,
                isSupplier: isSupplier,
                createdAt: avoir.CreatedAt,
                status: avoir.Status ?? "Validé",
                originRef: avoir.DisplayFactureOrigine,
                settlementText: settlementText,
                imputationLabel: imputationLabel,
                operatorName: avoir.CreatedByName,
                notes: avoir.Notes,
                headerDiscount: avoir.Discount,
                totalAmount: avoir.TotalAmount,
                isCancelled: string.Equals(avoir.Status, "Annulé", StringComparison.OrdinalIgnoreCase),
                cancelledAt: null,
                cancellationReason: null,
                party: party,
                items: renderItems);
        }

        private async Task<string> GenerateAvoirFromTransactionAsync(TransactionWithParty tx, List<TransactionItem> items)
        {
            var isSupplier = string.Equals(tx.Category, TransactionCategory.PurchaseReturn, StringComparison.OrdinalIgnoreCase);
            var party = await TryHydratePartyAsync(tx.PartyId, tx.PartyName, tx.PartyPhone) ?? new Profile
            {
                Id = tx.PartyId?.ToString() ?? string.Empty,
                Name = tx.PartyName ?? (isSupplier ? "Fournisseur N/A" : "Client N/A"),
                Phone = tx.PartyPhone
            };

            string? originRef = tx.ParentDocRef;
            if (string.IsNullOrWhiteSpace(originRef))
            {
                var firstOrig = items.Select(i => i.OriginalTransactionId).FirstOrDefault(x => !string.IsNullOrWhiteSpace(x));
                if (!string.IsNullOrWhiteSpace(firstOrig))
                    originRef = (isSupplier ? "#ACH-" : "#FAC-") + ExtractShortHex(firstOrig);
            }

            var renderItems = items.Select(i => new AvoirLineRenderItem
            {
                ProductName = string.IsNullOrWhiteSpace(i.ProductName) ? "Produit inconnu" : i.ProductName,
                Brand = i.ProductBrand,
                Reference = i.ProductReference,
                OriginInfo = !string.IsNullOrWhiteSpace(i.OriginalTransactionId)
                    ? $"Facture: {(isSupplier ? "#ACH-" : "#FAC-")}{ExtractShortHex(i.OriginalTransactionId)}"
                    : null,
                Quantity = i.Quantity,
                UnitPrice = i.UnitPrice,
                DiscountPercent = i.DiscountPercent,
                TotalPrice = i.TotalPrice
            }).ToList();

            var isCash = string.Equals(tx.PaymentMethod?.Trim(), "cash", StringComparison.OrdinalIgnoreCase)
                || string.Equals(tx.PaymentMethod?.Trim(), "espèces", StringComparison.OrdinalIgnoreCase)
                || string.Equals(tx.PaymentMethod?.Trim(), "especes", StringComparison.OrdinalIgnoreCase);

            var imputationLabel = isCash
                ? "Espèces (Caisse)"
                : (isSupplier ? "Déduction Dette Fournisseur" : "Déduction Dette Client");

            return await RenderAvoirPdfAsync(
                refNo: tx.DisplayReference,
                isSupplier: isSupplier,
                createdAt: tx.CreatedAt,
                status: tx.DisplayStatus,
                originRef: string.IsNullOrWhiteSpace(originRef) ? "Retour Libre" : originRef,
                settlementText: tx.ReturnSettlementLabel,
                imputationLabel: imputationLabel,
                operatorName: tx.DisplayDriverOrCreator == "—" ? null : tx.DisplayDriverOrCreator,
                notes: tx.Notes,
                headerDiscount: tx.Discount,
                totalAmount: tx.TotalAmount,
                isCancelled: tx.IsCancelled,
                cancelledAt: tx.CancelledAt,
                cancellationReason: tx.CancellationReason,
                party: party,
                items: renderItems);
        }

        private async Task<string> RenderAvoirPdfAsync(
            string refNo,
            bool isSupplier,
            DateTime createdAt,
            string status,
            string originRef,
            string settlementText,
            string imputationLabel,
            string? operatorName,
            string? notes,
            decimal headerDiscount,
            decimal totalAmount,
            bool isCancelled,
            DateTime? cancelledAt,
            string? cancellationReason,
            Profile? party,
            List<AvoirLineRenderItem> items)
        {
            var settings = await _settingsService.GetSettingsAsync();
            var title = isSupplier ? "BON D'AVOIR (FOURNISSEUR)" : "BON D'AVOIR (CLIENT)";
            var accentHex = isSupplier ? "#B45309" : "#4338CA";
            var partyRole = isSupplier ? "Fournisseur" : "Client";
            var cleanStatus = isCancelled ? "Annulé" : (string.IsNullOrWhiteSpace(status) ? "Validé" : status);

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.5f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9.5f));

                    page.Header().Column(hdr =>
                    {
                        hdr.Item().Row(row =>
                        {
                            row.RelativeItem(1.05f).Column(col =>
                            {
                                col.Spacing(2);
                                col.Item().Text(title).FontSize(17).Bold().FontColor(accentHex);
                                col.Item().Text($"Référence : {refNo}").FontSize(12).Bold().FontColor("#0F172A");
                                col.Item().Text($"Date : {AlgiersTimeHelper.FormatDateTime(createdAt)}").FontSize(9.5f).FontColor("#334155");
                                col.Item().Text($"Origine : {originRef}").FontSize(9.5f).SemiBold().FontColor("#475569");
                                var statusFg = cleanStatus is "Annulé" or "Annulée" ? "#DC2626"
                                    : (cleanStatus == "Validé" ? "#059669" : "#475569");
                                col.Item().PaddingTop(2).Text($"Statut : {cleanStatus.ToUpperInvariant()}").FontSize(9.5f).Bold().FontColor(statusFg);
                            });

                            row.RelativeItem(1.0f).Element(c => ComposeCompanyBrandBlock(c, settings, alignRight: true, compact: true));
                        });
                        hdr.Item().PaddingTop(8).LineHorizontal(1.5f).LineColor(accentHex);
                    });

                    page.Content().PaddingVertical(12).Column(col =>
                    {
                        col.Spacing(12);

                        if (isCancelled)
                        {
                            col.Item().Element(c => ComposeCancelledBanner(c, cancelledAt, cancellationReason));
                        }

                        col.Item().Row(row =>
                        {
                            row.Spacing(12);
                            row.RelativeItem(1.1f).Component(new AddressComponent(partyRole, party));
                            row.RelativeItem(0.9f).Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10).Column(box =>
                            {
                                box.Spacing(3);
                                box.Item().Text("MODALITÉS DE RÈGLEMENT").FontSize(8).Bold().FontColor("#64748B");
                                box.Item().Text(settlementText).FontSize(9.5f).SemiBold().FontColor(accentHex);
                                box.Item().Text($"Imputation : {imputationLabel}").FontSize(9).FontColor("#334155");
                                if (!string.IsNullOrWhiteSpace(operatorName))
                                    WritePrefixedLocalizedText(box.Item(), "Opérateur : ", operatorName, s => s.FontSize(9).FontColor("#475569"));
                            });
                        });

                        col.Item().Table(table =>
                        {
                            table.ColumnsDefinition(columns =>
                            {
                                columns.RelativeColumn(3.2f);
                                columns.ConstantColumn(48);
                                columns.ConstantColumn(78);
                                columns.ConstantColumn(58);
                                columns.ConstantColumn(88);
                            });

                            table.Header(header =>
                            {
                                void H(string label, bool right = false)
                                {
                                    var cell = header.Cell().Background("#1E293B").Padding(6);
                                    if (right) cell.AlignRight().Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                                    else cell.Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                                }
                                H("Désignation");
                                H("Qté", true);
                                H("Prix U. (DA)", true);
                                H("Rem. %", true);
                                H("Total (DA)", true);
                            });

                            foreach (var item in items)
                            {
                                table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).Column(c =>
                                {
                                    WriteLocalizedText(c.Item(), item.ProductName, s => s.FontSize(9).SemiBold().FontColor("#0F172A"));
                                    var meta = new List<string>();
                                    if (!string.IsNullOrWhiteSpace(item.Brand)) meta.Add($"Marque : {item.Brand}");
                                    if (!string.IsNullOrWhiteSpace(item.Reference)) meta.Add($"Réf : {item.Reference}");
                                    if (meta.Count > 0)
                                        c.Item().Text(string.Join("  •  ", meta)).FontSize(8).FontColor("#64748B");
                                    if (!string.IsNullOrWhiteSpace(item.OriginInfo))
                                        c.Item().Text(item.OriginInfo).FontSize(8).Italic().FontColor("#475569");
                                });

                                table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.Quantity:N0}").FontSize(9);
                                table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.UnitPrice:N2}").FontSize(9);
                                table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.DiscountPercent:N2}%").FontSize(8.5f).FontColor("#475569");
                                table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.TotalPrice:N2}").FontSize(9).SemiBold().FontColor("#0F172A");
                            }
                        });

                        if (!string.IsNullOrWhiteSpace(notes))
                        {
                            col.Item().Background("#F8FAFC").Border(0.5f).BorderColor("#E2E8F0").Padding(9).Column(n =>
                            {
                                n.Item().Text("Motif / Observations :").FontSize(8.5f).Bold().FontColor("#475569");
                                WriteLocalizedText(n.Item().PaddingTop(2), notes, s => s.FontSize(9).FontColor("#0F172A"));
                            });
                        }

                        var totalUnits = items.Sum(i => i.Quantity);
                        var grossLines = items.Count > 0
                            ? Math.Round(items.Sum(i => i.Quantity * i.UnitPrice), 2)
                            : Math.Round(totalAmount + headerDiscount, 2);
                        var netLinesTotal = items.Count > 0
                            ? Math.Round(items.Sum(i => i.TotalPrice), 2)
                            : grossLines;
                        var lineDiscounts = items.Count > 0
                            ? Math.Max(0m, Math.Round(grossLines - netLinesTotal, 2))
                            : 0m;
                        var globalDiscount = headerDiscount > 0m
                            ? Math.Round(headerDiscount, 2)
                            : (items.Count > 0 ? Math.Max(0m, Math.Round(netLinesTotal - totalAmount, 2)) : 0m);
                        var headerVariance = items.Count > 0
                            ? Math.Round(totalAmount - (netLinesTotal - globalDiscount), 2)
                            : 0m;

                        col.Item().AlignRight().Width(275).Background("#F8FAFC").Border(0.8f).BorderColor("#CBD5E1").Padding(10).Column(c =>
                        {
                            c.Spacing(4);
                            c.Item().Row(row =>
                            {
                                row.RelativeItem().Text("Quantité retournée :").FontSize(9).SemiBold().FontColor("#475569");
                                row.RelativeItem().AlignRight().Text($"{totalUnits:N0} unité(s)").FontSize(9).SemiBold();
                            });
                            if (lineDiscounts > 0 || globalDiscount > 0)
                            {
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Total Brut avant remise :").FontSize(9).FontColor("#64748B");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(grossLines)).FontSize(9);
                                });
                            }
                            if (lineDiscounts > 0)
                            {
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Remises lignes déduites :").FontSize(9).FontColor("#DC2626");
                                    row.RelativeItem().AlignRight().Text($"-{FormatMoney(lineDiscounts)}").FontSize(9).FontColor("#DC2626");
                                });
                            }
                            if (globalDiscount > 0)
                            {
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Remise Globale / Prorata :").FontSize(9).FontColor("#DC2626");
                                    row.RelativeItem().AlignRight().Text($"-{FormatMoney(globalDiscount)}").FontSize(9).FontColor("#DC2626");
                                });
                            }
                            if (Math.Abs(headerVariance) >= 0.01m)
                            {
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Écart / Ajustement net :").FontSize(9).FontColor("#475569");
                                    row.RelativeItem().AlignRight().Text($"{(headerVariance >= 0 ? "+" : "")}{FormatMoney(headerVariance)}").FontSize(9);
                                });
                            }
                            c.Item().PaddingTop(4).BorderTop(1).BorderColor("#CBD5E1").PaddingTop(5).Row(row =>
                            {
                                row.RelativeItem().Text("TOTAL NET AVOIR :").FontSize(11).Bold().FontColor("#0F172A");
                                row.RelativeItem().AlignRight().Text(FormatMoney(totalAmount)).FontSize(12).Bold().FontColor(accentHex);
                            });
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {refNo}  •  Document comptable d'avoir"));
                });
            });

            var cleanRef = refNo.Replace("#", "");
            return await SaveAndOpenPdfAsync(document, $"Avoir_{cleanRef}.pdf");
        }

        private async Task<string> GenerateInvoicePdfInternalAsync(TransactionWithParty tx, List<TransactionItem> items)
        {
            var settings = await _settingsService.GetSettingsAsync();
            var isPurchase = string.Equals(tx.Category, TransactionCategory.Purchase, StringComparison.OrdinalIgnoreCase);
            var title = isPurchase ? "FACTURE D'ACHAT" : "FACTURE";
            var accentHex = isPurchase ? "#0F766E" : "#1D4ED8";
            var partyRole = isPurchase ? "Fournisseur" : "Client";
            var refNo = tx.DisplayReference;

            var party = await TryHydratePartyAsync(tx.PartyId, tx.PartyName, tx.PartyPhone)
                ?? (string.IsNullOrWhiteSpace(tx.PartyName)
                    ? null
                    : new Profile { Id = tx.PartyId?.ToString() ?? string.Empty, Name = tx.PartyName, Phone = tx.PartyPhone });

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.5f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9.5f));

                    page.Header().Column(hdr =>
                    {
                        hdr.Item().Row(row =>
                        {
                            row.RelativeItem(1.05f).Column(col =>
                            {
                                col.Spacing(2);
                                col.Item().Text(title).FontSize(18).Bold().FontColor(accentHex);
                                col.Item().Text($"N° : {refNo}").FontSize(12).Bold().FontColor("#0F172A");
                                col.Item().Text($"Date : {AlgiersTimeHelper.FormatDateTime(tx.CreatedAt)}").FontSize(9.5f).FontColor("#334155");
                                col.Item().Text($"Source : {tx.DisplaySourceLabel}").FontSize(8.5f).FontColor("#64748B");

                                var statusColor = tx.IsCancelled ? "#DC2626"
                                    : (tx.DisplayStatus == "Payée" ? "#059669"
                                    : (tx.DisplayStatus == "Partielle" ? "#B45309" : "#DC2626"));
                                col.Item().PaddingTop(2).Text($"Statut : {tx.DisplayStatus.ToUpperInvariant()}").FontSize(9.5f).Bold().FontColor(statusColor);
                            });

                            row.RelativeItem(1.0f).Element(c => ComposeCompanyBrandBlock(c, settings, alignRight: true, compact: true));
                        });
                        hdr.Item().PaddingTop(8).LineHorizontal(1.5f).LineColor(accentHex);
                    });

                    page.Content().PaddingVertical(12).Column(col =>
                    {
                        col.Spacing(12);

                        if (tx.IsCancelled)
                        {
                            col.Item().Element(c => ComposeCancelledBanner(c, tx.CancelledAt, tx.CancellationReason));
                        }

                        col.Item().Row(row =>
                        {
                            row.Spacing(12);
                            if (party != null)
                                row.RelativeItem(1.1f).Component(new AddressComponent(partyRole, party));
                            else
                                row.RelativeItem(1.1f).Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10)
                                    .Text($"{partyRole} : Comptoir / Non spécifié").FontSize(9.5f).SemiBold().FontColor("#475569");

                            row.RelativeItem(0.9f).Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10).Column(meta =>
                            {
                                meta.Spacing(3);
                                meta.Item().Text("INFORMATIONS DE RÈGLEMENT").FontSize(8).Bold().FontColor("#64748B");
                                meta.Item().Text($"Mode : {tx.DisplayPaymentMethod}").FontSize(9.5f).SemiBold().FontColor("#0F172A");
                                if (tx.DisplayDriverOrCreator != "—")
                                    meta.Item().Text($"{(isPurchase ? "Opérateur" : "Livreur / Opér.")} : {tx.DisplayDriverOrCreator}").FontSize(9).FontColor("#334155");

                                if (tx.DebtBefore != 0 || tx.DebtAfter != 0)
                                {
                                    bool hasLaterAdjustments = Math.Abs(
                                        Math.Round(tx.DebtAfter, 2) - Math.Round(tx.DebtBefore + (tx.TotalAmount - tx.AmountPaid), 2)) >= 0.01m;

                                    meta.Item().PaddingTop(3).LineHorizontal(0.5f).LineColor("#E2E8F0");
                                    if (hasLaterAdjustments)
                                    {
                                        meta.Item().PaddingTop(2).Text($"Solde avant (à créat.) : {FormatMoney(tx.DebtBefore)}").FontSize(8f).FontColor("#64748B");
                                        meta.Item().Text($"Solde après (à créat.) : {FormatMoney(tx.DebtAfter)}").FontSize(8f).SemiBold().FontColor("#475569");
                                        if (party?.TotalDebt.HasValue == true)
                                        {
                                            var liveDebt = party.TotalDebt.Value;
                                            meta.Item().Text($"Solde compte actuel : {FormatMoney(liveDebt)}")
                                                .FontSize(9).Bold().FontColor(liveDebt > 0 ? "#DC2626" : "#059669");
                                        }
                                        meta.Item().Text("Ajusté par règlements / avoirs ultérieurs").FontSize(7.5f).Italic().FontColor("#64748B");
                                    }
                                    else
                                    {
                                        meta.Item().PaddingTop(2).Text($"Solde avant : {FormatMoney(tx.DebtBefore)}").FontSize(8.5f).FontColor("#475569");
                                        meta.Item().Text($"Nouveau solde : {FormatMoney(tx.DebtAfter)}")
                                            .FontSize(9).Bold().FontColor(tx.DebtAfter > 0 ? "#DC2626" : "#059669");
                                    }
                                }
                            });
                        });

                        if (items.Count > 0)
                        {
                            col.Item().Element(x => ComposeTransactionTable(x, items));
                        }

                        var grossSubtotal = items.Count > 0
                            ? Math.Round(items.Sum(i => i.Quantity * i.UnitPrice), 2)
                            : Math.Round(tx.TotalAmount + tx.Discount, 2);
                        var netItemsTotal = items.Count > 0
                            ? Math.Round(items.Sum(i => i.TotalPrice), 2)
                            : grossSubtotal;
                        var lineDiscounts = items.Count > 0
                            ? Math.Max(0m, Math.Round(grossSubtotal - netItemsTotal, 2))
                            : 0m;
                        var globalDiscount = tx.Discount > 0
                            ? tx.Discount
                            : (items.Count > 0 ? Math.Max(0m, Math.Round(netItemsTotal - tx.TotalAmount, 2)) : 0m);

                        col.Item().Row(bottomRow =>
                        {
                            bottomRow.Spacing(14);

                            bottomRow.RelativeItem(1.0f).Column(left =>
                            {
                                if (!string.IsNullOrWhiteSpace(tx.Notes))
                                {
                                    left.Item().Background("#F8FAFC").Border(0.5f).BorderColor("#E2E8F0").Padding(9).Column(n =>
                                    {
                                        n.Item().Text("Notes / Observations :").FontSize(8.5f).Bold().FontColor("#475569");
                                        WriteLocalizedText(n.Item().PaddingTop(2), tx.Notes, s => s.FontSize(9).FontColor("#0F172A"));
                                    });
                                }
                            });

                            bottomRow.ConstantItem(265).Background("#F8FAFC").Border(0.8f).BorderColor("#CBD5E1").Padding(10).Column(c =>
                            {
                                c.Spacing(4);
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Sous-total Brut :").FontSize(9).SemiBold().FontColor("#475569");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(grossSubtotal)).FontSize(9);
                                });

                                if (lineDiscounts > 0)
                                {
                                    c.Item().Row(row =>
                                    {
                                        row.RelativeItem().Text("Remises Lignes :").FontSize(9).FontColor("#DC2626");
                                        row.RelativeItem().AlignRight().Text($"-{FormatMoney(lineDiscounts)}").FontSize(9).FontColor("#DC2626");
                                    });
                                }

                                if (globalDiscount > 0)
                                {
                                    c.Item().Row(row =>
                                    {
                                        row.RelativeItem().Text("Remise Globale :").FontSize(9).FontColor("#DC2626");
                                        row.RelativeItem().AlignRight().Text($"-{FormatMoney(globalDiscount)}").FontSize(9).FontColor("#DC2626");
                                    });
                                }

                                c.Item().PaddingTop(3).BorderTop(1).BorderColor("#CBD5E1").PaddingTop(4).Row(row =>
                                {
                                    row.RelativeItem().Text("TOTAL NET :").FontSize(11.5f).Bold().FontColor("#0F172A");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(tx.TotalAmount)).FontSize(12).Bold().FontColor(accentHex);
                                });

                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Montant Payé :").FontSize(9.5f).SemiBold().FontColor("#334155");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(tx.AmountPaid)).FontSize(9.5f).Bold().FontColor("#059669");
                                });

                                var remaining = tx.RemainingAmount;
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Reste à Payer :").FontSize(9.5f).SemiBold().FontColor("#334155");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(remaining))
                                        .FontSize(10).Bold().FontColor(remaining > 0 ? "#DC2626" : "#059669");
                                });
                            });
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {refNo}  •  Merci de votre confiance !"));
                });
            });

            var filePrefix = isPurchase ? "Facture_Achat" : "Facture";
            var cleanRef = refNo.Replace("#", "");
            return await SaveAndOpenPdfAsync(document, $"{filePrefix}_{cleanRef}.pdf");
        }

        private async Task<string> GeneratePaymentReceiptPdfInternalAsync(TransactionWithParty tx)
        {
            var settings = await _settingsService.GetSettingsAsync();
            var isSupplier = string.Equals(tx.Category, TransactionCategory.SupplierPayment, StringComparison.OrdinalIgnoreCase);
            var title = isSupplier ? "REÇU DE RÈGLEMENT FOURNISSEUR" : "REÇU DE PAIEMENT CLIENT";
            var accentHex = isSupplier ? "#1D4ED8" : "#059669";
            var partyRole = isSupplier ? "Fournisseur" : "Client";
            var refNo = tx.DisplayReference;

            var party = await TryHydratePartyAsync(tx.PartyId, tx.PartyName, tx.PartyPhone) ?? new Profile
            {
                Id = tx.PartyId?.ToString() ?? string.Empty,
                Name = tx.PartyName ?? (isSupplier ? "Fournisseur N/A" : "Client N/A"),
                Phone = tx.PartyPhone
            };

            var imputationText = tx.IsExclusivePayment
                ? (string.IsNullOrEmpty(tx.ParentDocRef)
                    ? "Paiement Exclusif (Hors FIFO)"
                    : $"Paiement Exclusif sur {tx.ParentDocRef}")
                : "Allocation Automatique (FIFO)";

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.6f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 10f));

                    page.Header().Column(hdr =>
                    {
                        hdr.Item().Row(row =>
                        {
                            row.RelativeItem(1.05f).Column(col =>
                            {
                                col.Spacing(2.5f);
                                col.Item().Text(title).FontSize(16.5f).Bold().FontColor(accentHex);
                                col.Item().Text($"N° Reçu : {refNo}").FontSize(12).Bold().FontColor("#0F172A");
                                col.Item().Text($"Date & Heure : {AlgiersTimeHelper.FormatDateTime(tx.CreatedAt)}").FontSize(9.5f).FontColor("#334155");
                                var statusColor = tx.IsCancelled ? "#DC2626" : accentHex;
                                col.Item().PaddingTop(2).Text($"Statut : {tx.DisplayStatus.ToUpperInvariant()}").FontSize(9.5f).Bold().FontColor(statusColor);
                            });

                            row.RelativeItem(1.0f).Element(c => ComposeCompanyBrandBlock(c, settings, alignRight: true, compact: true));
                        });
                        hdr.Item().PaddingTop(8).LineHorizontal(1.5f).LineColor(accentHex);
                    });

                    page.Content().PaddingVertical(16).Column(col =>
                    {
                        col.Spacing(14);

                        if (tx.IsCancelled)
                        {
                            col.Item().Element(c => ComposeCancelledBanner(c, tx.CancelledAt, tx.CancellationReason));
                        }

                        col.Item().Row(row =>
                        {
                            row.Spacing(12);
                            row.RelativeItem(1.05f).Component(new AddressComponent(partyRole, party));
                            row.RelativeItem(0.95f).Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10).Column(box =>
                            {
                                box.Spacing(4);
                                box.Item().Text("DÉTAILS DE L'OPÉRATION").FontSize(8).Bold().FontColor("#64748B");
                                box.Item().Text($"Mode de règlement : {tx.DisplayPaymentMethod}").FontSize(9.5f).SemiBold().FontColor("#0F172A");
                                box.Item().Text($"Imputation : {imputationText}").FontSize(9.5f).Bold().FontColor(tx.IsExclusivePayment ? "#6D28D9" : "#1D4ED8");
                                box.Item().Text($"Origine : {tx.DisplaySourceLabel}").FontSize(8.5f).FontColor("#475569");
                                if (tx.DisplayDriverOrCreator != "—")
                                    box.Item().Text($"Opérateur / Caissier : {tx.DisplayDriverOrCreator}").FontSize(9).FontColor("#334155");
                            });
                        });

                        // Prominent balance progression strip
                        col.Item().Row(strip =>
                        {
                            strip.Spacing(10);

                            void AddBalanceCard(string label, string val, string fg, string bg, string border)
                            {
                                strip.RelativeItem().Background(bg).Border(0.8f).BorderColor(border).Padding(12).Column(c =>
                                {
                                    c.Item().Text(label).FontSize(8).Bold().FontColor("#64748B");
                                    c.Item().PaddingTop(4).Text(val).FontSize(14.5f).Bold().FontColor(fg);
                                });
                            }

                            AddBalanceCard("SOLDE AVANT OPÉRATION", FormatMoney(tx.DebtBefore), "#334155", "#F8FAFC", "#CBD5E1");
                            AddBalanceCard(isSupplier ? "MONTANT RÉGLÉ" : "MONTANT ENCAISSÉ", FormatMoney(tx.TotalAmount), accentHex, isSupplier ? "#EFF6FF" : "#ECFDF5", accentHex);
                            AddBalanceCard("NOUVEAU SOLDE", FormatMoney(tx.DebtAfter), tx.DebtAfter > 0 ? "#DC2626" : "#059669", "#F8FAFC", "#CBD5E1");
                        });

                        if (!string.IsNullOrWhiteSpace(tx.Notes))
                        {
                            col.Item().Background("#F8FAFC").Border(0.5f).BorderColor("#E2E8F0").Padding(10).Column(n =>
                            {
                                n.Item().Text("Motif / Référence Pièce :").FontSize(8.5f).Bold().FontColor("#475569");
                                WriteLocalizedText(n.Item().PaddingTop(3), tx.Notes, s => s.FontSize(9.5f).FontColor("#0F172A"));
                            });
                        }

                        col.Item().PaddingTop(16).Row(sig =>
                        {
                            sig.Spacing(20);
                            sig.RelativeItem().Border(0.6f).BorderColor("#CBD5E1").Padding(10).Height(72).Column(c =>
                            {
                                c.Item().Text("Signature & Cachet Entreprise").FontSize(8.5f).Bold().FontColor("#475569");
                            });
                            sig.RelativeItem().Border(0.6f).BorderColor("#CBD5E1").Padding(10).Height(72).Column(c =>
                            {
                                c.Item().Text($"Signature {partyRole}").FontSize(8.5f).Bold().FontColor("#475569");
                            });
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {refNo}  •  Justificatif officiel de règlement"));
                });
            });

            var cleanRef = refNo.Replace("#", "");
            var prefix = isSupplier ? "Recu_Fournisseur" : "Recu_Client";
            return await SaveAndOpenPdfAsync(document, $"{prefix}_{cleanRef}.pdf");
        }

        private async Task<string> GeneratePreOrderPdfInternalAsync(PreOrder doc, List<PreOrderItem> items, Profile? party)
        {
            var settings = await _settingsService.GetSettingsAsync();
            var isBc = string.Equals(doc.Type, "bon_commande", StringComparison.OrdinalIgnoreCase);
            var title = isBc ? "BON DE COMMANDE" : "FACTURE PROFORMA";
            var accentHex = isBc ? "#0F766E" : "#1D4ED8";
            var refPrefix = isBc ? "BC" : "PRO";
            var shortHex = ExtractShortHex(doc.Id);
            var refNo = $"#{refPrefix}-{shortHex}";
            var partyRole = isBc ? "Fournisseur" : "Client";

            if (party == null && Guid.TryParse(doc.PartyId, out var pid))
                party = await TryHydratePartyAsync(pid, doc.PartyName, doc.PartyPhone);

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(1.5f, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(s => BaseTextStyle(s, 9.5f));

                    page.Header().Column(hdr =>
                    {
                        hdr.Item().Row(row =>
                        {
                            row.RelativeItem(1.05f).Column(col =>
                            {
                                col.Spacing(2);
                                col.Item().Text(title).FontSize(17.5f).Bold().FontColor(accentHex);
                                col.Item().Text($"N° : {refNo}").FontSize(12).Bold().FontColor("#0F172A");
                                col.Item().Text($"Date : {AlgiersTimeHelper.FormatDateTime(doc.CreatedAt)}").FontSize(9.5f).FontColor("#334155");
                                if (doc.ValidUntil.HasValue)
                                    col.Item().Text($"Valable jusqu'au : {AlgiersTimeHelper.FormatDate(doc.ValidUntil.Value)}").FontSize(9.5f).SemiBold().FontColor("#475569");
                                if (!string.IsNullOrWhiteSpace(doc.Status))
                                    col.Item().PaddingTop(2).Text($"Statut : {doc.Status.ToUpperInvariant()}").FontSize(9).Bold().FontColor("#475569");
                            });

                            row.RelativeItem(1.0f).Element(c => ComposeCompanyBrandBlock(c, settings, alignRight: true, compact: true));
                        });
                        hdr.Item().PaddingTop(8).LineHorizontal(1.5f).LineColor(accentHex);
                    });

                    page.Content().PaddingVertical(12).Column(col =>
                    {
                        col.Spacing(12);

                        col.Item().Row(row =>
                        {
                            row.Spacing(12);
                            row.RelativeItem(1.1f).Component(new AddressComponent(partyRole, party));
                            row.RelativeItem(0.9f).Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10).Column(info =>
                            {
                                info.Spacing(3);
                                info.Item().Text("INFORMATIONS DOCUMENT").FontSize(8).Bold().FontColor("#64748B");
                                info.Item().Text($"Articles : {items.Count} ligne(s)").FontSize(9).FontColor("#334155");
                                if (!string.IsNullOrWhiteSpace(doc.CreatedByName))
                                    info.Item().Text($"Établi par : {doc.CreatedByName}").FontSize(9).FontColor("#334155");
                                if (doc.IsConverted && !string.IsNullOrWhiteSpace(doc.ConvertedTransactionId))
                                    info.Item().Text($"Converti en : {(isBc ? "#ACH-" : "#FAC-")}{ExtractShortHex(doc.ConvertedTransactionId)}").FontSize(8.5f).SemiBold().FontColor("#059669");
                            });
                        });

                        col.Item().Element(x => ComposePreOrderTable(x, items));

                        var grossSubtotal = items.Count > 0
                            ? Math.Round(items.Sum(i => i.Quantity * i.UnitPrice), 2)
                            : Math.Round(doc.TotalAmount + doc.Discount, 2);
                        var netItemsTotal = items.Count > 0
                            ? Math.Round(items.Sum(i => i.TotalPrice), 2)
                            : grossSubtotal;
                        var lineDiscounts = items.Count > 0
                            ? Math.Max(0m, Math.Round(grossSubtotal - netItemsTotal, 2))
                            : 0m;
                        var globalDiscount = doc.Discount > 0
                            ? doc.Discount
                            : (items.Count > 0 ? Math.Max(0m, Math.Round(netItemsTotal - doc.TotalAmount, 2)) : 0m);

                        col.Item().Row(bottomRow =>
                        {
                            bottomRow.Spacing(14);
                            bottomRow.RelativeItem(1.0f).Column(left =>
                            {
                                if (!string.IsNullOrWhiteSpace(doc.Notes))
                                {
                                    left.Item().Background("#F8FAFC").Border(0.5f).BorderColor("#E2E8F0").Padding(9).Column(n =>
                                    {
                                        n.Item().Text("Notes / Conditions Commerciales :").FontSize(8.5f).Bold().FontColor("#475569");
                                        WriteLocalizedText(n.Item().PaddingTop(2), doc.Notes, s => s.FontSize(9).FontColor("#0F172A"));
                                    });
                                }
                            });

                            bottomRow.ConstantItem(260).Background("#F8FAFC").Border(0.8f).BorderColor("#CBD5E1").Padding(10).Column(c =>
                            {
                                c.Spacing(4);
                                c.Item().Row(row =>
                                {
                                    row.RelativeItem().Text("Sous-total Brut :").FontSize(9).SemiBold().FontColor("#475569");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(grossSubtotal)).FontSize(9);
                                });
                                if (lineDiscounts > 0)
                                {
                                    c.Item().Row(row =>
                                    {
                                        row.RelativeItem().Text("Remises Lignes :").FontSize(9).FontColor("#DC2626");
                                        row.RelativeItem().AlignRight().Text($"-{FormatMoney(lineDiscounts)}").FontSize(9).FontColor("#DC2626");
                                    });
                                }
                                if (globalDiscount > 0)
                                {
                                    c.Item().Row(row =>
                                    {
                                        row.RelativeItem().Text("Remise Globale :").FontSize(9).FontColor("#DC2626");
                                        row.RelativeItem().AlignRight().Text($"-{FormatMoney(globalDiscount)}").FontSize(9).FontColor("#DC2626");
                                    });
                                }
                                c.Item().PaddingTop(4).BorderTop(1).BorderColor("#CBD5E1").PaddingTop(5).Row(row =>
                                {
                                    row.RelativeItem().Text("TOTAL NET :").FontSize(11.5f).Bold().FontColor("#0F172A");
                                    row.RelativeItem().AlignRight().Text(FormatMoney(doc.TotalAmount)).FontSize(12).Bold().FontColor(accentHex);
                                });
                            });
                        });
                    });

                    page.Footer().Element(c => ComposePageFooter(c, $"CONNECT  •  {refNo}  •  Merci de votre confiance !"));
                });
            });

            var filePrefix = isBc ? "Bon_Commande" : "Proforma";
            return await SaveAndOpenPdfAsync(document, $"{filePrefix}_{shortHex}.pdf");
        }

        private static void ComposeCancelledBanner(IContainer container, DateTime? cancelledAt, string? reason)
        {
            var whenStr = cancelledAt.HasValue ? $" le {AlgiersTimeHelper.FormatDateTime(cancelledAt.Value)}" : string.Empty;
            var reasonStr = !string.IsNullOrWhiteSpace(reason) ? $"  •  Motif : {reason.Trim()}" : string.Empty;
            container.Background("#FEF2F2").Border(1).BorderColor("#FCA5A5").Padding(8).Column(c =>
            {
                c.Item().Text($"DOCUMENT ANNULÉ{whenStr}").FontSize(10).Bold().FontColor("#B91C1C");
                if (!string.IsNullOrWhiteSpace(reasonStr))
                    WriteLocalizedText(c.Item().PaddingTop(2), $"Motif : {reason!.Trim()}", s => s.FontSize(9).FontColor("#991B1B"));
            });
        }

        private static void ComposeTransactionTable(IContainer container, List<TransactionItem> items)
        {
            container.Table(table =>
            {
                table.ColumnsDefinition(columns =>
                {
                    columns.RelativeColumn(3.2f);
                    columns.ConstantColumn(48);
                    columns.ConstantColumn(78);
                    columns.ConstantColumn(58);
                    columns.ConstantColumn(88);
                });

                table.Header(header =>
                {
                    void H(string label, bool right = false)
                    {
                        var cell = header.Cell().Background("#1E293B").Padding(6);
                        if (right) cell.AlignRight().Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                        else cell.Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                    }
                    H("Désignation");
                    H("Qté", true);
                    H("Prix U. (DA)", true);
                    H("Rem. %", true);
                    H("Total (DA)", true);
                });

                foreach (var item in items)
                {
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).Column(c =>
                    {
                        WriteLocalizedText(c.Item(), string.IsNullOrWhiteSpace(item.ProductName) ? "Produit inconnu" : item.ProductName,
                            s => s.FontSize(9).SemiBold().FontColor("#0F172A"));

                        var meta = new List<string>();
                        if (!string.IsNullOrWhiteSpace(item.ProductBrand)) meta.Add($"Marque : {item.ProductBrand}");
                        if (!string.IsNullOrWhiteSpace(item.ProductReference)) meta.Add($"Réf : {item.ProductReference}");
                        if (meta.Count > 0)
                            c.Item().Text(string.Join("  •  ", meta)).FontSize(8).FontColor("#64748B");
                    });

                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.Quantity:N0}").FontSize(9);
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.UnitPrice:N2}").FontSize(9);
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.DiscountPercent:N2}%").FontSize(8.5f).FontColor("#475569");
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.TotalPrice:N2}").FontSize(9).SemiBold().FontColor("#0F172A");
                }
            });
        }

        private static void ComposePreOrderTable(IContainer container, List<PreOrderItem> items)
        {
            container.Table(table =>
            {
                table.ColumnsDefinition(columns =>
                {
                    columns.RelativeColumn(3.2f);
                    columns.ConstantColumn(48);
                    columns.ConstantColumn(78);
                    columns.ConstantColumn(58);
                    columns.ConstantColumn(88);
                });

                table.Header(header =>
                {
                    void H(string label, bool right = false)
                    {
                        var cell = header.Cell().Background("#1E293B").Padding(6);
                        if (right) cell.AlignRight().Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                        else cell.Text(label).FontSize(8.5f).Bold().FontColor(Colors.White);
                    }
                    H("Désignation");
                    H("Qté", true);
                    H("Prix U. (DA)", true);
                    H("Rem. %", true);
                    H("Total (DA)", true);
                });

                foreach (var item in items)
                {
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).Column(c =>
                    {
                        WriteLocalizedText(c.Item(), string.IsNullOrWhiteSpace(item.ProductName) ? "Produit inconnu" : item.ProductName,
                            s => s.FontSize(9).SemiBold().FontColor("#0F172A"));

                        var meta = new List<string>();
                        if (!string.IsNullOrWhiteSpace(item.ProductBrand)) meta.Add($"Marque : {item.ProductBrand}");
                        if (!string.IsNullOrWhiteSpace(item.ProductReference)) meta.Add($"Réf : {item.ProductReference}");
                        if (meta.Count > 0)
                            c.Item().Text(string.Join("  •  ", meta)).FontSize(8).FontColor("#64748B");
                    });

                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.Quantity:N0}").FontSize(9);
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.UnitPrice:N2}").FontSize(9);
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.DiscountPercent:N2}%").FontSize(8.5f).FontColor("#475569");
                    table.Cell().ShowEntire().BorderBottom(0.5f).BorderColor("#E2E8F0").Padding(6).AlignRight().Text($"{item.TotalPrice:N2}").FontSize(9).SemiBold().FontColor("#0F172A");
                }
            });
        }

        private static string ExtractShortHex(string? id)
        {
            var hex = (id ?? string.Empty).Replace("-", "").Trim();
            if (hex.Length == 0) return "00000000";
            return (hex.Length > 8 ? hex[..8] : hex).ToUpperInvariant();
        }
    }
}
