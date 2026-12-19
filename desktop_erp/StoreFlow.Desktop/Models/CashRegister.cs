using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("cash_registers")]
    public class CashRegister : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime? OpenedAt => CreatedAt;

        [Column("closed_at")]
        public DateTime? ClosedAt { get; set; }

        [Column("is_closed")]
        public bool IsClosed { get; set; }

        [Column("status")]
        public string? Status { get; set; }

        [Column("opening_balance")]
        public decimal OpeningBalance { get; set; }

        [Column("current_balance")]
        public decimal CurrentBalance { get; set; }

        [Column("actual_closing_balance")]
        public decimal? ActualClosingBalance { get; set; }

        // Helper property for display logic (closed registers have 0 active cash on hand)
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal DisplayBalance => IsClosed ? 0m : CurrentBalance;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool HasClosedHandoverNote => IsClosed && ActualClosingBalance.HasValue;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ClosedHandoverNote => IsClosed && ActualClosingBalance.HasValue
            ? $"Remis à la clôture : {ActualClosingBalance.Value:N2} DZD"
            : string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DriverName { get; set; } = "Inconnu";

        [Column("discrepancy_amount")]
        public decimal? DiscrepancyAmount { get; set; }

        [Column("discrepancy_reason")]
        public string? DiscrepancyReason { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Column("date")]
        public DateTime Date { get; set; }

        [Column("type")]
        public string? Type { get; set; }

        [Column("reopened_at")]
        public DateTime? ReopenedAt { get; set; }

        [Column("reopened_by")]
        public string? ReopenedBy { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsAdminRegister => string.Equals(Type, "admin", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanAdminClose => !IsClosed && !IsAdminRegister;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanAdminReopen => IsClosed && !IsAdminRegister;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DateFormatted => Date.ToString("dd/MM/yyyy");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusLabel => IsClosed ? "Clôturée" : "Ouverte";
    }
}
