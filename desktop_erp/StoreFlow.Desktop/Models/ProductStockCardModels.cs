using System;
using System.Collections.Generic;
using System.Globalization;

namespace StoreFlow.Desktop.Models
{
    public sealed class ProductStockCardProductDto
    {
        public Guid Id { get; set; }
        public string Name { get; set; } = string.Empty;
        public string? Reference { get; set; }
        public string? Barcode { get; set; }
        public string? Brand { get; set; }
        public int? CategoryId { get; set; }
        public string CategoryName { get; set; } = "-";
        public int PiecesPerCarton { get; set; } = 1;
        public decimal BuyingPrice { get; set; }
        public decimal PricePerUnit { get; set; }
        public decimal PricePerCarton { get; set; }
        public int StockActuel { get; set; }
        public int StockMinimum { get; set; } = 10;
        public bool IsActive { get; set; } = true;

        public string DisplayRef => string.IsNullOrWhiteSpace(Reference) ? "—" : Reference.Trim();
        public string DisplayBarcode => string.IsNullOrWhiteSpace(Barcode) ? "—" : Barcode.Trim();
        public string DisplayMeta
        {
            get
            {
                var brandPart = string.IsNullOrWhiteSpace(Brand) ? "Sans marque" : Brand.Trim();
                var catPart = string.IsNullOrWhiteSpace(CategoryName) || CategoryName == "-" ? "Non classé" : CategoryName.Trim();
                return $"{brandPart} • {catPart} • Colisage: {Math.Max(PiecesPerCarton, 1)} p/carton";
            }
        }

        public string StockBadgeText => StockActuel < 0
            ? "Stock négatif"
            : StockActuel == 0
                ? "Rupture de stock"
                : StockActuel <= StockMinimum
                    ? "Stock faible"
                    : "En stock";

        public string StockBadgeBg => StockActuel < 0
            ? "#FEE2E2"
            : StockActuel == 0
                ? "#FEF2F2"
                : StockActuel <= StockMinimum
                    ? "#FEF3C7"
                    : "#D1FAE5";

        public string StockBadgeFg => StockActuel < 0
            ? "#991B1B"
            : StockActuel == 0
                ? "#DC2626"
                : StockActuel <= StockMinimum
                    ? "#B45309"
                    : "#065F46";
    }

    public sealed class ProductStockCardSummaryDto
    {
        public decimal OpeningQty { get; set; }
        public decimal ClosingQty { get; set; }
        public decimal UntrackedInitialDiff { get; set; }
        public decimal TotalInQty { get; set; }
        public int InOpsCount { get; set; }
        public decimal TotalOutQty { get; set; }
        public int OutOpsCount { get; set; }
        public decimal NetVariationQty { get; set; }
        public int CancelledCount { get; set; }
        public decimal SalesRevenueTotal { get; set; }
        public decimal SalesFifoCostTotal { get; set; }
        public decimal SalesMarginTotal { get; set; }
        public decimal FifoQty { get; set; }
        public decimal FifoValue { get; set; }
        public decimal FifoAvgCost { get; set; }
        public decimal DeficitQty { get; set; }
        public decimal ReservedOrdersQty { get; set; }
        public decimal PendingPreOrdersQty { get; set; }
        public decimal IncomingPurchaseOrdersQty { get; set; }
        public decimal TotalReservedQty { get; set; }
    }

    public sealed class ProductStockMovementDto
    {
        public Guid ItemId { get; set; }
        public Guid TxId { get; set; }
        public DateTime CreatedAt { get; set; }
        public bool IsCancelled { get; set; }
        public string Category { get; set; } = string.Empty;
        public string Source { get; set; } = string.Empty;
        public string DocRef { get; set; } = string.Empty;
        public string MovementType { get; set; } = string.Empty;
        public string Direction { get; set; } = "OUT";
        public string PartyName { get; set; } = "-";
        public string OperatorName { get; set; } = "-";
        public decimal RawQty { get; set; }
        public decimal SignedQty { get; set; }
        public decimal ActiveDeltaQty { get; set; }
        public decimal UnitPrice { get; set; }
        public decimal DiscountPercent { get; set; }
        public decimal LineTotal { get; set; }
        public decimal FifoCost { get; set; }
        public decimal? MarginAmount { get; set; }
        public decimal RunningBalance { get; set; }
        public string? PaymentMethod { get; set; }
        public string? Notes { get; set; }
        public string? CancellationReason { get; set; }

        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        public string DisplayDateTime => LocalCreatedAt.ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture);

        public string DisplayTypeLabel => IsCancelled ? $"{MovementType} (Annulé)" : MovementType;

        public string DisplaySourceLabel => Source switch
        {
            "desktop_sale" => "Vente Bureau (ERP)",
            "direct_sale" => "Vente Mobile",
            "order_delivery" => "Livraison Cmd",
            "desktop_purchase" => "Achat Bureau",
            "return" => "Avoir / Retour",
            "inventory" => "Ajustement Stock",
            _ => string.IsNullOrWhiteSpace(Source) ? "—" : Source
        };

        public string DisplayPartyAndNote => string.IsNullOrWhiteSpace(Notes)
            ? PartyName
            : PartyName;

        public string DisplaySignedQty =>
            Direction == "IN"
                ? $"+{RawQty:N0}"
                : $"-{RawQty:N0}";

        public string QtyColor => IsCancelled
            ? "#94A3B8"
            : Direction == "IN"
                ? "#059669"
                : "#DC2626";

        public string TypeBadgeBg => IsCancelled
            ? "#F1F5F9"
            : Category switch
            {
                "purchase" => "#ECFDF5",
                "sale" => "#EFF6FF",
                "sale_return" => "#F0FDF4",
                "purchase_return" => "#FFF7ED",
                "income" => "#F5F3FF",
                "expense" => "#FEF2F2",
                _ => "#F8FAFC"
            };

        public string TypeBadgeBorder => IsCancelled
            ? "#CBD5E1"
            : Category switch
            {
                "purchase" => "#A7F3D0",
                "sale" => "#BFDBFE",
                "sale_return" => "#BBF7D0",
                "purchase_return" => "#FED7AA",
                "income" => "#DDD6FE",
                "expense" => "#FECACA",
                _ => "#E2E8F0"
            };

        public string TypeBadgeFg => IsCancelled
            ? "#64748B"
            : Category switch
            {
                "purchase" => "#047857",
                "sale" => "#1D4ED8",
                "sale_return" => "#15803D",
                "purchase_return" => "#C2410C",
                "income" => "#6D28D9",
                "expense" => "#B91C1C",
                _ => "#475569"
            };

        public string DisplayUnitPrice => $"{UnitPrice:N2} DA";
        public string DisplayLineTotal => $"{LineTotal:N2} DA";
        public string DisplayFifoCost => $"{FifoCost:N2} DA";

        public string DisplayMargin => !MarginAmount.HasValue
            ? "—"
            : $"{(MarginAmount.Value >= 0 ? "+" : "")}{MarginAmount.Value:N2} DA";

        public string MarginColor => !MarginAmount.HasValue || IsCancelled
            ? "#94A3B8"
            : MarginAmount.Value >= 0
                ? "#059669"
                : "#DC2626";

        public string DisplayRunningBalance => $"{RunningBalance:N0} u";

        public string RunningBalanceColor => RunningBalance < 0
            ? "#DC2626"
            : RunningBalance == 0
                ? "#D97706"
                : "#0F172A";

        public double RowOpacity => IsCancelled ? 0.62 : 1.0;

        public string? DisplayTooltip => IsCancelled
            ? $"Transaction annulée{(string.IsNullOrWhiteSpace(CancellationReason) ? "" : $" : {CancellationReason}")}"
            : string.IsNullOrWhiteSpace(Notes) ? null : Notes;
    }

    public sealed class ProductFifoBatchDto
    {
        public Guid BatchId { get; set; }
        public DateTime BatchTimestamp { get; set; }
        public Guid? SourceTxId { get; set; }
        public string SourceRef { get; set; } = string.Empty;
        public string SourceType { get; set; } = string.Empty;
        public string PartyName { get; set; } = "-";
        public decimal OriginalQuantity { get; set; }
        public decimal RemainingQuantity { get; set; }
        public decimal ConsumedQuantity { get; set; }
        public decimal UnitCost { get; set; }
        public decimal RemainingValue { get; set; }
        public bool IsDeficit { get; set; }
        public bool IsDepleted { get; set; }

        public DateTime LocalBatchDate => BatchTimestamp.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(BatchTimestamp, DateTimeKind.Utc).ToLocalTime()
            : BatchTimestamp.ToLocalTime();

        public string DisplayBatchDate => LocalBatchDate.ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture);
        public bool HasSourceTx => SourceTxId.HasValue && SourceTxId.Value != Guid.Empty;

        public string StatusLabel => IsDeficit
            ? "Déficit (Négatif)"
            : IsDepleted
                ? "Épuisé"
                : "Actif";

        public string StatusBg => IsDeficit ? "#FEE2E2" : IsDepleted ? "#F1F5F9" : "#ECFDF5";
        public string StatusFg => IsDeficit ? "#B91C1C" : IsDepleted ? "#64748B" : "#047857";
        public string StatusBorder => IsDeficit ? "#FECACA" : IsDepleted ? "#CBD5E1" : "#A7F3D0";

        public string RemainingColor => IsDeficit ? "#DC2626" : IsDepleted ? "#94A3B8" : "#0F172A";
        public string RemainingValueColor => IsDeficit ? "#DC2626" : IsDepleted ? "#94A3B8" : "#059669";
    }

    public sealed class ProductStockCardResult
    {
        public ProductStockCardProductDto Product { get; set; } = new();
        public ProductStockCardSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public List<ProductStockMovementDto> Movements { get; set; } = new();
        public List<ProductFifoBatchDto> FifoBatches { get; set; } = new();
    }
}
