using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("transaction_items")]
    public class TransactionItem : BaseModel
    {
        public const string SafeSelectColumns =
            "id, transaction_id, product_id, product_name, quantity, returned_quantity, unit_price, discount_percent, total_price, original_transaction_id, product_brand, product_reference";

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

        [Column("fifo_actual_cogs")]
        public decimal FifoActualCogs { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal LineMargin => Math.Round(TotalPrice - FifoActualCogs, 2);

        [Column("original_transaction_id")]
        public string? OriginalTransactionId { get; set; }

        [Column("product_brand")]
        public string? ProductBrand { get; set; }

        [Column("product_reference")]
        public string? ProductReference { get; set; }
    }
}
