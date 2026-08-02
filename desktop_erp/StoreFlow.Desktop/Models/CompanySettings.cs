using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("company_settings")]
    public class CompanySettings : BaseModel
    {
        [PrimaryKey("id", false)]
        public string Id { get; set; }

        [Column("company_name")]
        public string CompanyName { get; set; }

        [Column("logo_path")]
        public string LogoPath { get; set; }

        [Column("address")]
        public string Address { get; set; }

        [Column("phone")]
        public string Phone { get; set; }

        [Column("email")]
        public string Email { get; set; }

        [Column("nif")]
        public string Nif { get; set; }

        [Column("nis")]
        public string Nis { get; set; }

        [Column("rc")]
        public string Rc { get; set; }

        [Column("ai")]
        public string Ai { get; set; }

        [Column("updated_at")]
        public DateTime? UpdatedAt { get; set; }
    }
}
