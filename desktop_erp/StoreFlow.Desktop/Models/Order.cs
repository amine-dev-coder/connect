using System;
using Postgrest.Attributes;
using Postgrest.Models;
using Newtonsoft.Json;

namespace StoreFlow.Desktop.Models
{
    [Table("orders")]
    public class Order : BaseModel
    {
        [PrimaryKey("id", false)]
        public string Id { get; set; } = string.Empty;

        [Column("customer_id")]
        public string? CustomerId { get; set; }

        [Column("driver_id")]
        public string? DriverId { get; set; }

        [Column("total_amount")]
        public decimal TotalAmount { get; set; }

        [Column("paid_amount")]
        public decimal PaidAmount { get; set; }

        [Column("status")]
        public string? Status { get; set; }

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        [Column("delivered_at")]
        public DateTime? DeliveredAt { get; set; }

        [Column("delivered_by")]
        public string? DeliveredBy { get; set; }

        [Column("delivery_date")]
        public DateTime? DeliveryDate { get; set; }

        [Column("items")]
        public string? ItemsJson { get; set; }

        [Column("discount")]
        public decimal Discount { get; set; }
    }
}
