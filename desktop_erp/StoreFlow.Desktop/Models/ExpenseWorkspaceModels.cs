using System;
using System.Collections.Generic;
using System.Globalization;

namespace StoreFlow.Desktop.Models
{
    public sealed class ExpenseWorkspaceSummaryDto
    {
        public decimal TotalAmount { get; set; }
        public int ExpenseCount { get; set; }
        public decimal AvgAmount { get; set; }
        public int ReversedCount { get; set; }
        public decimal CurrentMonthTotal { get; set; }
        public decimal PrevMonthTotal { get; set; }
        public decimal PeriodPrevTotal { get; set; }
        public bool HasCustomPrev { get; set; }
        public string TopCategoryName { get; set; } = "Aucune";
        public decimal TopCategoryAmount { get; set; }
        public decimal TopCategorySharePct { get; set; }
    }

    public sealed class ExpenseCategoryBreakdownDto
    {
        public Guid? CategoryId { get; set; }
        public string CategoryName { get; set; } = "Divers";
        public int ExpenseCount { get; set; }
        public decimal TotalAmount { get; set; }
        public decimal SharePct { get; set; }

        public string DisplayTotal => $"{TotalAmount:N2} DA";
        public string DisplayShare => $"{SharePct:N1} %";
    }

    public sealed class ExpenseRegisterOptionDto
    {
        public Guid? Id { get; set; }
        public string Type { get; set; } = "driver";
        public Guid? DriverId { get; set; }
        public string DriverName { get; set; } = string.Empty;
        public string Label { get; set; } = string.Empty;
        public string ShortLabel { get; set; } = string.Empty;
        public decimal CurrentBalance { get; set; }
        public bool IsClosed { get; set; }
        public DateTime? Date { get; set; }

        public string DisplayModalLabel => !Id.HasValue
            ? ShortLabel
            : $"{ShortLabel} — Solde : {CurrentBalance:N2} DA";

        public override string ToString() => ShortLabel;
    }

    public sealed class ExpenseWorkspaceItemDto
    {
        public Guid Id { get; set; }
        public Guid RegisterId { get; set; }
        public string RegisterType { get; set; } = "driver";
        public bool RegisterClosed { get; set; }
        public string RegisterLabel { get; set; } = "Caisse";
        public Guid? TransactionId { get; set; }
        public decimal Amount { get; set; }
        public DateTime Timestamp { get; set; }
        public string Title { get; set; } = string.Empty;
        public Guid? ExpenseCategoryId { get; set; }
        public string ExpenseCategoryName { get; set; } = "Divers";
        public Guid? DriverId { get; set; }
        public string DriverName { get; set; } = "Système";
        public string DriverRole { get; set; } = "driver";
        public bool IsReversed { get; set; }
        public DateTime? ReversedAt { get; set; }
        public string? ReversalTitle { get; set; }

        public DateTime LocalTimestamp => Timestamp.Kind == DateTimeKind.Unspecified
            ? DateTime.SpecifyKind(Timestamp, DateTimeKind.Utc).ToLocalTime()
            : Timestamp.ToLocalTime();

        public string DisplayDateTime => LocalTimestamp.ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture);

        public string DisplayAmount => IsReversed
            ? $"{Amount:N2} DA"
            : $"-{Amount:N2} DA";

        public string AmountColor => IsReversed ? "#94A3B8" : "#DC2626";
        public double RowOpacity => IsReversed ? 0.62 : 1.0;

        public string StatusLabel => IsReversed ? "Contre-passée" : "Active";
        public string StatusBg => IsReversed ? "#FEF2F2" : "#ECFDF5";
        public string StatusFg => IsReversed ? "#B91C1C" : "#047857";
        public string StatusBorder => IsReversed ? "#FECACA" : "#A7F3D0";

        public string RegisterBadgeBg => string.Equals(RegisterType, "admin", StringComparison.OrdinalIgnoreCase)
            ? "#EEF2FF"
            : "#F1F5F9";
        public string RegisterBadgeFg => string.Equals(RegisterType, "admin", StringComparison.OrdinalIgnoreCase)
            ? "#3730A3"
            : "#475569";

        public bool CanEdit => !IsReversed && !RegisterClosed;
        public bool CanReverse => !IsReversed;

        public string EditToolTip => IsReversed
            ? "Une dépense contre-passée ne peut plus être modifiée."
            : RegisterClosed
                ? "Caisse clôturée : modification bloquée (utilisez Contre-passer pour annuler)."
                : "Modifier cette dépense";

        public string ReverseToolTip => IsReversed
            ? "Déjà contre-passée"
            : RegisterClosed
                ? "Contre-passer sur la Caisse Admin ouverte"
                : "Annuler par contre-passation comptable";

        public string? RowTooltip => IsReversed
            ? ReversalTitle ?? "Dépense annulée par contre-passation"
            : null;
    }

    public sealed class ExpensesWorkspaceResult
    {
        public ExpenseWorkspaceSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public List<ExpenseCategoryBreakdownDto> CategoryBreakdown { get; set; } = new();
        public List<ExpenseWorkspaceItemDto> Items { get; set; } = new();
        public List<ExpenseRegisterOptionDto> OpenRegisters { get; set; } = new();
        public List<ExpenseRegisterOptionDto> AllRegisters { get; set; } = new();
        public List<ExpenseCategory> Categories { get; set; } = new();
    }
}
