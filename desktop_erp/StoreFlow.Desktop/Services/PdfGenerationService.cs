using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using QuestPDF.Fluent;
using QuestPDF.Helpers;
using QuestPDF.Infrastructure;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPdfGenerationService
    {
        Task<string> GenerateDevisPdfAsync(PreOrder devis, List<PreOrderItem> items, Profile client);
        Task<string> GenerateBonDeCommandePdfAsync(PreOrder bon, List<PreOrderItem> items, Profile supplier);
        Task<string> GenerateAvoirPdfAsync(PreOrder avoir, List<PreOrderItem> items, Profile party);
        Task<string> GenerateTransactionPdfAsync(TransactionWithParty transaction, List<TransactionItem> items);
    }

    public class PdfGenerationService : IPdfGenerationService
    {
        private readonly ICompanySettingsService _settingsService;

        public PdfGenerationService(ICompanySettingsService settingsService)
        {
            _settingsService = settingsService;
            QuestPDF.Settings.License = LicenseType.Community;
        }

        public async Task<string> GenerateBonDeCommandePdfAsync(PreOrder bon, List<PreOrderItem> items, Profile supplier)
        {
            return await GenerateDevisPdfAsync(bon, items, supplier);
        }

        public async Task<string> GenerateAvoirPdfAsync(PreOrder avoir, List<PreOrderItem> items, Profile party)
        {
            return await GenerateDevisPdfAsync(avoir, items, party);
        }

        public async Task<string> GenerateTransactionPdfAsync(TransactionWithParty transaction, List<TransactionItem> items)
        {
            var companySettings = await _settingsService.GetSettingsAsync();

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(2, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(x => x.FontSize(11).FontFamily(Fonts.Arial));

                    page.Header().Element(x => ComposeTransactionHeader(x, transaction, companySettings));
                    page.Content().Element(x => ComposeTransactionContent(x, transaction, items));
                    page.Footer().Element(x => ComposeTransactionFooter(x, transaction));
                });
            });

            var prefix = transaction.Category?.ToLower() switch
            {
                "sale" => "Facture",
                "purchase" => "Facture_Achat",
                "customer_payment" => "Recu",
                "supplier_payment" => "Recu",
                _ => "Document"
            };
            var tempPath = Path.Combine(Path.GetTempPath(), $"{prefix}_{transaction.Id.ToString().Substring(0, 8)}.pdf");
            document.GeneratePdf(tempPath);

            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = tempPath,
                    UseShellExecute = true
                });
            }
            catch { }

            return tempPath;
        }

        private void ComposeTransactionHeader(IContainer container, TransactionWithParty transaction, CompanySettings settings)
        {
            var title = transaction.Category?.ToLower() switch
            {
                "sale" => "FACTURE",
                "purchase" => "FACTURE D'ACHAT",
                "customer_payment" => "REÇU DE PAIEMENT CLIENT",
                "supplier_payment" => "REÇU DE PAIEMENT FOURNISSEUR",
                _ => "TRANSACTION"
            };
            var date = transaction.LocalCreatedAt.ToString("dd/MM/yyyy HH:mm");
            var refNo = $"{title.Substring(0, 3)}-{transaction.LocalCreatedAt:yyyy}-{transaction.Id.ToString().Substring(0, 5).ToUpper()}";

            container.Row(row =>
            {
                row.RelativeItem().Column(column =>
                {
                    column.Item().Text(title).FontSize(20).SemiBold().FontColor(Colors.Blue.Darken2);
                    column.Item().Text($"N°: {refNo}").FontSize(14);
                    column.Item().Text($"Date: {date}").FontSize(12);
                    
                    if (transaction.IsCancelled)
                    {
                        column.Item().PaddingTop(5).Text("ANNULÉE").FontSize(16).Bold().FontColor(Colors.Red.Medium);
                    }
                });

                row.RelativeItem().AlignRight().Column(column =>
                {
                    if (!string.IsNullOrWhiteSpace(settings.LogoPath) && File.Exists(settings.LogoPath))
                    {
                        column.Item().Width(100).Image(settings.LogoPath);
                    }
                    column.Item().AlignRight().Text(settings.CompanyName).FontSize(16).SemiBold();
                    if (!string.IsNullOrWhiteSpace(settings.Address)) column.Item().AlignRight().Text(settings.Address);
                    if (!string.IsNullOrWhiteSpace(settings.Phone)) column.Item().AlignRight().Text($"Tél: {settings.Phone}");
                    if (!string.IsNullOrWhiteSpace(settings.Email)) column.Item().AlignRight().Text($"Email: {settings.Email}");
                });
            });
        }

        private void ComposeTransactionContent(IContainer container, TransactionWithParty transaction, List<TransactionItem> items)
        {
            container.PaddingVertical(1, Unit.Centimetre).Column(column =>
            {
                column.Spacing(20);

                column.Item().Row(row =>
                {
                    var partyRole = transaction.Category?.ToLower() == "purchase" || transaction.Category?.ToLower() == "supplier_payment" ? "Fournisseur" : "Client";
                    row.RelativeItem().Component(new TransactionAddressComponent(partyRole, transaction.PartyName, transaction.PartyPhone));
                });

                if (items != null && items.Count > 0)
                {
                    column.Item().Element(x => ComposeTransactionTable(x, items));
                }

                var subtotal = transaction.TotalAmount + transaction.Discount;
                column.Item().AlignRight().Width(250).PaddingTop(10).Column(c =>
                {
                    c.Item().BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingBottom(5).Row(row =>
                    {
                        row.RelativeItem().Text("Sous-total:").SemiBold();
                        row.RelativeItem().AlignRight().Text($"{subtotal:N2} DA");
                    });
                    
                    if (transaction.Discount > 0)
                    {
                        c.Item().BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingVertical(5).Row(row =>
                        {
                            row.RelativeItem().Text("Remise globale:").SemiBold();
                            row.RelativeItem().AlignRight().Text($"{transaction.Discount:N2} DA").FontColor(Colors.Red.Medium);
                        });
                    }
                    
                    c.Item().PaddingVertical(5).Row(row =>
                    {
                        row.RelativeItem().Text("Total Net:").FontSize(14).SemiBold();
                        row.RelativeItem().AlignRight().Text($"{transaction.TotalAmount:N2} DA").FontSize(14).SemiBold().FontColor(Colors.Blue.Darken2);
                    });
                    
                    c.Item().BorderTop(1).BorderColor(Colors.Grey.Lighten2).PaddingTop(5).Row(row =>
                    {
                        row.RelativeItem().Text("Montant Payé:").SemiBold();
                        row.RelativeItem().AlignRight().Text($"{transaction.AmountPaid:N2} DA").FontColor(Colors.Green.Darken2);
                    });
                    
                    var remaining = transaction.TotalAmount - transaction.AmountPaid;
                    c.Item().PaddingTop(5).Row(row =>
                    {
                        row.RelativeItem().Text("Reste à Payer:").SemiBold();
                        row.RelativeItem().AlignRight().Text($"{remaining:N2} DA").FontColor(remaining > 0 ? Colors.Red.Medium : Colors.Green.Darken2);
                    });
                });
            });
        }

        private void ComposeTransactionTable(IContainer container, List<TransactionItem> items)
        {
            container.Table(table =>
            {
                table.ColumnsDefinition(columns =>
                {
                    columns.RelativeColumn(3); // Désignation
                    columns.RelativeColumn();  // Qté
                    columns.RelativeColumn();  // Prix U.
                    columns.RelativeColumn();  // Remise %
                    columns.RelativeColumn();  // Total
                });

                table.Header(header =>
                {
                    header.Cell().Element(CellStyle).Text("Désignation");
                    header.Cell().Element(CellStyle).AlignRight().Text("Qté");
                    header.Cell().Element(CellStyle).AlignRight().Text("Prix U.");
                    header.Cell().Element(CellStyle).AlignRight().Text("Remise %");
                    header.Cell().Element(CellStyle).AlignRight().Text("Total");

                    static IContainer CellStyle(IContainer container)
                    {
                        return container.DefaultTextStyle(x => x.SemiBold()).PaddingVertical(5).BorderBottom(1).BorderColor(Colors.Black);
                    }
                });

                foreach (var item in items)
                {
                    table.Cell().Element(CellStyle).Text(text =>
                    {
                        text.Span(item.ProductName ?? "Produit inconnu").SemiBold();
                        
                        if (!string.IsNullOrWhiteSpace(item.ProductBrand))
                        {
                            text.Span($"\nMarque: {item.ProductBrand}").FontSize(10).FontColor(Colors.Grey.Darken2);
                        }
                        
                        if (!string.IsNullOrWhiteSpace(item.ProductReference))
                        {
                            text.Span($" | Réf: {item.ProductReference}").FontSize(10).FontColor(Colors.Grey.Darken2);
                        }
                    });
                    table.Cell().Element(CellStyle).AlignRight().Text(item.Quantity.ToString());
                    table.Cell().Element(CellStyle).AlignRight().Text($"{item.UnitPrice:N2}");
                    table.Cell().Element(CellStyle).AlignRight().Text($"{item.DiscountPercent:N2}%");
                    table.Cell().Element(CellStyle).AlignRight().Text($"{item.TotalPrice:N2}");

                    static IContainer CellStyle(IContainer container)
                    {
                        return container.BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingVertical(5);
                    }
                }
            });
        }

        private void ComposeTransactionFooter(IContainer container, TransactionWithParty transaction)
        {
            container.AlignCenter().Text(x =>
            {
                x.Span("Merci de votre confiance !").SemiBold();
            });
        }

        public async Task<string> GenerateDevisPdfAsync(PreOrder devis, List<PreOrderItem> items, Profile client)
        {
            var companySettings = await _settingsService.GetSettingsAsync();

            var document = Document.Create(container =>
            {
                container.Page(page =>
                {
                    page.Size(PageSizes.A4);
                    page.Margin(2, Unit.Centimetre);
                    page.PageColor(Colors.White);
                    page.DefaultTextStyle(x => x.FontSize(11).FontFamily(Fonts.Arial));

                    page.Header().Element(x => ComposeHeader(x, devis, companySettings));
                    page.Content().Element(x => ComposeContent(x, devis, items, client));
                    page.Footer().Element(x => ComposeFooter(x, devis));
                });
            });

            var prefix = devis.Type switch
            {
                "bon_commande" => "BC",
                "avoir_client" => "Avoir",
                "avoir_fournisseur" => "Avoir",
                _ => "Devis"
            };
            var tempPath = Path.Combine(Path.GetTempPath(), $"{prefix}_{devis.Id.Substring(0, 8)}.pdf");
            document.GeneratePdf(tempPath);

            // Open the PDF
            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = tempPath,
                    UseShellExecute = true
                });
            }
            catch { }

            return tempPath;
        }

        private void ComposeHeader(IContainer container, PreOrder devis, CompanySettings settings)
        {
            var title = devis.Type switch
            {
                "bon_commande" => "BON DE COMMANDE",
                "avoir_client" => "BON D'AVOIR (CLIENT)",
                "avoir_fournisseur" => "BON D'AVOIR (FOURNISSEUR)",
                _ => "FACTURE PROFORMA"
            };
            var date = devis.CreatedAt.ToLocalTime().ToString("dd/MM/yyyy");
            var refNo = $"{title.Substring(0, 3)}-{devis.CreatedAt:yyyy}-{devis.Id.Substring(0, 5).ToUpper()}";

            container.Row(row =>
            {
                row.RelativeItem().Column(column =>
                {
                    column.Item().Text(title).FontSize(20).SemiBold().FontColor(Colors.Blue.Darken2);
                    column.Item().Text($"N°: {refNo}").FontSize(14);
                    column.Item().Text($"Date: {date}").FontSize(12);
                    if (devis.ValidUntil.HasValue && devis.Type == "devis")
                    {
                        column.Item().Text($"Valable jusqu'au: {devis.ValidUntil.Value.ToString("dd/MM/yyyy")}").FontSize(12);
                    }
                });

                row.RelativeItem().AlignRight().Column(column =>
                {
                    if (!string.IsNullOrWhiteSpace(settings.LogoPath) && File.Exists(settings.LogoPath))
                    {
                        column.Item().Width(100).Image(settings.LogoPath);
                    }
                    column.Item().AlignRight().Text(settings.CompanyName).FontSize(16).SemiBold();
                    if (!string.IsNullOrWhiteSpace(settings.Address)) column.Item().AlignRight().Text(settings.Address);
                    if (!string.IsNullOrWhiteSpace(settings.Phone)) column.Item().AlignRight().Text($"Tél: {settings.Phone}");
                    if (!string.IsNullOrWhiteSpace(settings.Email)) column.Item().AlignRight().Text($"Email: {settings.Email}");
                });
            });
        }

        private void ComposeContent(IContainer container, PreOrder devis, List<PreOrderItem> items, Profile party)
        {
            container.PaddingVertical(1, Unit.Centimetre).Column(column =>
            {
                column.Spacing(20);

                column.Item().Row(row =>
                {
                    var partyRole = devis.Type == "bon_commande" || devis.Type == "avoir_fournisseur" ? "Fournisseur" : "Client";
                    row.RelativeItem().Component(new AddressComponent(partyRole, party));
                });

                column.Item().Element(x => ComposeTable(x, items));

                var subtotal = devis.TotalAmount + devis.Discount;
                column.Item().AlignRight().Width(250).PaddingTop(10).Column(c =>
                {
                    c.Item().BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingBottom(5).Row(row =>
                    {
                        row.RelativeItem().Text("Sous-total:").SemiBold();
                        row.RelativeItem().AlignRight().Text($"{subtotal:N2} DA");
                    });
                    c.Item().BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingVertical(5).Row(row =>
                    {
                        row.RelativeItem().Text("Remise:").SemiBold();
                        row.RelativeItem().AlignRight().Text($"{devis.Discount:N2} DA");
                    });
                    c.Item().PaddingTop(5).Row(row =>
                    {
                        row.RelativeItem().Text("Total Net:").FontSize(14).SemiBold();
                        row.RelativeItem().AlignRight().Text($"{devis.TotalAmount:N2} DA").FontSize(14).SemiBold().FontColor(Colors.Blue.Darken2);
                    });
                });
            });
        }

        private void ComposeTable(IContainer container, List<PreOrderItem> items)
        {
            container.Table(table =>
            {
                table.ColumnsDefinition(columns =>
                {
                    columns.RelativeColumn(3); // Désignation
                    columns.RelativeColumn();  // Qté
                    columns.RelativeColumn();  // Prix U.
                    columns.RelativeColumn();  // Total
                });

                table.Header(header =>
                {
                    header.Cell().Element(CellStyle).Text("Désignation");
                    header.Cell().Element(CellStyle).AlignRight().Text("Qté");
                    header.Cell().Element(CellStyle).AlignRight().Text("Prix U.");
                    header.Cell().Element(CellStyle).AlignRight().Text("Total");

                    static IContainer CellStyle(IContainer container)
                    {
                        return container.DefaultTextStyle(x => x.SemiBold()).PaddingVertical(5).BorderBottom(1).BorderColor(Colors.Black);
                    }
                });

                if (items != null)
                {
                    foreach (var item in items)
                    {
                        table.Cell().Element(CellStyle).Text(text =>
                        {
                            text.Span(item.ProductName ?? "Produit inconnu").SemiBold();
                            
                            if (!string.IsNullOrWhiteSpace(item.ProductBrand))
                            {
                                text.Span($"\nMarque: {item.ProductBrand}").FontSize(10).FontColor(Colors.Grey.Darken2);
                            }
                            
                            if (!string.IsNullOrWhiteSpace(item.ProductReference))
                            {
                                text.Span($" | Réf: {item.ProductReference}").FontSize(10).FontColor(Colors.Grey.Darken2);
                            }
                            
                            if (!string.IsNullOrWhiteSpace(item.OriginalTransactionNumber))
                            {
                                string dateStr = item.OriginalTransactionDate.HasValue ? $" du {item.OriginalTransactionDate.Value:dd/MM/yyyy}" : "";
                                text.Span($"\n(Facture: {item.OriginalTransactionNumber}{dateStr})").FontSize(10).FontColor(Colors.Grey.Darken2).Italic();
                            }
                        });
                        table.Cell().Element(CellStyle).AlignRight().Text(item.Quantity.ToString());
                        table.Cell().Element(CellStyle).AlignRight().Text($"{item.UnitPrice:N2}");
                        table.Cell().Element(CellStyle).AlignRight().Text($"{item.TotalPrice:N2}");

                        static IContainer CellStyle(IContainer container)
                        {
                            return container.BorderBottom(1).BorderColor(Colors.Grey.Lighten2).PaddingVertical(5);
                        }
                    }
                }
            });
        }

        private void ComposeFooter(IContainer container, PreOrder devis)
        {
            container.AlignCenter().Text(x =>
            {
                x.Span("Merci de votre confiance !").SemiBold();
            });
        }
    }

    public class AddressComponent : IComponent
    {
        private string Title { get; }
        private Profile Party { get; }

        public AddressComponent(string title, Profile party)
        {
            Title = title;
            Party = party;
        }

        public void Compose(IContainer container)
        {
            if (Party == null) return;
            
            container.Column(column =>
            {
                column.Spacing(2);
                column.Item().BorderBottom(1).PaddingBottom(5).Text(Title).SemiBold();
                column.Item().Text(Party.Name).SemiBold();
                if (!string.IsNullOrWhiteSpace(Party.Phone)) column.Item().Text($"Tél: {Party.Phone}");
                if (!string.IsNullOrWhiteSpace(Party.Address)) column.Item().Text($"Adresse: {Party.Address}");
            });
        }
    }

    public class TransactionAddressComponent : IComponent
    {
        private string Title { get; }
        private string? Name { get; }
        private string? Phone { get; }

        public TransactionAddressComponent(string title, string? name, string? phone)
        {
            Title = title;
            Name = name;
            Phone = phone;
        }

        public void Compose(IContainer container)
        {
            if (string.IsNullOrWhiteSpace(Name) || Name == "Aucun") return;
            
            container.Column(column =>
            {
                column.Spacing(2);
                column.Item().BorderBottom(1).PaddingBottom(5).Text(Title).SemiBold();
                column.Item().Text(Name).SemiBold();
                if (!string.IsNullOrWhiteSpace(Phone)) column.Item().Text($"Tél: {Phone}");
            });
        }
    }
}
