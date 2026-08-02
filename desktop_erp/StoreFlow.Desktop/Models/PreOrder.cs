using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("pre_orders")]
    public class PreOrder : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("type")]
        [Newtonsoft.Json.JsonProperty("type")]
        [System.Text.Json.Serialization.JsonPropertyName("type")]
        public string? Type { get; set; } // 'devis', 'bon_commande', 'avoir_client', 'avoir_fournisseur'

        [Column("party_id")]
        public string? PartyId { get; set; }

        [Column("party_type")]
        public string? PartyType { get; set; } // 'customer' or 'supplier'

        [Column("status")]
        public string? Status { get; set; } // 'Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé', 'Converti'

        [Column("total_amount")]
        public decimal TotalAmount { get; set; }

        [Column("discount")]
        public decimal Discount { get; set; }

        [Column("notes")]
        public string? Notes { get; set; }

        [Column("valid_until")]
        public DateTime? ValidUntil { get; set; }

        [Column("converted_transaction_id")]
        public string? ConvertedTransactionId { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Column("created_by")]
        public string? CreatedBy { get; set; }

        // Computed properties for UI convenience
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified 
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Local) 
            : CreatedAt.ToLocalTime();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PartyName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public System.Collections.Generic.List<PreOrderItem> Items { get; set; } = new();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ShortId => !string.IsNullOrEmpty(Id) && Id.Length >= 8 ? $"#{Id.Substring(0, 8)}" : (Id ?? string.Empty);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayFactureOrigine => string.IsNullOrEmpty(ConvertedTransactionId) 
            ? "Multiples" 
            : (ConvertedTransactionId.Length > 8 ? ConvertedTransactionId.Substring(0, 8) : ConvertedTransactionId);
    }
}
