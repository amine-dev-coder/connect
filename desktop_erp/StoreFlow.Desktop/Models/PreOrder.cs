using System;
using System.Collections.Generic;
using System.Linq;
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

        [Column("visible_to_drivers")]
        public bool VisibleToDrivers { get; set; }

        [Column("settlement_mode")]
        public string? SettlementMode { get; set; } // 'debt' or 'cash'

        [Column("cash_register_id")]
        public string? CashRegisterId { get; set; }

        // Computed / Hydrated UI properties
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CreatedByRole { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsDriverCreator => string.Equals(CreatedByRole, "driver", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DriverVisibilityLabel => IsDriverCreator
            ? $"Livreur ({CreatedByName})"
            : (VisibleToDrivers ? "Visible Mobile" : "Admin seul");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DriverVisibilityBg => IsDriverCreator
            ? "#EEF2FF"
            : (VisibleToDrivers ? "#ECFDF5" : "#F1F5F9");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DriverVisibilityFg => IsDriverCreator
            ? "#4338CA"
            : (VisibleToDrivers ? "#047857" : "#64748B");
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PartyName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PartyPhone { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? PartyWilaya { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal PartyDebt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? CreatedByName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? ConvertedDocRef { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? OriginDocRef { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? RegisterLabel { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string? DocRef { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal ConvertedAmountPaid { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool ConvertedIsCancelled { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsExpired { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int ItemsCount { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public List<PreOrderItem> Items { get; set; } = new();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string ShortId
        {
            get
            {
                if (string.IsNullOrEmpty(Id)) return string.Empty;
                var hex = Id.Replace("-", "");
                if (hex.Length > 8) hex = hex.Substring(0, 8);
                hex = hex.ToUpperInvariant();
                return Type switch
                {
                    "devis" => $"#PRO-{hex}",
                    "bon_commande" => $"#BC-{hex}",
                    "avoir_client" => $"#AVR-{hex}",
                    "avoir_fournisseur" => $"#AVF-{hex}",
                    _ => $"#{hex}"
                };
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayValidUntil => ValidUntil.HasValue
            ? (ValidUntil.Value.Kind == DateTimeKind.Unspecified
                ? ValidUntil.Value.ToString("dd/MM/yyyy")
                : ValidUntil.Value.ToLocalTime().ToString("dd/MM/yyyy"))
            : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayDate => LocalCreatedAt.ToString("dd/MM/yyyy");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int DisplayItemsCount => ItemsCount > 0 ? ItemsCount : Items.Count;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsConverted => string.Equals(Status, "Converti", StringComparison.OrdinalIgnoreCase)
                                   || (!string.Equals(Type, "avoir_client", StringComparison.OrdinalIgnoreCase)
                                       && !string.Equals(Type, "avoir_fournisseur", StringComparison.OrdinalIgnoreCase)
                                       && !string.IsNullOrWhiteSpace(ConvertedTransactionId));

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsDraftAvoir => string.Equals(Status, "Brouillon", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsValidatedAvoir => string.Equals(Status, "Validé", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsCancelledAvoir => string.Equals(Status, "Annulé", StringComparison.OrdinalIgnoreCase);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool? CanEditPermission { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool? CanDeletePermission { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanEdit => (CanEditPermission ?? true) && !IsConverted && !IsValidatedAvoir && !IsCancelledAvoir;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanDelete => (CanDeletePermission ?? true) && !IsConverted && !IsValidatedAvoir && !IsCancelledAvoir;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanConvert => CanEdit;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanEditOrDelete => CanEdit && CanDelete;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanOpenLinkedTransaction => IsValidatedAvoir && !string.IsNullOrWhiteSpace(ConvertedTransactionId);

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string SettlementLabel => string.Equals(SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
            ? (string.IsNullOrWhiteSpace(RegisterLabel) ? "Espèces" : $"Espèces ({RegisterLabel})")
            : "Sur Dette";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string SettlementBg => string.Equals(SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
            ? "#FEF3C7"
            : "#EEF2FF";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string SettlementFg => string.Equals(SettlementMode, "cash", StringComparison.OrdinalIgnoreCase)
            ? "#B45309"
            : "#4338CA";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBg => Status switch
        {
            "Envoyé" => "#DBEAFE",
            "Confirmé" or "Validé" => "#D1FAE5",
            "Converti" => "#E0E7FF",
            "Refusé" or "Annulé" => "#FEE2E2",
            _ => "#F1F5F9"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusFg => Status switch
        {
            "Envoyé" => "#1D4ED8",
            "Confirmé" or "Validé" => "#047857",
            "Converti" => "#3730A3",
            "Refusé" or "Annulé" => "#DC2626",
            _ => "#475569"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string PartyDisplaySub => string.Join(" • ", new[]
        {
            string.IsNullOrWhiteSpace(PartyPhone) ? null : PartyPhone,
            string.IsNullOrWhiteSpace(PartyWilaya) ? null : PartyWilaya
        }.Where(s => !string.IsNullOrWhiteSpace(s)));

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayFactureOrigine => !string.IsNullOrWhiteSpace(OriginDocRef)
            ? OriginDocRef
            : !string.IsNullOrWhiteSpace(ConvertedDocRef)
                ? ConvertedDocRef
                : string.IsNullOrEmpty(ConvertedTransactionId)
                    ? "Multiples"
                    : (ConvertedTransactionId.Length > 8 ? ConvertedTransactionId.Substring(0, 8).ToUpperInvariant() : ConvertedTransactionId.ToUpperInvariant());
    }
}
