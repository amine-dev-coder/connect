using System;
using System.Globalization;
using Newtonsoft.Json;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("kpi_targets")]
    public class KpiTarget : BaseModel
    {
        [PrimaryKey("id", false)]
        public string Id { get; set; } = string.Empty;

        [Column("metric_type")]
        public string MetricType { get; set; } = "Revenue"; // 'Revenue', 'NetProfit', 'Collections'

        [Column("driver_id")]
        public string? DriverId { get; set; } // NULL = Company target, UUID = Driver target

        [Column("target_value")]
        public decimal TargetValue { get; set; }

        // Stored as pure 'yyyy-MM-dd' strings so PostgrestContractResolver can never shift dates by UTC offset.
        [Column("start_date")]
        public string StartDateIso { get; set; } = string.Empty;

        [Column("end_date")]
        public string EndDateIso { get; set; } = string.Empty;

        [Column("created_at")]
        public DateTime CreatedAt { get; set; }

        [Column("updated_at")]
        public DateTime UpdatedAt { get; set; }

        [JsonIgnore]
        public DateTime StartDate
        {
            get => ParseDateOnly(StartDateIso);
            set => StartDateIso = value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }

        [JsonIgnore]
        public DateTime EndDate
        {
            get => ParseDateOnly(EndDateIso);
            set => EndDateIso = value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }

        private static DateTime ParseDateOnly(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return default;
            var datePart = raw.Length >= 10 ? raw.Substring(0, 10) : raw;
            if (DateTime.TryParseExact(datePart, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var exact))
            {
                return DateTime.SpecifyKind(exact, DateTimeKind.Unspecified);
            }
            if (DateTime.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed))
            {
                return DateTime.SpecifyKind(parsed.Date, DateTimeKind.Unspecified);
            }
            return default;
        }

        [JsonIgnore]
        public string MetricDisplayName => MetricType switch
        {
            "NetProfit" => "Bénéfice Net",
            "Collections" => "Encaissements",
            _ => "Chiffre d'Affaires Net"
        };

        [JsonIgnore]
        public int DurationDays => Math.Max(1, (int)(EndDate.Date - StartDate.Date).TotalDays + 1);
    }
}
