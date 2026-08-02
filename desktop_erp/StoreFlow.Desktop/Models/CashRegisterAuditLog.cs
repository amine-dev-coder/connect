using System;
using Postgrest.Attributes;
using Postgrest.Models;
using System.Text.Json.Serialization;
using Newtonsoft.Json;

namespace StoreFlow.Desktop.Models
{
    [Table("cash_register_audit_log")]
    public class CashRegisterAuditLog : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("cash_register_id")]
        public string? CashRegisterId { get; set; }

        [Column("action_type")]
        public string? ActionType { get; set; } // 'FORCED_CLOSE', 'REOPEN', etc.

        [Column("performed_by")]
        public string? PerformedBy { get; set; }

        [Column("performed_at")]
        public DateTime PerformedAt { get; set; }

        [Column("reason")]
        public string? Reason { get; set; }

        [Column("metadata")]
        public string? Metadata { get; set; } // JSONB stored as string

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalPerformedAt => PerformedAt.Kind == DateTimeKind.Unspecified 
            ? DateTime.SpecifyKind(PerformedAt, DateTimeKind.Local) 
            : PerformedAt.ToLocalTime();
    }
}
