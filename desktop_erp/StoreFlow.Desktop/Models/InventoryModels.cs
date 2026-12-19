using System;
using Newtonsoft.Json;

namespace StoreFlow.Desktop.Models
{
    public class InventoryValueBreakdown
    {
        [JsonProperty("product_id")]
        public Guid ProductId { get; set; }

        [JsonProperty("product_name")]
        public string ProductName { get; set; }

        [JsonProperty("brand")]
        public string Brand { get; set; }

        [JsonProperty("reference")]
        public string Reference { get; set; }

        [JsonProperty("total_quantity")]
        public decimal Quantity { get; set; }

        [JsonProperty("average_unit_cost")]
        public decimal AverageCost { get; set; }

        [JsonProperty("total_value")]
        public decimal TotalValue { get; set; }
    }

    public class InventoryTrendItem
    {
        [JsonProperty("snapshot_date")]
        public DateTime SnapshotDate { get; set; }

        [JsonProperty("total_value")]
        public decimal TotalValue { get; set; }
    }
}
