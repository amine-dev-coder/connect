using System.Text.Json.Serialization;

namespace StoreFlow.Desktop.Models
{
    public class PurchasesTotalDTO
    {
        [JsonPropertyName("brut")]
        public decimal Brut { get; set; }

        [JsonPropertyName("remises")]
        public decimal Remises { get; set; }

        [JsonPropertyName("retours")]
        public decimal Retours { get; set; }

        [JsonPropertyName("net")]
        public decimal Net { get; set; }

        [JsonPropertyName("paye")]
        public decimal Paye { get; set; }

        [JsonPropertyName("reste_a_payer")]
        public decimal ResteAPayer { get; set; }

        [JsonPropertyName("nb_factures")]
        public int NbFactures { get; set; }

        [JsonPropertyName("panier_moyen")]
        public decimal PanierMoyen { get; set; }
    }
}
