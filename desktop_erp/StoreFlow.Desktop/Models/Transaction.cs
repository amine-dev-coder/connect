using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("transactions")]
    public class Transaction : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("category")]
        public string? Category { get; set; }

        [Column("party_id")]
        public string? PartyId { get; set; }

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
        public string? CreatedBy { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        [Column("notes")]
        public string? Notes { get; set; }

        [Column("order_id")]
        public string? OrderId { get; set; }

        [Column("discount")]
        public decimal Discount { get; set; }

        [Column("source")]
        public string? Source { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Column("payment_method")]
        public string? PaymentMethod { get; set; }

        [Column("expense_category_id")]
        public string? ExpenseCategoryId { get; set; }

        [Column("cash_register_id")]
        public string? CashRegisterId { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PartyName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CategoryName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public System.Collections.Generic.List<TransactionItem> Items { get; set; } = new();
    }
}
