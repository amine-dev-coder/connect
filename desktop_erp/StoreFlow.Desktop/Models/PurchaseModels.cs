using System;
using System.Collections.Generic;

namespace StoreFlow.Desktop.Models
{
    public sealed class PurchaseBootstrapResult
    {
        public bool Unchanged { get; set; }
        public bool IsDelta { get; set; }
        public bool FullProducts { get; set; } = true;
        public bool RegistersChanged { get; set; } = true;
        public DateTime? ServerTimestampUtc { get; set; }
        public List<Profile> Suppliers { get; set; } = new();
        public List<Product> Products { get; set; } = new();
        public List<ExpenseRegisterOptionDto> OpenRegisters { get; set; } = new();
    }

    public sealed class PurchaseLineRequest
    {
        public Guid ProductId { get; set; }
        public int Quantity { get; set; }
        public decimal UnitPrice { get; set; }
        public decimal DiscountPercent { get; set; }
        public bool UpdateSellingPrices { get; set; }
        public decimal RetailPrice { get; set; }
        public decimal WholesalePrice { get; set; }
    }

    public sealed class PurchaseTransactionResult
    {
        public bool Success { get; set; }
        public bool IdempotentReplay { get; set; }
        public Guid TransactionId { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public decimal Subtotal { get; set; }
        public decimal Discount { get; set; }
        public decimal TotalAmount { get; set; }
        public decimal AmountPaid { get; set; }
        public decimal InvoiceAmountPaid { get; set; }
        public decimal ExcessFifoPaid { get; set; }
        public Guid? ExcessPaymentId { get; set; }
        public decimal DebtBefore { get; set; }
        public decimal DebtAfter { get; set; }
        public int ItemsCount { get; set; }
    }
}
