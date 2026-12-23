using System;
using System.Collections.Generic;
using System.Linq;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    /// <summary>
    /// Shared parser for POS and Purchase bootstrap / delta RPC responses.
    /// </summary>
    internal static class BootstrapResponseParser
    {
        public static List<Profile> ParseParties(JArray? arr, string role)
        {
            var list = new List<Profile>();
            if (arr == null) return list;

            foreach (var p in arr.OfType<JObject>())
            {
                list.Add(new Profile
                {
                    Id = p.Value<string?>("id") ?? string.Empty,
                    Name = p.Value<string?>("name"),
                    Phone = p.Value<string?>("phone"),
                    Email = p.Value<string?>("email"),
                    Address = p.Value<string?>("address"),
                    WilayaId = p.Value<int?>("wilaya_id"),
                    CommuneId = p.Value<int?>("commune_id"),
                    WilayaName = p.Value<string?>("wilaya_name") ?? string.Empty,
                    TotalDebt = p.Value<decimal?>("total_debt") ?? 0m,
                    ContactName = p.Value<string?>("contact_name"),
                    RC = p.Value<string?>("rc"),
                    NIF = p.Value<string?>("nif"),
                    UpdatedAt = ParseUtcTimestamp(p["updated_at"]),
                    Role = role
                });
            }
            return list;
        }

        public static List<Product> ParseProducts(JArray? arr, bool canViewBuying)
        {
            var list = new List<Product>();
            if (arr == null) return list;

            foreach (var row in arr.OfType<JObject>())
            {
                if (!Guid.TryParse(row.Value<string?>("id"), out var pid))
                    continue;

                decimal? buyingPrice = canViewBuying ? row.Value<decimal?>("buying_price") : null;
                var p = new Product
                {
                    Id = pid,
                    Name = row.Value<string?>("name") ?? string.Empty,
                    Reference = row.Value<string?>("reference"),
                    Barcode = row.Value<string?>("barcode"),
                    Brand = row.Value<string?>("brand"),
                    CategoryId = row.Value<int?>("category_id"),
                    CategoryName = row.Value<string?>("category_name") ?? "-",
                    PiecesPerCarton = row.Value<int?>("pieces_per_carton") ?? 1,
                    BuyingPrice = buyingPrice,
                    PricePerUnit = row.Value<decimal?>("price_per_unit") ?? 0m,
                    PricePerCarton = row.Value<decimal?>("price_per_carton") ?? 0m,
                    StockActuel = row.Value<int?>("stock_actuel") ?? 0,
                    StockMinimum = row.Value<int?>("stock_minimum") ?? 10,
                    IsActive = row.Value<bool?>("is_active") ?? true,
                    UpdatedAt = ParseUtcTimestamp(row["updated_at"]),
                    FifoAvgCost = canViewBuying ? (row.Value<decimal?>("fifo_avg_cost") ?? (buyingPrice ?? 0m)) : 0m
                };

                ProductService.ApplyComputedUiFields(p);
                list.Add(p);
            }
            return list;
        }

        public static List<ExpenseRegisterOptionDto> ParseRegisters(JArray? arr)
        {
            var list = new List<ExpenseRegisterOptionDto>();
            if (arr == null) return list;

            foreach (var r in arr.OfType<JObject>())
            {
                if (!Guid.TryParse(r.Value<string?>("id"), out var rid))
                    continue;

                var shortLabel = r.Value<string?>("short_label") ?? "Caisse";
                list.Add(new ExpenseRegisterOptionDto
                {
                    Id = rid,
                    Type = r.Value<string?>("type") ?? "driver",
                    DriverId = Guid.TryParse(r.Value<string?>("driver_id"), out var did) ? did : null,
                    DriverName = r.Value<string?>("driver_name") ?? string.Empty,
                    Label = shortLabel,
                    ShortLabel = shortLabel,
                    CurrentBalance = r.Value<decimal?>("current_balance") ?? 0m,
                    IsClosed = false,
                    Date = r.Value<DateTime?>("date")
                });
            }
            return list;
        }

        public static DateTime? ParseUtcTimestamp(JToken? token)
        {
            if (token == null || token.Type == JTokenType.Null)
                return null;

            if (token.Type == JTokenType.Date)
            {
                var dt = token.Value<DateTime>();
                return dt.Kind == DateTimeKind.Utc ? dt : dt.ToUniversalTime();
            }

            if (DateTimeOffset.TryParse(token.ToString(), out var dto))
                return dto.UtcDateTime;

            return null;
        }
    }
}
