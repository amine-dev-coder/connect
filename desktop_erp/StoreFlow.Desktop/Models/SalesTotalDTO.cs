using System.Text.Json.Serialization;

namespace StoreFlow.Desktop.Models
{
    public class SalesTotalDTO
    {
        [JsonPropertyName("brut")]
        public decimal Brut { get; set; }

        [JsonPropertyName("remises")]
        public decimal Remises { get; set; }

        [JsonPropertyName("retours")]
        public decimal Retours { get; set; }

        [JsonPropertyName("net")]
        public decimal Net { get; set; }

        [JsonPropertyName("encaisse")]
        public decimal Encaisse { get; set; }

        [JsonPropertyName("credit")]
        public decimal Credit { get; set; }

        [JsonPropertyName("marge_brute")]
        public decimal MargeBrute { get; set; }

        [JsonPropertyName("nb_factures")]
        public int NbFactures { get; set; }

        [JsonPropertyName("panier_moyen")]
        public decimal PanierMoyen { get; set; }
    }
}
