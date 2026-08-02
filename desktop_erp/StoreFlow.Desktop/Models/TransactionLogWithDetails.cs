using System;

namespace StoreFlow.Desktop.Models
{
    public class TransactionLogWithDetails
    {
        public string Id { get; set; } = string.Empty;
        public string? TransactionId { get; set; }
        public string? PreOrderId { get; set; }
        public string? UserId { get; set; }
        public string? UserName { get; set; }
        public string? ActionType { get; set; }
        public string? ActionTranslated { get; set; }
        public string? OldStatus { get; set; }
        public string? NewStatus { get; set; }
        public string? Reason { get; set; }
        public string? Metadata { get; set; }
        public DateTime CreatedAt { get; set; }
        public DateTime LocalCreatedAt { get; set; }

        // PE specific fields
        public decimal? Amount { get; set; }
        public string? PaymentMethod { get; set; }
        public string? InvoiceNumber { get; set; }
        public string? ClientName { get; set; }
    }
}
