using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("expense_categories")]
    public class ExpenseCategory : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("name")]
        public string? Name { get; set; }

        [Column("is_active")]
        public bool? IsActive { get; set; }

        [Column("created_at")]
        public DateTime? CreatedAt { get; set; }

        public override string ToString()
        {
            return Name ?? "Catégorie inconnue";
        }
    }
}
