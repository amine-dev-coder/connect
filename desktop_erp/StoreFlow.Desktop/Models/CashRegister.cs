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

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime? ClosedAt { get; set; }

        [Column("is_closed")]
        public bool IsClosed { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal OpeningBalance { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal CurrentBalance { get; set; }

        [Column("actual_closing_balance")]
        public decimal? ActualClosingBalance { get; set; }

        // Helper property for display logic
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal DisplayBalance => IsClosed ? (ActualClosingBalance ?? CurrentBalance) : CurrentBalance;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DriverName { get; set; } = "Inconnu";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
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
    }
}
