using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("collection_reminders")]
    public class CollectionReminder : BaseModel
    {
        [PrimaryKey("id", false)]
        public string? Id { get; set; }

        [Postgrest.Attributes.Column("customer_id")]
        public string? CustomerId { get; set; }

        [Postgrest.Attributes.Column("amount")]
        public decimal Amount { get; set; }

        [Postgrest.Attributes.Column("due_date")]
        public DateTime DueDate { get; set; }

        [Postgrest.Attributes.Column("assigned_driver_id")]
        public string? AssignedDriverId { get; set; }

        [Postgrest.Attributes.Column("notes")]
        public string? Notes { get; set; }

        [Postgrest.Attributes.Column("status")]
        public string? Status { get; set; }

        [Postgrest.Attributes.Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Postgrest.Attributes.Column("collected_at")]
        public DateTime? CollectedAt { get; set; }
    }

    public class CollectionReminderWithCustomer : CollectionReminder
    {
        public string? CustomerName { get; set; }
        public string? CustomerInitials 
        {
            get
            {
                if (string.IsNullOrWhiteSpace(CustomerName)) return "?";
                var parts = CustomerName.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 2)
                    return $"{parts[0][0]}{parts[1][0]}".ToUpper();
                return parts[0].Substring(0, Math.Min(2, parts[0].Length)).ToUpper();
            }
        }
    }
}
