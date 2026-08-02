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
    }
}
