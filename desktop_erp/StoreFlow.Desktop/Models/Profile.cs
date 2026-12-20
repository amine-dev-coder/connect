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

        [Column("is_active")]
        public bool? IsActive { get; set; }

        [Column("address")]
        public string? Address { get; set; }

        [Column("wilaya_id")]
        public int? WilayaId { get; set; }

        [Column("commune_id")]
        public int? CommuneId { get; set; }

        [Column("total_debt")]
        public decimal? TotalDebt { get; set; }

        [Column("created_at")]
        public DateTime? CreatedAt { get; set; }

        [Column("updated_at")]
        public DateTime? UpdatedAt { get; set; }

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
        public string? WilayaName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CommuneName { get; set; }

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
        public decimal AverageBasket => PurchaseCount > 0 ? Math.Round(TotalPurchasesAmount / PurchaseCount, 2) : 0m;

        public static bool IsPlaceholderEmail(string? email)
        {
            if (string.IsNullOrWhiteSpace(email)) return true;
            var e = email.Trim();
            return e.Equals("no-email@example.com", StringComparison.OrdinalIgnoreCase)
                || e.Equals("no-email@storeflow.com", StringComparison.OrdinalIgnoreCase)
                || e.EndsWith("@storeflow.int", StringComparison.OrdinalIgnoreCase);
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool HasRealEmail => !IsPlaceholderEmail(Email);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayEmail => HasRealEmail ? Email!.Trim() : "Non renseigné";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayPhone => string.IsNullOrWhiteSpace(Phone) ? "Non renseigné" : Phone.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayAddress => string.IsNullOrWhiteSpace(Address) ? "Non renseignée" : Address.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayWilaya => string.IsNullOrWhiteSpace(WilayaName) ? "Non renseignée" : WilayaName!;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCommune => string.IsNullOrWhiteSpace(CommuneName) ? "Non renseignée" : CommuneName!;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayContactName => string.IsNullOrWhiteSpace(ContactName) ? "Non renseigné" : ContactName.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayRC => string.IsNullOrWhiteSpace(RC) ? "Non renseigné" : RC.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayNIF => string.IsNullOrWhiteSpace(NIF) ? "Non renseigné" : NIF.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplaySupplierSubtitle
        {
            get
            {
                bool hasPhone = !string.IsNullOrWhiteSpace(Phone);
                bool hasWilaya = !string.IsNullOrWhiteSpace(WilayaName);
                bool hasRc = !string.IsNullOrWhiteSpace(RC);
                if (hasPhone && hasWilaya) return $"{Phone!.Trim()} • {WilayaName}";
                if (hasPhone && hasRc) return $"{Phone!.Trim()} • RC {RC!.Trim()}";
                if (hasPhone) return Phone!.Trim();
                if (hasWilaya) return WilayaName!;
                if (hasRc) return $"RC {RC!.Trim()}";
                return HasRealEmail ? Email!.Trim() : "Tél. non renseigné";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayListSubtitle
        {
            get
            {
                bool hasPhone = !string.IsNullOrWhiteSpace(Phone);
                bool hasWilaya = !string.IsNullOrWhiteSpace(WilayaName);
                if (hasPhone && hasWilaya) return $"{Phone!.Trim()} • {WilayaName}";
                if (hasPhone) return Phone!.Trim();
                if (hasWilaya) return WilayaName!;
                return HasRealEmail ? Email!.Trim() : "Tél. non renseigné";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool HasPositiveDebt => (TotalDebt ?? 0m) > 0m;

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

        public override string ToString()
        {
            return Name ?? "Client inconnu";
        }
    }
}
