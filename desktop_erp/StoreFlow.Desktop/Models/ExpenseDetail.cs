using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("view_expense_details")]
    public class ExpenseDetail : BaseModel
    {
        [Column("transaction_id")]
        public string TransactionId { get; set; } = string.Empty;

        [Column("register_id")]
        public string RegisterId { get; set; } = string.Empty;

        [Column("amount")]
        public decimal Amount { get; set; }

        [Column("timestamp")]
        public DateTime Timestamp { get; set; }

        [Column("title")]
        public string Title { get; set; } = string.Empty;

        [Column("type")]
        public string Type { get; set; } = string.Empty;

        [Column("category")]
        public string Category { get; set; } = string.Empty;

        [Column("expense_category_id")]
        public string? ExpenseCategoryId { get; set; }

        [Column("expense_category_name")]
        public string? ExpenseCategoryName { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Column("driver_name")]
        public string? DriverName { get; set; }

        [Column("driver_role")]
        public string? DriverRole { get; set; }
    }
}
