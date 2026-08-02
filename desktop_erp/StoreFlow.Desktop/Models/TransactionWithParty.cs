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
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Local) 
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

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public System.Collections.Generic.List<TransactionItem> Items { get; set; } = new();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? SalespersonName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ProductsSummary => Items != null && Items.Any() 
            ? string.Join(", ", Items.Select(i => $"{i.Quantity}x {i.ProductName}")) 
            : "";
    }
}
