using System;
using System.Collections.Generic;

namespace StoreFlow.Desktop.Models
{
    public sealed class PreOrderWorkspaceSummaryDto
    {
        public int TotalCount { get; set; }
        public int OpenCount { get; set; }
        public decimal OpenAmount { get; set; }
        public int ConfirmedCount { get; set; }
        public decimal ConfirmedAmount { get; set; }
        public int ConvertedCount { get; set; }
        public decimal ConvertedAmount { get; set; }
        public int ExpiredCount { get; set; }
        public int CancelledRefusedCount { get; set; }
        public decimal ConversionRate { get; set; }
    }

    public sealed class PreOrderWorkspaceResult
    {
        public PreOrderWorkspaceSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal TabTotalAmount { get; set; }
        public bool DriversCanViewAdminProformas { get; set; }
        public List<PreOrder> Items { get; set; } = new();
        public List<Profile> Parties { get; set; } = new();
        public List<Product> Products { get; set; } = new();
        public List<ExpenseRegisterOptionDto> OpenRegisters { get; set; } = new();
    }

    public sealed class PreOrderLineRequest
    {
        public Guid ProductId { get; set; }
        public int Quantity { get; set; }
        public decimal UnitPrice { get; set; }
        public decimal DiscountPercent { get; set; }
    }

    public sealed class PreOrderSaveResult
    {
        public bool Success { get; set; }
        public Guid Id { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public string Type { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public decimal TotalAmount { get; set; }
        public decimal Discount { get; set; }
        public bool VisibleToDrivers { get; set; }
    }

    public sealed class PreOrderConvertResult
    {
        public bool Success { get; set; }
        public bool IdempotentReplay { get; set; }
        public Guid TransactionId { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public string TxDocRef { get; set; } = string.Empty;
        public string Category { get; set; } = string.Empty;
        public decimal TotalAmount { get; set; }
        public decimal Discount { get; set; }
        public decimal AmountPaid { get; set; }
        public decimal InvoiceAmountPaid { get; set; }
        public decimal ExcessFifoPaid { get; set; }
        public Guid? ExcessPaymentId { get; set; }
        public decimal DebtBefore { get; set; }
        public decimal DebtAfter { get; set; }
    }

    public sealed class AvoirWorkspaceSummaryDto
    {
        public int TotalCount { get; set; }
        public int DraftCount { get; set; }
        public decimal DraftAmount { get; set; }
        public int ValidatedCount { get; set; }
        public decimal ValidatedAmount { get; set; }
        public decimal DebtSettledAmount { get; set; }
        public decimal CashSettledAmount { get; set; }
        public int CancelledCount { get; set; }
    }

    public sealed class AvoirWorkspaceResult
    {
        public AvoirWorkspaceSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal TabTotalAmount { get; set; }
        public List<PreOrder> Items { get; set; } = new();
        public List<Profile> Parties { get; set; } = new();
        public List<ExpenseRegisterOptionDto> OpenRegisters { get; set; } = new();
    }

    public sealed class ReturnableItemDto
    {
        public Guid Id { get; set; }
        public Guid TransactionId { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public DateTime TransactionDate { get; set; }
        public Guid ProductId { get; set; }
        public string ProductName { get; set; } = string.Empty;
        public string ProductBrand { get; set; } = string.Empty;
        public string ProductReference { get; set; } = string.Empty;
        public int Quantity { get; set; }
        public int ReturnedQuantity { get; set; }
        public int AvailableQty { get; set; }
        public decimal GrossUnitPrice { get; set; }
        public decimal DiscountPercent { get; set; }
        public decimal NetUnitPrice { get; set; }
    }

    public sealed class ReturnableInvoiceDto
    {
        public Guid Id { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public DateTime CreatedAt { get; set; }
        public decimal TotalAmount { get; set; }
        public decimal Discount { get; set; }
        public decimal AmountPaid { get; set; }
        public decimal RemainingBalance { get; set; }
        public List<ReturnableItemDto> Items { get; set; } = new();

        public string DisplayLabel =>
            $"{DocRef} — {CreatedAt.ToLocalTime():dd/MM/yyyy} — {TotalAmount:N2} DA" +
            (RemainingBalance > 0 ? $" (Reste: {RemainingBalance:N2} DA)" : "");
    }

    public sealed class PartyReturnableHistoryResult
    {
        public List<ReturnableInvoiceDto> Invoices { get; set; } = new();
    }

    public sealed class AvoirDraftLineRequest
    {
        public Guid ProductId { get; set; }
        public int Quantity { get; set; }
        public decimal UnitPrice { get; set; }
        public decimal DiscountPercent { get; set; }
        public Guid? OriginalTransactionId { get; set; }
        public Guid? OriginalTransactionItemId { get; set; }
        public string? OriginalTransactionNumber { get; set; }
        public DateTime? OriginalTransactionDate { get; set; }
    }

    public sealed class AvoirSaveResult
    {
        public bool Success { get; set; }
        public Guid Id { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public decimal TotalAmount { get; set; }
    }
}
