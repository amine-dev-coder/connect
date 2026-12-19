using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("view_expense_details")]
    public class ExpenseDetail : BaseModel
    {
        [Column("transaction_id")]
        [System.Text.Json.Serialization.JsonPropertyName("Id")]
        public string TransactionId { get; set; } = string.Empty;

        [Column("register_id")]
        public string RegisterId { get; set; } = string.Empty;

        [Column("amount")]
        [System.Text.Json.Serialization.JsonPropertyName("Amount")]
        public decimal Amount { get; set; }

        [Column("timestamp")]
        [System.Text.Json.Serialization.JsonPropertyName("Timestamp")]
        public DateTime Timestamp { get; set; }

        [Column("title")]
        [System.Text.Json.Serialization.JsonPropertyName("Title")]
        public string Title { get; set; } = string.Empty;

        [Column("type")]
        public string Type { get; set; } = string.Empty;

        [Column("category")]
        public string Category { get; set; } = string.Empty;

        [Column("expense_category_id")]
        public string? ExpenseCategoryId { get; set; }

        [Column("expense_category_name")]
        [System.Text.Json.Serialization.JsonPropertyName("ExpenseCategoryName")]
        public string? ExpenseCategoryName { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Column("driver_name")]
        public string? DriverName { get; set; }

        [Column("driver_role")]
        public string? DriverRole { get; set; }
    }
}
