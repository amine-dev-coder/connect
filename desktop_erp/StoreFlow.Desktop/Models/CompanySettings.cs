using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("company_settings")]
    public class CompanySettings : BaseModel
    {
        [PrimaryKey("id", false)]
        public string Id { get; set; } = string.Empty;

        [Column("company_name")]
        public string CompanyName { get; set; } = string.Empty;

        [Column("logo_path")]
        public string LogoPath { get; set; } = string.Empty;

        [Column("address")]
        public string Address { get; set; } = string.Empty;

        [Column("phone")]
        public string Phone { get; set; } = string.Empty;

        [Column("email")]
        public string Email { get; set; } = string.Empty;

        [Column("nif")]
        public string Nif { get; set; } = string.Empty;

        [Column("nis")]
        public string Nis { get; set; } = string.Empty;

        [Column("rc")]
        public string Rc { get; set; } = string.Empty;

        [Column("ai")]
        public string Ai { get; set; } = string.Empty;

        [Column("drivers_can_view_admin_proformas")]
        public bool DriversCanViewAdminProformas { get; set; }

        [Column("logo_url")]
        public string? LogoUrl { get; set; }

        [Column("backup_folder_path")]
        public string? BackupFolderPath { get; set; }

        [Column("updated_at")]
        public DateTime? UpdatedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool HasCloudLogo => !string.IsNullOrWhiteSpace(LogoUrl);

        public CompanySettings Clone() => new()
        {
            Id = Id,
            CompanyName = CompanyName,
            LogoPath = LogoPath,
            Address = Address,
            Phone = Phone,
            Email = Email,
            Nif = Nif,
            Nis = Nis,
            Rc = Rc,
            Ai = Ai,
            DriversCanViewAdminProformas = DriversCanViewAdminProformas,
            LogoUrl = LogoUrl,
            BackupFolderPath = BackupFolderPath,
            UpdatedAt = UpdatedAt
        };
    }
}
