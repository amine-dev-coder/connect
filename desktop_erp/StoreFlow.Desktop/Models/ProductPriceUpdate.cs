using System;

namespace StoreFlow.Desktop.Models
{
    public class ProductPriceUpdate
    {
        public Guid ProductId { get; set; }
        public decimal PurchasePrice { get; set; }
        public decimal RetailPrice { get; set; }
        public decimal WholesalePrice { get; set; }
    }
}
