using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("communes")]
    public class Commune : BaseModel
    {
        [PrimaryKey("commune_id")]
        public int CommuneId { get; set; }

        [Column("commune_name_latin")]
        public string? CommuneNameLatin { get; set; }

        [Column("commune_name_arabic")]
        public string? CommuneNameArabic { get; set; }

        [Column("wilaya_id")]
        public int WilayaId { get; set; }

        public override string ToString() => CommuneNameLatin ?? string.Empty;
    }
}
