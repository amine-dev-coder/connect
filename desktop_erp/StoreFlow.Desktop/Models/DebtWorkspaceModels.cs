using System;
using System.Collections.Generic;
using System.Linq;

namespace StoreFlow.Desktop.Models
{
    public sealed class DebtWorkspaceSummaryDto
    {
        public decimal TotalReceivable { get; set; }
        public int DebtorCount { get; set; }
        public int OpenInvoicesCount { get; set; }
        public decimal OpenInvoicesTotal { get; set; }
        public decimal Overdue30Amount { get; set; }
        public int Overdue30Count { get; set; }
        public decimal Overdue60Amount { get; set; }
        public decimal AdvanceCreditTotal { get; set; }
        public int AdvanceCreditCount { get; set; }
    }

    public sealed class OpenInvoiceItemDto
    {
        public Guid Id { get; set; }
        public string DocRef { get; set; } = string.Empty;
        public DateTime CreatedAt { get; set; }
        public decimal TotalAmount { get; set; }
        public decimal AmountPaid { get; set; }
        public decimal RemainingAmount { get; set; }
        public int AgeDays { get; set; }
        public string DriverName { get; set; } = string.Empty;

        public DateTime LocalCreatedAt => CreatedAt.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc).ToLocalTime()
            : CreatedAt.ToLocalTime();

        public string DisplayDate => LocalCreatedAt.ToString("dd/MM/yyyy");
        public string AgeBadgeText => AgeDays == 0 ? "Aujourd'hui" : $"{AgeDays} j";
        public string AgeBadgeBg => AgeDays >= 60 ? "#FEE2E2" : (AgeDays >= 30 ? "#FEF3C7" : "#F1F5F9");
        public string AgeBadgeFg => AgeDays >= 60 ? "#B91C1C" : (AgeDays >= 30 ? "#B45309" : "#475569");
    }

    public sealed class DebtorWorkspaceItemDto
    {
        public string Id { get; set; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public string? Phone { get; set; }
        public string? Email { get; set; }
        public string? Address { get; set; }
        public int? WilayaId { get; set; }
        public string WilayaName { get; set; } = string.Empty;
        public decimal TotalDebt { get; set; }
        public string? RC { get; set; }
        public string? NIF { get; set; }
        public string? ContactName { get; set; }
        public int OpenInvoicesCount { get; set; }
        public decimal ReconciledOpenInvoicesTotal { get; set; }
        public DateTime? OldestUnpaidDate { get; set; }
        public int MaxAgeDays { get; set; }
        public DateTime? LastPaymentDate { get; set; }
        public decimal LastPaymentAmount { get; set; }
        public List<OpenInvoiceItemDto> OpenInvoices { get; set; } = new();

        public string Initials
        {
            get
            {
                if (string.IsNullOrWhiteSpace(Name)) return "T";
                var parts = Name.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 2) return $"{char.ToUpperInvariant(parts[0][0])}{char.ToUpperInvariant(parts[1][0])}";
                return Name.Substring(0, Math.Min(2, Name.Length)).ToUpperInvariant();
            }
        }

        public string Subtitle
        {
            get
            {
                var parts = new[]
                {
                    string.IsNullOrWhiteSpace(Phone) ? null : Phone.Trim(),
                    string.IsNullOrWhiteSpace(WilayaName) ? null : WilayaName.Trim(),
                    string.IsNullOrWhiteSpace(RC) ? null : $"RC {RC.Trim()}"
                }.Where(s => !string.IsNullOrWhiteSpace(s)).ToList();

                return parts.Count > 0 ? string.Join(" • ", parts) : "Aucune coordonnée";
            }
        }

        public string LastPaymentDisplay => LastPaymentDate.HasValue
            ? $"{LastPaymentAmount:N2} DA le {(LastPaymentDate.Value.Kind == DateTimeKind.Unspecified ? DateTime.SpecifyKind(LastPaymentDate.Value, DateTimeKind.Utc).ToLocalTime() : LastPaymentDate.Value.ToLocalTime()):dd/MM/yyyy}"
            : "Aucun règlement récent";

        public decimal ReconciliationDelta => Math.Round(TotalDebt - ReconciledOpenInvoicesTotal, 2);
        public bool HasReconciliationGap => Math.Abs(ReconciliationDelta) >= 0.01m;

        public string BalanceFg => TotalDebt < 0 ? "#047857" : (TotalDebt > 0 ? "#DC2626" : "#475569");
        public string BalanceBg => TotalDebt < 0 ? "#ECFDF5" : (TotalDebt > 0 ? "#FEF2F2" : "#F1F5F9");

        public string AgeBadgeLabel => OpenInvoicesCount == 0
            ? (TotalDebt < 0 ? "Avance" : "Sans facture")
            : (MaxAgeDays == 0 ? "0 j" : $"{MaxAgeDays} j");

        public string AgeBadgeBg => OpenInvoicesCount == 0
            ? "#F1F5F9"
            : (MaxAgeDays >= 60 ? "#FEE2E2" : (MaxAgeDays >= 30 ? "#FEF3C7" : "#EFF6FF"));

        public string AgeBadgeFg => OpenInvoicesCount == 0
            ? "#64748B"
            : (MaxAgeDays >= 60 ? "#B91C1C" : (MaxAgeDays >= 30 ? "#B45309" : "#1D4ED8"));
    }

    public sealed class DebtWorkspaceResult
    {
        public DebtWorkspaceSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal FilteredDebtSum { get; set; }
        public List<DebtorWorkspaceItemDto> Items { get; set; } = new();
        public List<ExpenseRegisterOptionDto> OpenRegisters { get; set; } = new();
    }

    public sealed class DebtPaymentAllocationResult
    {
        public bool Success { get; set; }
        public string Message { get; set; } = string.Empty;
        public string? TransactionId { get; set; }
        public decimal OldDebt { get; set; }
        public decimal NewDebt { get; set; }
        public decimal AmountAllocated { get; set; }
        public decimal UnallocatedCredit { get; set; }
        public string? RegisterId { get; set; }
    }
}
