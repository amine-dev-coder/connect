using System;
using System.Globalization;
using Postgrest.Attributes;
using Postgrest.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Models
{
    public sealed class CloudBackupFileItem
    {
        public string Id { get; set; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public long Size { get; set; }
        public DateTime? ModifiedTime { get; set; }

        public bool IsPreRestoreSnapshot =>
            Name.StartsWith("pre_restore_", StringComparison.OrdinalIgnoreCase);

        public string TypeBadgeText => IsPreRestoreSnapshot ? "Pré-restauration (Auto)" : "Sauvegarde Planifiée / Manuelle";
        public string TypeBadgeBg => IsPreRestoreSnapshot ? "#FEF3C7" : "#EFF6FF";
        public string TypeBadgeFg => IsPreRestoreSnapshot ? "#B45309" : "#1D4ED8";
        public string TypeBadgeBorder => IsPreRestoreSnapshot ? "#FDE68A" : "#BFDBFE";

        public string DisplayDateTime => ModifiedTime.HasValue
            ? AlgiersTimeHelper.FormatDateTime(ModifiedTime.Value)
            : "—";

        public string DisplaySize
        {
            get
            {
                if (Size < 1024) return $"{Size} o";
                if (Size < 1024 * 1024) return $"{(Size / 1024.0):N1} Ko";
                return $"{(Size / (1024.0 * 1024.0)):N2} Mo";
            }
        }
    }

    [Table("backup_jobs")]
    public class BackupJobRecord : BaseModel
    {
        [PrimaryKey("id", false)]
        public Guid Id { get; set; }

        [Column("action")]
        public string Action { get; set; } = string.Empty;

        [Column("status")]
        public string Status { get; set; } = "queued";

        [Column("backup_filename")]
        public string? BackupFilename { get; set; }

        [Column("pre_restore_filename")]
        public string? PreRestoreFilename { get; set; }

        [Column("requested_by")]
        public Guid? RequestedBy { get; set; }

        [Column("requested_by_name")]
        public string? RequestedByName { get; set; }

        [Column("github_run_id")]
        public long? GithubRunId { get; set; }

        [Column("error_message")]
        public string? ErrorMessage { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Column("started_at")]
        public DateTime? StartedAt { get; set; }

        [Column("completed_at")]
        public DateTime? CompletedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsActive =>
            string.Equals(Status, "queued", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(Status, "running", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ActionLabel => Action?.ToLowerInvariant() switch
        {
            "restore" => "Restauration",
            "backup" => "Sauvegarde",
            "list" => "Listage",
            _ => Action ?? "Tâche"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusLabel => Status?.ToLowerInvariant() switch
        {
            "queued" => "En attente",
            "running" => "En cours...",
            "completed" => "Terminé",
            "failed" => "Échec",
            _ => Status ?? "Inconnu"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBg => Status?.ToLowerInvariant() switch
        {
            "completed" => "#DCFCE7",
            "failed" => "#FEE2E2",
            "running" => "#DBEAFE",
            _ => "#FEF3C7"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusFg => Status?.ToLowerInvariant() switch
        {
            "completed" => "#166534",
            "failed" => "#B91C1C",
            "running" => "#1D4ED8",
            _ => "#B45309"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBorder => Status?.ToLowerInvariant() switch
        {
            "completed" => "#BBF7D0",
            "failed" => "#FECACA",
            "running" => "#BFDBFE",
            _ => "#FDE68A"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCreatedAt => CreatedAt == default
            ? "—"
            : AlgiersTimeHelper.FormatDateTime(CreatedAt);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCompletedAt => CompletedAt.HasValue
            ? AlgiersTimeHelper.FormatDateTime(CompletedAt.Value)
            : (StartedAt.HasValue ? $"Démarré à {AlgiersTimeHelper.FormatDateTime(StartedAt.Value, "HH:mm:ss")}" : "—");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayDetails
        {
            get
            {
                if (!string.IsNullOrWhiteSpace(ErrorMessage))
                    return ErrorMessage;
                if (!string.IsNullOrWhiteSpace(PreRestoreFilename))
                    return $"Sécurité : {PreRestoreFilename}";
                return GithubRunId.HasValue ? $"Run #{GithubRunId.Value}" : "—";
            }
        }
    }
}
