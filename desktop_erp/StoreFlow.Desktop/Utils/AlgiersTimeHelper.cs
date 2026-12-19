using System;
using System.Globalization;

namespace StoreFlow.Desktop.Utils
{
    public static class AlgiersTimeHelper
    {
        private static readonly TimeZoneInfo _algiersTz = ResolveAlgiersTimeZone();

        private static TimeZoneInfo ResolveAlgiersTimeZone()
        {
            try
            {
                if (TimeZoneInfo.TryFindSystemTimeZoneById("Africa/Algiers", out var tz))
                    return tz;
                if (TimeZoneInfo.TryFindSystemTimeZoneById("W. Central Africa Standard Time", out tz))
                    return tz;
            }
            catch
            {
                // Fallback to fixed UTC+1 below
            }

            return TimeZoneInfo.CreateCustomTimeZone(
                "Africa/Algiers",
                TimeSpan.FromHours(1),
                "Africa/Algiers (UTC+1)",
                "Africa/Algiers Standard Time");
        }

        public static DateTime Now => TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, _algiersTz);

        public static DateTime ToAlgiersTime(DateTime dt)
        {
            if (dt == default) return Now;
            return dt.Kind switch
            {
                DateTimeKind.Utc => TimeZoneInfo.ConvertTimeFromUtc(dt, _algiersTz),
                DateTimeKind.Local => TimeZoneInfo.ConvertTimeFromUtc(dt.ToUniversalTime(), _algiersTz),
                _ => TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(dt, DateTimeKind.Local).ToUniversalTime(), _algiersTz)
            };
        }

        public static DateTime ToAlgiersDate(DateTime dt)
        {
            if (dt == default) return Now.Date;
            return dt.Kind == DateTimeKind.Utc
                ? TimeZoneInfo.ConvertTimeFromUtc(dt, _algiersTz).Date
                : dt.Date;
        }

        public static string FormatDateTime(DateTime dt, string format = "dd/MM/yyyy HH:mm")
            => ToAlgiersTime(dt).ToString(format, CultureInfo.InvariantCulture);

        public static string FormatDate(DateTime dt, string format = "dd/MM/yyyy")
            => ToAlgiersDate(dt).ToString(format, CultureInfo.InvariantCulture);
    }
}
