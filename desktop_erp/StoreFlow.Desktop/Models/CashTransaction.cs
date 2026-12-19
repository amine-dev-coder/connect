using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("cash_transactions")]
    public class CashTransaction : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("register_id")]
        public string? RegisterId { get; set; }

        [Column("order_id")]
        public string? OrderId { get; set; }

        [Column("transaction_id")]
        public string? TransactionId { get; set; }

        [Column("linked_transaction_id")]
        public string? LinkedTransactionId { get; set; }

        [Column("title")]
        public string? Title { get; set; }

        [Column("amount")]
        public decimal Amount { get; set; }

        [Column("is_inflow")]
        public bool IsInflow { get; set; }

        [Column("type")]
        public string? Type { get; set; }

        [Column("category")]
        public string? Category { get; set; }

        [Column("expense_category_id")]
        public string? ExpenseCategoryId { get; set; }

        [Column("timestamp")]
        public DateTime Timestamp { get; set; }
        
        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalTimestamp => Timestamp.Kind == DateTimeKind.Unspecified 
            ? DateTime.SpecifyKind(Timestamp, DateTimeKind.Local) 
            : Timestamp.ToLocalTime();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CategoryName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CounterpartyName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal RunningBalance { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsReversedByLaterEntry { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayDateTime => LocalTimestamp.ToString("dd/MM/yyyy HH:mm");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string SignedAmountDisplay => (IsInflow ? "+ " : "- ") + $"{Amount:N2} DZD";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string AmountColorHex => IsInflow ? "#16A34A" : "#DC2626";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsTransfer =>
            string.Equals(Type, "transfer_in", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(Type, "transfer_out", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(Category, "transfer_in", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(Category, "transfer_out", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsReversal => string.Equals(Type, "reversal", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsAdjustment =>
            string.Equals(Category, "surplus", StringComparison.OrdinalIgnoreCase) ||
            (!string.IsNullOrEmpty(Title) && Title.StartsWith("Ajustement:", StringComparison.OrdinalIgnoreCase));

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool HasLinkedDocument => !string.IsNullOrWhiteSpace(TransactionId);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCategoryLabel
        {
            get
            {
                if (IsReversal) return "Contre-passation";
                if (IsAdjustment) return "Ajustement Écart";

                var t = (Type ?? string.Empty).Trim().ToLowerInvariant();
                var c = (Category ?? string.Empty).Trim().ToLowerInvariant();

                if (t == "transfer_in" || c == "transfer_in") return "Remise Entrante";
                if (t == "transfer_out" || c == "transfer_out") return "Remise Sortante";

                return c switch
                {
                    "sale" => "Encaissement Vente",
                    "customer_payment" => "Règlement Client",
                    "purchase" => "Achat Fournisseur",
                    "supplier_payment" => "Règlement Fournisseur",
                    "expense" or "fuel" or "food" => "Dépense",
                    "sale_return" => "Remboursement Avoir",
                    "purchase_return" => "Remboursement Achat",
                    "refund" => "Remboursement",
                    "income" or "money income" => "Entrée Diverse",
                    "delivery" => "Frais Livraison",
                    _ => IsInflow ? "Entrée Espèces" : "Sortie Espèces"
                };
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayBadgeBackground
        {
            get
            {
                if (IsReversal) return "#F3E8FF";
                if (IsAdjustment) return "#FEF3C7";
                if (IsTransfer) return "#DBEAFE";
                return IsInflow ? "#DCFCE7" : "#FEE2E2";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayBadgeForeground
        {
            get
            {
                if (IsReversal) return "#6B21A8";
                if (IsAdjustment) return "#92400E";
                if (IsTransfer) return "#1E40AF";
                return IsInflow ? "#166534" : "#991B1B";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayTitleWithCounterparty
        {
            get
            {
                var baseTitle = string.IsNullOrWhiteSpace(Title) ? DisplayCategoryLabel : Title;
                if (IsTransfer && !string.IsNullOrWhiteSpace(CounterpartyName))
                {
                    var direction = IsInflow ? "De" : "Vers";
                    return $"{baseTitle} ({direction} : {CounterpartyName})";
                }
                if (IsReversedByLaterEntry)
                {
                    return $"{baseTitle} [Annulé]";
                }
                return baseTitle;
            }
        }
    }
}
