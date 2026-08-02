using System;

namespace StoreFlow.Desktop.Models
{
    public class TreasuryDashboardData
    {
        public decimal TotalCashAvailable { get; set; }
        public int ActiveRegistersCount { get; set; }
        public decimal TotalCollectedToday { get; set; }
        public DateTime LastUpdated { get; set; }
    }
}
