using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("transaction_items")]
    public class TransactionItem : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("transaction_id")]
        public string? TransactionId { get; set; }

        [Column("product_id")]
        public string? ProductId { get; set; }

        [Column("product_name")]
        public string? ProductName { get; set; }

        [Column("quantity")]
        public int Quantity { get; set; }

        [Column("returned_quantity")]
        public decimal ReturnedQuantity { get; set; }

        [Column("unit_price")]
        public decimal UnitPrice { get; set; }

        [Column("discount_percent")]
        public decimal DiscountPercent { get; set; }

        [Column("total_price")]
        public decimal TotalPrice { get; set; }

        [Column("original_transaction_id")]
        public string? OriginalTransactionId { get; set; }

        [Column("product_brand")]
        public string? ProductBrand { get; set; }

        [Column("product_reference")]
        public string? ProductReference { get; set; }
    }
}
