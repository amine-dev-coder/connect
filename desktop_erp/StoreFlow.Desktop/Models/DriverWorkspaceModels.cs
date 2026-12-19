using System;
using System.Collections.Generic;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Models
{
    public class DriverWorkspaceDashboardData
    {
        public string AsOfDate { get; set; } = string.Empty;
        public DriverKpiProgressData? KpiProgress { get; set; }
        public DriverCashRegisterSummary? CashRegister { get; set; }
        public DriverWorkspaceStats Stats { get; set; } = new();
        public List<DriverAssignedOrderItem> AssignedOrders { get; set; } = new();
        public List<DriverTodayTransactionItem> TodayTransactions { get; set; } = new();
        public List<DriverDueReminderItem> TodayReminders { get; set; } = new();
    }

    public class DriverKpiProgressData
    {
        public bool HasAnyTarget { get; set; }
        public bool HasActiveMonthTarget { get; set; }
        public int DaysInMonth { get; set; }
        public int DaysElapsed { get; set; }
        public int DaysRemaining { get; set; }

        public decimal TodayRevenueActual { get; set; }
        public decimal TodayRevenueTarget { get; set; }
        public decimal MonthRevenueActual { get; set; }
        public decimal MonthRevenueTarget { get; set; }

        public decimal TodayCollectionsActual { get; set; }
        public decimal TodayCollectionsTarget { get; set; }
        public decimal MonthCollectionsActual { get; set; }
        public decimal MonthCollectionsTarget { get; set; }

        public DriverKpiExceptionData? ActiveException { get; set; }
        public List<DriverKpiMonthBreakdown> MonthlyBreakdown { get; set; } = new();
    }

    public class DriverKpiExceptionData
    {
        public string MetricType { get; set; } = string.Empty;
        public string StartDate { get; set; } = string.Empty;
        public string EndDate { get; set; } = string.Empty;
        public decimal TargetValue { get; set; }
        public decimal ActualValue { get; set; }
        public int DurationDays { get; set; }

        public string MetricLabel => MetricType == "Collections" ? "Encaissements" : "Chiffre d'Affaires";
        public double ProgressPct => TargetValue > 0 ? Math.Min(100.0, (double)(ActualValue / TargetValue * 100m)) : 0;
    }

    public class DriverKpiMonthBreakdown
    {
        public int MonthNum { get; set; }
        public decimal RevenueActual { get; set; }
        public decimal RevenueTarget { get; set; }
        public decimal CollectionsActual { get; set; }
        public decimal CollectionsTarget { get; set; }

        public string MonthName => MonthNum switch
        {
            1 => "Janvier",
            2 => "Février",
            3 => "Mars",
            4 => "Avril",
            5 => "Mai",
            6 => "Juin",
            7 => "Juillet",
            8 => "Août",
            9 => "Septembre",
            10 => "Octobre",
            11 => "Novembre",
            12 => "Décembre",
            _ => MonthNum.ToString()
        };

        public string RevenuePctText => RevenueTarget > 0 ? $"{RevenueActual / RevenueTarget * 100m:N0}%" : "—";
        public string CollectionsPctText => CollectionsTarget > 0 ? $"{CollectionsActual / CollectionsTarget * 100m:N0}%" : "—";
    }

    public class DriverCashRegisterSummary
    {
        public string Id { get; set; } = string.Empty;
        public decimal OpeningBalance { get; set; }
        public decimal CurrentBalance { get; set; }
        public decimal InflowsTotal { get; set; }
        public decimal OutflowsTotal { get; set; }
        public string Date { get; set; } = string.Empty;
        public bool IsClosed { get; set; }
    }

    public class DriverWorkspaceStats
    {
        public decimal TodaySalesAmount { get; set; }
        public int TodaySalesCount { get; set; }
        public decimal TodayReturnsAmount { get; set; }
        public decimal TodayCollected { get; set; }
        public decimal WeekSalesAmount { get; set; }
        public int WeekSalesCount { get; set; }
        public decimal MonthSalesAmount { get; set; }
        public int MonthSalesCount { get; set; }
    }

    public class DriverAssignedOrderItem
    {
        public string Id { get; set; } = string.Empty;
        public string DocRef { get; set; } = string.Empty;
        public string CustomerName { get; set; } = string.Empty;
        public string CustomerPhone { get; set; } = string.Empty;
        public string CustomerAddress { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public decimal TotalAmount { get; set; }
        public decimal PaidAmount { get; set; }
        public int ItemsCount { get; set; }
        public bool IsAssignedToMe { get; set; }
        public DateTime CreatedAt { get; set; }

        public string LocalDateDisplay => AlgiersTimeHelper.ToAlgiersTime(CreatedAt).ToString("dd/MM HH:mm");
        public string ScopeBadge => IsAssignedToMe ? "Assignée" : "Libre";
    }

    public class DriverTodayTransactionItem
    {
        public string Id { get; set; } = string.Empty;
        public string Category { get; set; } = string.Empty;
        public string DocRef { get; set; } = string.Empty;
        public string PartyName { get; set; } = string.Empty;
        public decimal TotalAmount { get; set; }
        public decimal AmountPaid { get; set; }
        public decimal RemainingAmount { get; set; }
        public string? PaymentMethod { get; set; }
        public DateTime CreatedAt { get; set; }

        public string TimeDisplay => AlgiersTimeHelper.ToAlgiersTime(CreatedAt).ToString("HH:mm");

        public string TypeLabel => Category switch
        {
            "sale" => "Vente",
            "sale_return" => "Avoir Client",
            "customer_payment" => "Encaissement",
            "purchase" => "Achat",
            "purchase_return" => "Avoir Fourn.",
            "supplier_payment" => "Règlement Fourn.",
            _ => Category
        };
    }

    public class DriverDueReminderItem
    {
        public string Id { get; set; } = string.Empty;
        public string CustomerId { get; set; } = string.Empty;
        public string CustomerName { get; set; } = string.Empty;
        public string CustomerPhone { get; set; } = string.Empty;
        public decimal CustomerDebt { get; set; }
        public decimal Amount { get; set; }
        public string DueDate { get; set; } = string.Empty;
        public string? Notes { get; set; }
    }

    public class TransferTargetRegisterOption
    {
        public string RegisterId { get; set; } = string.Empty;
        public string DriverId { get; set; } = string.Empty;
        public string DriverName { get; set; } = string.Empty;
        public string DriverRole { get; set; } = string.Empty;
        public string RegisterDate { get; set; } = string.Empty;

        public string DisplayLabel => string.Equals(DriverRole, "admin", StringComparison.OrdinalIgnoreCase)
            ? $"Caisse Admin ({DriverName})"
            : $"Caisse {DriverName} ({RegisterDate})";
    }
}
