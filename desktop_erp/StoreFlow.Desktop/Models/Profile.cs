using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("profiles")]
    public class Profile : BaseModel
    {
        [PrimaryKey("id", true)]
        public string Id { get; set; }

        [Column("name")]
        public string? Name { get; set; }

        [Column("email")]
        public string? Email { get; set; }

        [Column("phone")]
        public string? Phone { get; set; }

        [Column("role")]
        public string? Role { get; set; }

        [Column("address")]
        public string? Address { get; set; }

        [Column("total_debt")]
        public decimal? TotalDebt { get; set; }

        [Column("created_at")]
        public DateTime? CreatedAt { get; set; }

        // New Supplier Fields (Mapped to DB)
        [Column("contact_name")]
        public string? ContactName { get; set; }

        [Column("rc")]
        public string? RC { get; set; }

        [Column("nif")]
        public string? NIF { get; set; }

        // UI-Specific Properties (Ignored by Supabase)
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? NoteFournisseur { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int? LoyaltyPoints { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime? FirstPurchase { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime? LastPurchase { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal TotalPurchasesAmount { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int PurchaseCount { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string Initials
        {
            get
            {
                if (string.IsNullOrWhiteSpace(Name)) return "C";
                var parts = Name.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 2) return $"{parts[0][0]}{parts[1][0]}".ToUpper();
                return Name.Substring(0, Math.Min(2, Name.Length)).ToUpper();
            }
        }
    }
}
