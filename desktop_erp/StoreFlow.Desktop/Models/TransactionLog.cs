using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("transaction_logs")]
    public class TransactionLog : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("transaction_id")]
        public string? TransactionId { get; set; }

        [Column("pre_order_id")]
        public string? PreOrderId { get; set; }

        [Column("user_id")]
        public string? UserId { get; set; }

        [Column("action_type")]
        public string? ActionType { get; set; }

        [Column("old_status")]
        public string? OldStatus { get; set; }

        [Column("new_status")]
        public string? NewStatus { get; set; }

        [Column("reason")]
        public string? Reason { get; set; }

        [Column("metadata")]
        public System.Collections.Generic.Dictionary<string, object>? Metadata { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }
        
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();
    }
}
