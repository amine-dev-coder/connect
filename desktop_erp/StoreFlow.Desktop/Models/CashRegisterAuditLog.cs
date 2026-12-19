using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using Postgrest.Attributes;
using Postgrest.Models;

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
        public string? ActionType { get; set; }

        [Column("performed_by")]
        public string? PerformedBy { get; set; }

        [Column("performed_at")]
        public DateTime PerformedAt { get; set; }

        [Column("reason")]
        public string? Reason { get; set; }

        [Column("metadata")]
        public Dictionary<string, object>? Metadata { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalPerformedAt => PerformedAt.Kind == DateTimeKind.Unspecified 
            ? DateTime.SpecifyKind(PerformedAt, DateTimeKind.Local) 
            : PerformedAt.ToLocalTime();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string PerformedByName { get; set; } = "Administrateur";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayDateTime => LocalPerformedAt.ToString("dd/MM/yyyy HH:mm");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayActionLabel => (ActionType ?? string.Empty).ToUpperInvariant() switch
        {
            "STRICT_CLOSE_REGISTER" => "Clôture Stricte",
            "ADMIN_EXCEPTIONAL_CLOSURE" => "Clôture Exceptionnelle (Admin)",
            "REOPEN_REGISTER" => "Réouverture de Caisse",
            _ => string.IsNullOrWhiteSpace(ActionType) ? "Action" : ActionType
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayActionBackground => (ActionType ?? string.Empty).ToUpperInvariant() switch
        {
            "STRICT_CLOSE_REGISTER" => "#DCFCE7",
            "ADMIN_EXCEPTIONAL_CLOSURE" => "#FEF3C7",
            "REOPEN_REGISTER" => "#DBEAFE",
            _ => "#F1F5F9"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayActionForeground => (ActionType ?? string.Empty).ToUpperInvariant() switch
        {
            "STRICT_CLOSE_REGISTER" => "#166534",
            "ADMIN_EXCEPTIONAL_CLOSURE" => "#92400E",
            "REOPEN_REGISTER" => "#1E40AF",
            _ => "#334155"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string MetadataSummary
        {
            get
            {
                if (Metadata == null || Metadata.Count == 0)
                    return "—";

                var parts = new List<string>();
                if (TryGetDecimal("expected_balance", out var exp) || TryGetDecimal("server_expected_balance", out exp))
                    parts.Add($"Attendu : {exp:N2} DZD");

                if (TryGetDecimal("counted_amount", out var cnt) || TryGetDecimal("actual_closing_balance", out cnt))
                    parts.Add($"Compté : {cnt:N2} DZD");

                if (TryGetDecimal("discrepancy_amount", out var disc))
                    parts.Add($"Écart : {disc:N2} DZD");

                if (Metadata.TryGetValue("previous_status", out var prev) && prev != null)
                    parts.Add($"Statut précédent : {prev}");

                return parts.Count > 0 ? string.Join("  •  ", parts) : "—";
            }
        }

        private bool TryGetDecimal(string key, out decimal value)
        {
            value = 0m;
            if (Metadata == null || !Metadata.TryGetValue(key, out var raw) || raw == null)
                return false;

            return decimal.TryParse(raw.ToString(), NumberStyles.Any, CultureInfo.InvariantCulture, out value);
        }
    }
}
