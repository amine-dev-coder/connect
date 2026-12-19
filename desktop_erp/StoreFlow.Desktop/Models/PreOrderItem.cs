using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("pre_order_items")]
    public class PreOrderItem : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Column("pre_order_id")]
        public string? PreOrderId { get; set; }

        [Column("product_id")]
        public string? ProductId { get; set; }

        [Column("product_name")]
        public string? ProductName { get; set; }

        [Column("product_brand")]
        public string? ProductBrand { get; set; }

        [Column("product_reference")]
        public string? ProductReference { get; set; }

        [Column("quantity")]
        public decimal Quantity { get; set; }

        [Column("unit_price")]
        public decimal UnitPrice { get; set; }

        [Column("discount_percent")]
        public decimal DiscountPercent { get; set; }

        [Column("total_price")]
        public decimal TotalPrice { get; set; }

        [Column("original_transaction_id")]
        public string? OriginalTransactionId { get; set; }

        [Column("original_transaction_item_id")]
        public string? OriginalTransactionItemId { get; set; }

        [Column("original_transaction_number")]
        public string? OriginalTransactionNumber { get; set; }

        [Column("original_transaction_date")]
        public DateTime? OriginalTransactionDate { get; set; }
    }
}
