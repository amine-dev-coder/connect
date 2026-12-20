using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("transactions_with_parties")]
    public class TransactionWithParty : BaseModel
    {
        [PrimaryKey("id", false)]
        public Guid Id { get; set; }

        [Column("category")]
        public string? Category { get; set; }

        [Column("party_id")]
        public Guid? PartyId { get; set; }

        [Column("party_type")]
        public string? PartyType { get; set; }

        [Column("total_amount")]
        public decimal TotalAmount { get; set; }

        [Column("amount_paid")]
        public decimal AmountPaid { get; set; }

        [Column("debt_before")]
        public decimal DebtBefore { get; set; }

        [Column("debt_after")]
        public decimal DebtAfter { get; set; }

        [Column("created_by")]
        public Guid? CreatedBy { get; set; }

        [Column("driver_id")]
        public Guid? DriverId { get; set; }

        [Column("source")]
        public string? Source { get; set; }

        [Column("notes")]
        public string? Notes { get; set; }

        [Column("discount")]
        public decimal Discount { get; set; }

        [Column("order_id")]
        public Guid? OrderId { get; set; }

        [Column("payment_method")]
        public string? PaymentMethod { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal CalculatedPaidAmount { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal CalculatedRemainingAmount => TotalAmount - CalculatedPaidAmount;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string CalculatedStatus { get; set; } = "Non payée";

        [Column("is_cancelled")]
        public bool IsCancelled { get; set; }

        [Column("cancelled_at")]
        public DateTime? CancelledAt { get; set; }

        [Column("cancellation_reason")]
        public string? CancellationReason { get; set; }

        [Column("parent_transaction_id")]
        public Guid? ParentTransactionId { get; set; }

        [Column("gross_line_total")]
        public decimal GrossLineTotal { get; set; }

        [Column("gross_revenue")]
        public decimal GrossRevenue { get; set; }

        [Column("net_revenue")]
        public decimal NetRevenue { get; set; }

        [Column("party_name")]
        public string? PartyName { get; set; }

        [Column("party_phone")]
        public string? PartyPhone { get; set; }

        [Column("driver_name")]
        public string? DriverName { get; set; }

        [Column("created_by_name")]
        public string? CreatedByName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PreOrderId { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public System.Collections.Generic.List<TransactionItem> Items { get; set; } = new();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? SalespersonName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ShortInvoiceCode => $"#FAC-{Id.ToString("N")[..8].ToUpperInvariant()}";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayReference => Category?.ToLowerInvariant() switch
        {
            "sale" => $"#FAC-{Id.ToString("N")[..8].ToUpperInvariant()}",
            "sale_return" => $"#AVR-{Id.ToString("N")[..8].ToUpperInvariant()}",
            "customer_payment" => $"#PAI-{Id.ToString("N")[..8].ToUpperInvariant()}",
            "purchase" => $"#ACH-{Id.ToString("N")[..8].ToUpperInvariant()}",
            "purchase_return" => $"#AVF-{Id.ToString("N")[..8].ToUpperInvariant()}",
            "supplier_payment" => $"#PAF-{Id.ToString("N")[..8].ToUpperInvariant()}",
            _ => $"#TRX-{Id.ToString("N")[..8].ToUpperInvariant()}"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsReturnTransaction => Category?.ToLowerInvariant() is "sale_return" or "purchase_return";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsStandardInvoice => !IsReturnTransaction;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ReturnSettlementLabel => PaymentMethod?.Trim().ToLowerInvariant() switch
        {
            "cash" or "espèces" or "especes" => "Espèces (Caisse)",
            "debt" or "dette" => "Imputation sur Dette",
            _ => DisplayPaymentMethod
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal RemainingAmount => IsCancelled ? 0m : Math.Max(0m, Math.Round(TotalAmount - AmountPaid, 2));

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayStatus
        {
            get
            {
                if (IsCancelled) return "Annulée";
                var cat = Category?.ToLowerInvariant();
                if (cat is "sale_return" or "purchase_return") return "Validé";
                if (cat == "customer_payment") return "Encaissé";
                if (cat == "supplier_payment") return "Payé";
                if (Math.Round(AmountPaid, 2) >= Math.Round(TotalAmount, 2)) return "Payée";
                if (Math.Round(AmountPaid, 2) > 0m) return "Partielle";
                return "Impayée";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeBackground => DisplayStatus switch
        {
            "Payée" or "Payé" or "Encaissé" => "#DCFCE7",
            "Partielle" => "#FEF3C7",
            "Impayée" => "#FEE2E2",
            "Validé" => "#DBEAFE",
            _ => "#F3F4F6"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeForeground => DisplayStatus switch
        {
            "Payée" or "Payé" or "Encaissé" => "#166534",
            "Partielle" => "#B45309",
            "Impayée" => "#B91C1C",
            "Validé" => "#1D4ED8",
            _ => "#6B7280"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeBorder => DisplayStatus switch
        {
            "Payée" or "Payé" or "Encaissé" => "#BBF7D0",
            "Partielle" => "#FDE68A",
            "Impayée" => "#FECACA",
            "Validé" => "#BFDBFE",
            _ => "#D1D5DB"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplaySourceLabel => Source?.Trim().ToLowerInvariant() switch
        {
            "desktop_sale" => "Vente Bureau (ERP)",
            "direct_sale" => "Vente Directe Mobile",
            "order" or "mobile_order" or "order_delivery" => "Commande Mobile",
            "devis" => "Facture Proforma",
            "desktop_purchase" => "Achat Direct (ERP)",
            "bon_commande" or "bon_de_commande" or "purchase_order" => "Bon de Commande",
            "manual_payment" => Category?.Equals("supplier_payment", StringComparison.OrdinalIgnoreCase) == true
                ? "Paiement Manuel"
                : "Encaissement Manuel",
            "exclusive_payment" => "Paiement Exclusif (PE)",
            var s when s != null && (s.Contains("avoir") || s.Contains("return")) => "Avoir / Retour",
            _ => !string.IsNullOrWhiteSpace(Source) ? Source
               : (Category?.ToLowerInvariant() == "purchase" && !string.IsNullOrWhiteSpace(PreOrderId) ? "Bon de Commande"
               : (Category?.ToLowerInvariant() == "supplier_payment" ? "Paiement Manuel"
               : (Category?.ToLowerInvariant() == "purchase_return" ? "Avoir / Retour" : "—")))
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayPaymentMethod => PaymentMethod?.Trim().ToLowerInvariant() switch
        {
            "cash" or "espèces" or "especes" => "Espèces",
            "check" or "chèque" or "cheque" => "Chèque",
            "transfer" or "bank_transfer" or "virement" => "Virement",
            "card" or "tpe" or "carte" or "carte bancaire" => "TPE / Carte",
            _ => string.IsNullOrWhiteSpace(PaymentMethod) ? "—" : PaymentMethod
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayDriverOrCreator =>
            !string.IsNullOrWhiteSpace(DriverName) ? DriverName
            : (!string.IsNullOrWhiteSpace(CreatedByName) ? CreatedByName
            : (!string.IsNullOrWhiteSpace(SalespersonName) ? SalespersonName : "—"));

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int ItemsCount => Items?.Count ?? 0;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCategoryLabel => Category?.ToLowerInvariant() switch
        {
            "sale" => "Vente",
            "sale_return" => "Retour",
            "customer_payment" => "Paiement",
            "purchase" => "Achat",
            "purchase_return" => "Retour Fourn.",
            "supplier_payment" => "Paiement Fourn.",
            _ => Category ?? "Autre"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsExclusivePayment =>
            string.Equals(Source?.Trim(), "exclusive_payment", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsPaymentTransaction =>
            Category?.ToLowerInvariant() is "customer_payment" or "supplier_payment";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? ParentDocRef
        {
            get
            {
                if (!ParentTransactionId.HasValue || ParentTransactionId.Value == Guid.Empty)
                    return null;

                var shortId = ParentTransactionId.Value.ToString("N")[..8].ToUpperInvariant();
                return Category?.ToLowerInvariant() switch
                {
                    "customer_payment" or "sale_return" => $"#FAC-{shortId}",
                    "supplier_payment" or "purchase_return" => $"#ACH-{shortId}",
                    _ => $"#TRX-{shortId}"
                };
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AllocationModeLabel => IsExclusivePayment ? "Exclusif" : "FIFO";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AllocationModeDetailLabel => IsExclusivePayment
            ? (!string.IsNullOrEmpty(ParentDocRef) ? $"Exclusif ({ParentDocRef})" : "Exclusif")
            : "FIFO";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AllocationBadgeBackground => IsExclusivePayment ? "#F3E8FF" : "#EFF6FF";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AllocationBadgeForeground => IsExclusivePayment ? "#6D28D9" : "#1D4ED8";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AllocationBadgeBorder => IsExclusivePayment ? "#DDD6FE" : "#BFDBFE";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ProductsSummary => Items != null && Items.Any() 
            ? string.Join(", ", Items.Select(i => $"{i.Quantity}x {i.ProductName}")) 
            : "";
    }
}
