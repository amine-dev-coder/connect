using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using QuestPDF.Drawing;
using QuestPDF.Fluent;
using QuestPDF.Helpers;
using QuestPDF.Infrastructure;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public sealed class PnlPdfReportData
    {
        public DateTime StartDate { get; init; }
        public DateTime EndDate { get; init; }
        public decimal GrossSales { get; init; }
        public decimal SalesReturns { get; init; }
        public decimal NetSales { get; init; }
        public decimal CustomerReturnFees { get; init; }
        public decimal InventoryGains { get; init; }
        public decimal RegisterSurpluses { get; init; }
        public decimal OtherIncome { get; init; }
        public decimal TotalRevenue { get; init; }
        public decimal GrossCogs { get; init; }
        public decimal ReturnsCogs { get; init; }
        public decimal CogsVariance { get; init; }
        public decimal NetCogs { get; init; }
        public decimal GrossProfit { get; init; }
        public decimal GrossMarginPercent { get; init; }
        public decimal OperatingExpenses { get; init; }
        public decimal RegisterShortages { get; init; }
        public decimal InventoryLosses { get; init; }
        public decimal SupplierReturnVariances { get; init; }
        public decimal TotalExpenses { get; init; }
        public decimal NetProfit { get; init; }
        public decimal NetMarginPercent { get; init; }
    }

    public interface IPdfGenerationService
    {
        Task<string> GenerateDevisPdfAsync(PreOrder devis, List<PreOrderItem> items, Profile client);
        Task<string> GenerateBonDeCommandePdfAsync(PreOrder bon, List<PreOrderItem> items, Profile supplier);
        Task<string> GenerateAvoirPdfAsync(PreOrder avoir, List<PreOrderItem> items, Profile party);
        Task<string> GenerateTransactionPdfAsync(TransactionWithParty transaction, List<TransactionItem> items);
        Task<string> GenerateThermalTicket80mmPdfAsync(TransactionWithParty transaction, List<TransactionItem> items);
        Task<string> GenerateCashRegisterReportPdfAsync(
            CashRegister register,
            List<CashTransaction> transactions,
            List<CashRegisterAuditLog> auditLogs,
            decimal totalInflows,
            decimal totalOutflows,
            DateTime? closedAt);
        Task<string> GenerateFinancialPnlPdfAsync(PnlPdfReportData data);
        Task<string> GenerateCustomerStatementPdfAsync(
            Profile customer,
            List<TransactionWithParty> activeTransactions,
            List<TransactionWithParty> activeInvoices);
        Task<string> GenerateSupplierStatementPdfAsync(
            Profile supplier,
            List<TransactionWithParty> activeTransactions,
            List<TransactionWithParty> activeInvoices);
        Task<string> GenerateProductLabelsPdfAsync(List<Product> products);
        Task<string> GenerateProductStockCardPdfAsync(
            ProductStockCardResult card,
            DateTime? startDate,
            DateTime? endDate,
            string movementType);
        Task<string> GenerateExpensesReportPdfAsync(
            ExpensesWorkspaceResult report,
            DateTime? startDate,
            DateTime? endDate,
            string categoryFilter,
            string registerFilter);
    }

    public partial class PdfGenerationService : IPdfGenerationService
    {
        private readonly ICompanySettingsService _settingsService;
        private readonly SupabaseService? _supabaseService;
        private static readonly object _fontLock = new();
        private static bool _fontsInitialized;

        public PdfGenerationService(ICompanySettingsService settingsService, SupabaseService? supabaseService = null)
        {
            _settingsService = settingsService;
            _supabaseService = supabaseService;
            QuestPDF.Settings.License = LicenseType.Community;
            EnsureFontsRegistered();
        }

        private static void EnsureFontsRegistered()
        {
            if (_fontsInitialized) return;
            lock (_fontLock)
            {
                if (_fontsInitialized) return;
                try
                {
                    var fontsDir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
                    string[] fontFiles =
                    {
                        "tahoma.ttf",
                        "tahomabd.ttf",
                        "arial.ttf",
                        "arialbd.ttf",
                        "ariali.ttf",
                        "arialbi.ttf"
                    };

                    foreach (var file in fontFiles)
                    {
                        var fullPath = Path.Combine(fontsDir, file);
                        if (!File.Exists(fullPath)) continue;
                        using var stream = File.OpenRead(fullPath);
                        FontManager.RegisterFont(stream);
                    }
                }
                catch
                {
                    // System font lookup remains available even if explicit registration skips a file.
                }
                _fontsInitialized = true;
            }
        }

        private static TextStyle BaseTextStyle(TextStyle style, float size = 10f) =>
            style.FontSize(size)
                 .FontFamily("Arial", "Tahoma", "Segoe UI");

        private static bool ContainsArabic(string? value)
        {
            if (string.IsNullOrWhiteSpace(value)) return false;
            foreach (char ch in value)
            {
                if ((ch >= '\u0600' && ch <= '\u06FF') ||
                    (ch >= '\u0750' && ch <= '\u077F') ||
                    (ch >= '\u08A0' && ch <= '\u08FF') ||
                    (ch >= '\uFB50' && ch <= '\uFDFF') ||
                    (ch >= '\uFE70' && ch <= '\uFEFF'))
                {
                    return true;
                }
            }
            return false;
        }

        private static void WriteLocalizedText(IContainer container, string? text, Action<TextSpanDescriptor>? style = null)
        {
            var safe = string.IsNullOrWhiteSpace(text) ? "—" : text;
            container.Text(t =>
            {
                var span = t.Span(safe);
                if (ContainsArabic(safe))
                    span.DirectionFromRightToLeft();
                style?.Invoke(span);
            });
        }

        private static void WritePrefixedLocalizedText(IContainer container, string prefix, string? value, Func<TextStyle, TextStyle>? style = null)
        {
            var safe = string.IsNullOrWhiteSpace(value) ? "—" : value;
            container.Text(t =>
            {
                var pre = t.Span(prefix);
                var val = t.Span(safe);
                if (ContainsArabic(safe))
                    val.DirectionFromRightToLeft();
                if (style != null)
                {
                    pre.Style(style(TextStyle.Default));
                    val.Style(style(TextStyle.Default));
                }
            });
        }

        private static string FormatMoney(decimal amount) => $"{amount:N2} DA";

        private static string BuildLegalIdentifiersLine(CompanySettings? settings)
        {
            if (settings == null) return string.Empty;
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(settings.Rc)) parts.Add($"RC : {settings.Rc.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings.Nif)) parts.Add($"NIF : {settings.Nif.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings.Nis)) parts.Add($"NIS : {settings.Nis.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings.Ai)) parts.Add($"AI : {settings.Ai.Trim()}");
            return string.Join("  |  ", parts);
        }

        private static void ComposeCompanyBrandBlock(IContainer container, CompanySettings? settings, bool alignRight = false, bool compact = false)
        {
            var companyName = string.IsNullOrWhiteSpace(settings?.CompanyName) ? "CONNECT" : settings!.CompanyName.Trim();
            var legalLine = BuildLegalIdentifiersLine(settings);
            var contactParts = new List<string>();
            if (!string.IsNullOrWhiteSpace(settings?.Phone)) contactParts.Add($"Tél : {settings!.Phone.Trim()}");
            if (!string.IsNullOrWhiteSpace(settings?.Email)) contactParts.Add($"Email : {settings!.Email.Trim()}");
            var contactLine = string.Join("  •  ", contactParts);

            container.Column(col =>
            {
                col.Spacing(1.5f);

                if (!string.IsNullOrWhiteSpace(settings?.LogoPath) && File.Exists(settings.LogoPath))
                {
                    var logoItem = alignRight ? col.Item().AlignRight() : col.Item().AlignLeft();
                    logoItem.MaxHeight(compact ? 38 : 52).MaxWidth(compact ? 90 : 120).Image(settings.LogoPath).FitArea();
                }

                var nameItem = alignRight ? col.Item().AlignRight() : col.Item().AlignLeft();
                WriteLocalizedText(nameItem, companyName, s => s.FontSize(compact ? 13.5f : 15f).Bold().FontColor("#1E3A8A"));

                if (!string.IsNullOrWhiteSpace(settings?.Address))
                {
                    var addrItem = alignRight ? col.Item().AlignRight() : col.Item().AlignLeft();
                    WriteLocalizedText(addrItem, settings.Address.Trim(), s => s.FontSize(compact ? 8f : 8.5f).FontColor("#475569"));
                }

                if (!string.IsNullOrWhiteSpace(contactLine))
                {
                    var contactItem = alignRight ? col.Item().AlignRight() : col.Item().AlignLeft();
                    contactItem.Text(contactLine).FontSize(compact ? 8f : 8.5f).FontColor("#475569");
                }

                if (!string.IsNullOrWhiteSpace(legalLine))
                {
                    var legalItem = alignRight ? col.Item().AlignRight() : col.Item().AlignLeft();
                    legalItem.Text(legalLine).FontSize(compact ? 7.5f : 8f).SemiBold().FontColor("#334155");
                }
            });
        }

        private static void ComposeReportHeader(
            IContainer container,
            CompanySettings? settings,
            string title,
            string subtitle,
            string accentHex = "#1D4ED8",
            string? rightMetaLine = null)
        {
            container.Column(col =>
            {
                col.Item().Row(row =>
                {
                    row.RelativeItem(1.1f).Element(c => ComposeCompanyBrandBlock(c, settings, alignRight: false, compact: true));
                    row.RelativeItem(1.0f).AlignRight().Column(right =>
                    {
                        right.Spacing(2);
                        WriteLocalizedText(right.Item().AlignRight(), title, s => s.FontSize(13).Bold().FontColor("#0F172A"));
                        if (!string.IsNullOrWhiteSpace(subtitle))
                            WriteLocalizedText(right.Item().AlignRight(), subtitle, s => s.FontSize(8.5f).SemiBold().FontColor("#475569"));
                        if (!string.IsNullOrWhiteSpace(rightMetaLine))
                            WriteLocalizedText(right.Item().AlignRight(), rightMetaLine, s => s.FontSize(8f).FontColor("#64748B"));
                        right.Item().AlignRight().Text($"Édité le {AlgiersTimeHelper.Now:dd/MM/yyyy HH:mm} (Alger)").FontSize(7.5f).FontColor("#64748B");
                    });
                });
                col.Item().PaddingTop(6).LineHorizontal(1.2f).LineColor(accentHex);
            });
        }

        private static void ComposePageFooter(IContainer container, string documentLabel)
        {
            container.PaddingTop(4).Column(col =>
            {
                col.Item().LineHorizontal(0.5f).LineColor("#E2E8F0");
                col.Item().PaddingTop(4).Row(r =>
                {
                    WriteLocalizedText(r.RelativeItem(), documentLabel, s => s.FontSize(8).FontColor("#64748B"));
                    r.ConstantItem(130).AlignRight().Text(x =>
                    {
                        x.Span("Page ").FontSize(8).FontColor("#64748B");
                        x.CurrentPageNumber().FontSize(8).SemiBold().FontColor("#475569");
                        x.Span(" / ").FontSize(8).FontColor("#64748B");
                        x.TotalPages().FontSize(8).SemiBold().FontColor("#475569");
                    });
                });
            });
        }

        private async Task<Profile?> TryHydratePartyAsync(Guid? partyId, string? fallbackName = null, string? fallbackPhone = null)
        {
            Profile? profile = null;
            if (_supabaseService != null && partyId.HasValue && partyId.Value != Guid.Empty)
            {
                try
                {
                    profile = await _supabaseService.Client.From<Profile>()
                        .Filter("id", Postgrest.Constants.Operator.Equals, partyId.Value.ToString())
                        .Single();
                }
                catch
                {
                    profile = null;
                }
            }

            if (profile == null && string.IsNullOrWhiteSpace(fallbackName))
                return null;

            return profile ?? new Profile
            {
                Id = partyId?.ToString() ?? string.Empty,
                Name = fallbackName,
                Phone = fallbackPhone
            };
        }

        private static Task<string> SaveAndOpenPdfAsync(Document document, string fileName) =>
            Task.Run(() => SaveAndOpenPdf(document, fileName));

        private static string SaveAndOpenPdf(Document document, string fileName)
        {
            var outputDir = Path.Combine(Path.GetTempPath(), "StoreFlow_PDFs");
            Directory.CreateDirectory(outputDir);
            CleanupOldTempPdfs(outputDir);

            var cleanName = string.Join("_", fileName.Split(Path.GetInvalidFileNameChars(), StringSplitOptions.RemoveEmptyEntries));
            if (string.IsNullOrWhiteSpace(cleanName))
                cleanName = $"Document_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}.pdf";
            if (!cleanName.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase))
                cleanName += ".pdf";

            var filePath = Path.Combine(outputDir, cleanName);
            try
            {
                document.GeneratePdf(filePath);
            }
            catch (IOException)
            {
                var stem = Path.GetFileNameWithoutExtension(cleanName);
                var uniqueName = $"{stem}_{AlgiersTimeHelper.Now:HHmmss}_{Guid.NewGuid():N}"[..Math.Min(stem.Length + 12, stem.Length + 12)];
                filePath = Path.Combine(outputDir, $"{stem}_{AlgiersTimeHelper.Now:yyyyMMdd_HHmmss}_{Guid.NewGuid().ToString("N")[..4]}.pdf");
                document.GeneratePdf(filePath);
            }

            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = filePath,
                    UseShellExecute = true
                });
            }
            catch (Exception ex)
            {
                throw new InvalidOperationException(
                    $"Le PDF a bien été généré ({filePath}), mais son ouverture automatique a échoué : {ex.Message}",
                    ex);
            }

            return filePath;
        }

        private static void CleanupOldTempPdfs(string outputDir)
        {
            try
            {
                var threshold = DateTime.UtcNow.AddHours(-24);
                foreach (var path in Directory.EnumerateFiles(outputDir, "*.pdf"))
                {
                    try
                    {
                        if (File.GetLastWriteTimeUtc(path) < threshold)
                            File.Delete(path);
                    }
                    catch
                    {
                        // Ignore files locked by an open PDF reader.
                    }
                }
            }
            catch
            {
                // Best-effort cleanup only.
            }
        }

        public async Task<string> GenerateTransactionPdfAsync(TransactionWithParty transaction, List<TransactionItem> items)
        {
            ArgumentNullException.ThrowIfNull(transaction);
            var safeItems = items ?? transaction.Items ?? new List<TransactionItem>();
            var cat = transaction.Category?.Trim().ToLowerInvariant();

            if (cat is TransactionCategory.SaleReturn or TransactionCategory.PurchaseReturn)
            {
                return await GenerateAvoirFromTransactionAsync(transaction, safeItems);
            }

            if (cat is TransactionCategory.CustomerPayment or TransactionCategory.SupplierPayment)
            {
                return await GeneratePaymentReceiptPdfInternalAsync(transaction);
            }

            return await GenerateInvoicePdfInternalAsync(transaction, safeItems);
        }
    }

    public class AddressComponent : IComponent
    {
        private string Title { get; }
        private Profile? Party { get; }

        public AddressComponent(string title, Profile? party)
        {
            Title = title;
            Party = party;
        }

        public void Compose(IContainer container)
        {
            if (Party == null) return;

            container.Background("#F8FAFC").Border(0.6f).BorderColor("#E2E8F0").Padding(10).Column(column =>
            {
                column.Spacing(2.5f);
                column.Item().Text(Title.ToUpperInvariant()).FontSize(8).Bold().FontColor("#64748B");

                var partyName = string.IsNullOrWhiteSpace(Party.Name) ? "Tiers N/A" : Party.Name.Trim();
                column.Item().Text(t =>
                {
                    var span = t.Span(partyName).FontSize(11).Bold().FontColor("#0F172A");
                    if (ContainsArabicStatic(partyName)) span.DirectionFromRightToLeft();
                });

                if (!string.IsNullOrWhiteSpace(Party.Phone))
                    column.Item().Text($"Tél : {Party.Phone.Trim()}").FontSize(9).FontColor("#334155");

                if (!string.IsNullOrWhiteSpace(Party.Address))
                {
                    var addr = Party.Address.Trim();
                    column.Item().Text(t =>
                    {
                        var span = t.Span($"Adresse : {addr}").FontSize(9).FontColor("#475569");
                        if (ContainsArabicStatic(addr)) span.DirectionFromRightToLeft();
                    });
                }

                if (!string.IsNullOrWhiteSpace(Party.WilayaName))
                    column.Item().Text($"Wilaya : {Party.WilayaName.Trim()}").FontSize(8.5f).FontColor("#475569");

                var partyLegal = new List<string>();
                if (!string.IsNullOrWhiteSpace(Party.RC)) partyLegal.Add($"RC : {Party.RC.Trim()}");
                if (!string.IsNullOrWhiteSpace(Party.NIF)) partyLegal.Add($"NIF : {Party.NIF.Trim()}");
                if (partyLegal.Count > 0)
                    column.Item().Text(string.Join("  |  ", partyLegal)).FontSize(8.5f).SemiBold().FontColor("#334155");
            });
        }

        private static bool ContainsArabicStatic(string value)
        {
            foreach (char ch in value)
            {
                if ((ch >= '\u0600' && ch <= '\u06FF') || (ch >= '\u0750' && ch <= '\u077F') || (ch >= '\uFE70' && ch <= '\uFEFF'))
                    return true;
            }
            return false;
        }
    }

    public class TransactionAddressComponent : IComponent
    {
        private readonly AddressComponent _inner;

        public TransactionAddressComponent(string title, string? name, string? phone)
        {
            var profile = (string.IsNullOrWhiteSpace(name) || string.Equals(name.Trim(), "Aucun", StringComparison.OrdinalIgnoreCase))
                ? null
                : new Profile { Name = name, Phone = phone };
            _inner = new AddressComponent(title, profile);
        }

        public void Compose(IContainer container) => _inner.Compose(container);
    }
}
