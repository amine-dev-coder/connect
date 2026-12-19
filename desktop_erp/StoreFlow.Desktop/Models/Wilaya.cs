using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("wilayas")]
    public class Wilaya : BaseModel
    {
        [PrimaryKey("wilaya_id")]
        public int WilayaId { get; set; }

        [Column("wilaya_name_latin")]
        public string? WilayaNameLatin { get; set; }

        [Column("wilaya_name_arabic")]
        public string? WilayaNameArabic { get; set; }

        public override string ToString() => WilayaNameLatin;
    }
}
