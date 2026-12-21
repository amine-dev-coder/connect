using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using StoreFlow.Desktop.Models;
using Supabase;
using static Postgrest.Constants;
using QueryOptions = Postgrest.QueryOptions;

namespace StoreFlow.Desktop.Services
{
    public class ProductService : IProductService
    {
        private readonly Client _supabase;

        public ProductService(SupabaseService supabaseService)
        {
            _supabase = supabaseService.Client;
        }

        public async Task<bool> ProductExistsAsync(string name, Guid? excludeProductId = null)
        {
            if (string.IsNullOrWhiteSpace(name)) return false;
            var trimmed = name.Trim();

            var response = await _supabase.From<Product>()
                .Select("id, name")
                .Filter("name", Operator.ILike, trimmed)
                .Get();

            return response.Models.Any(p =>
                (!excludeProductId.HasValue || p.Id != excludeProductId.Value) &&
                string.Equals(p.Name?.Trim(), trimmed, StringComparison.OrdinalIgnoreCase));
        }

        public async Task<Product?> GetProductByIdAsync(string id)
        {
            if (Guid.TryParse(id, out var guid))
            {
                var delta = await GetCatalogDeltaAsync(null, includeInactive: true);
                return delta.Items.FirstOrDefault(x => x.Id == guid);
            }
            return null;
        }

        private static void InvalidateProductCache()
        {
            (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.InvalidateProducts();
        }

        public async Task<bool> UpdateProductAsync(Product product)
        {
            var opts = new QueryOptions { Returning = QueryOptions.ReturnType.Minimal };
            var response = await _supabase.From<Product>().Update(product, opts);
            bool ok = response.ResponseMessage?.IsSuccessStatusCode ?? false;
            if (ok) InvalidateProductCache();
            return ok;
        }

        public async Task<(bool Success, string Message)> UpdateProductMetadataAsync(
            Guid id,
            string name,
            string? reference,
            string? brand,
            string? barcode,
            int? categoryId,
            int piecesPerCarton,
            decimal buyingPrice,
            decimal retailPrice,
            decimal wholesalePrice,
            int stockMinimum,
            bool isActive)
        {
            try
            {
                var opts = new QueryOptions { Returning = QueryOptions.ReturnType.Minimal };
                var response = await _supabase.From<Product>()
                    .Where(p => p.Id == id)
                    .Set(p => p.Name, name.Trim())
                    .Set(p => p.Reference, string.IsNullOrWhiteSpace(reference) ? null : reference.Trim())
                    .Set(p => p.Brand, string.IsNullOrWhiteSpace(brand) ? null : brand.Trim())
                    .Set(p => p.Barcode, string.IsNullOrWhiteSpace(barcode) ? null : barcode.Trim())
                    .Set(p => p.CategoryId, categoryId)
                    .Set(p => p.PiecesPerCarton, piecesPerCarton)
                    .Set(p => p.BuyingPrice, buyingPrice)
                    .Set(p => p.PricePerUnit, retailPrice)
                    .Set(p => p.PricePerCarton, wholesalePrice)
                    .Set(p => p.StockMinimum, stockMinimum)
                    .Set(p => p.IsActive, isActive)
                    .Set(p => p.UpdatedAt, DateTime.UtcNow)
                    .Update(opts);

                if (!(response.ResponseMessage?.IsSuccessStatusCode ?? false))
                {
                    return (false, "La mise à jour a été refusée ou le produit est introuvable.");
                }

                InvalidateProductCache();
                return (true, "Produit mis à jour avec succès.");
            }
            catch (Exception ex)
            {
                return (false, $"Erreur lors de la mise à jour : {ex.Message}");
            }
        }

        public async Task<Product> QuickAddProductAsync(
            string name,
            string reference,
            string brand,
            int piecesPerCarton,
            decimal buyingPrice,
            decimal retailPrice,
            decimal wholesalePrice,
            string? barcode = null,
            int? categoryId = null,
            int stockMinimum = 10,
            bool isActive = true)
        {
            var product = new Product
            {
                Id = Guid.NewGuid(),
                Name = name.Trim(),
                Reference = string.IsNullOrWhiteSpace(reference) ? null : reference.Trim(),
                Brand = string.IsNullOrWhiteSpace(brand) ? null : brand.Trim(),
                Barcode = string.IsNullOrWhiteSpace(barcode) ? null : barcode.Trim(),
                CategoryId = categoryId,
                PiecesPerCarton = piecesPerCarton,
                BuyingPrice = buyingPrice,
                PricePerUnit = retailPrice,
                PricePerCarton = wholesalePrice,
                StockActuel = 0,
                StockMinimum = stockMinimum >= 0 ? stockMinimum : 10,
                IsActive = isActive,
                CreatedAt = DateTime.UtcNow,
                UpdatedAt = DateTime.UtcNow
            };

            var opts = new QueryOptions { Returning = QueryOptions.ReturnType.Minimal };
            var response = await _supabase.From<Product>().Insert(product, opts);
            if (!(response.ResponseMessage?.IsSuccessStatusCode ?? false))
            {
                throw new Exception("L'insertion du produit a échoué (droits ou validation).");
            }
            InvalidateProductCache();
            return product;
        }

        public async Task<ProductsWorkspaceResult> GetProductsWorkspaceAsync(
            string statusFilter = "Produits actifs",
            int? categoryId = null,
            string brand = "Tous",
            string stockFilter = "Tous",
            string? search = null,
            string searchColumn = "Tous",
            int page = 1,
            int pageSize = 25,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_status", string.IsNullOrWhiteSpace(statusFilter) ? "Produits actifs" : statusFilter },
                { "p_category_id", categoryId },
                { "p_brand", string.IsNullOrWhiteSpace(brand) ? "Tous" : brand },
                { "p_stock_filter", string.IsNullOrWhiteSpace(stockFilter) ? "Tous" : stockFilter },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_search_column", string.IsNullOrWhiteSpace(searchColumn) ? "Tous" : searchColumn },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 10000) }
            };

            var response = await _supabase.Rpc("get_products_workspace", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new ProductsWorkspaceResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["summary"] is JObject sumTok)
            {
                result.Summary = new ProductsWorkspaceSummaryDto
                {
                    TotalProducts = sumTok.Value<int?>("total_products") ?? 0,
                    ActiveCount = sumTok.Value<int?>("active_count") ?? 0,
                    InactiveCount = sumTok.Value<int?>("inactive_count") ?? 0,
                    InStockCount = sumTok.Value<int?>("in_stock_count") ?? 0,
                    NormalStockCount = sumTok.Value<int?>("normal_stock_count") ?? 0,
                    LowStockCount = sumTok.Value<int?>("low_stock_count") ?? 0,
                    OutOrNegativeCount = sumTok.Value<int?>("out_or_negative_count") ?? 0,
                    NegativeStockCount = sumTok.Value<int?>("negative_stock_count") ?? 0,
                    FifoStockValue = sumTok.Value<decimal?>("fifo_stock_value") ?? 0m,
                    TotalUnitsInStock = sumTok.Value<int?>("total_units_in_stock") ?? 0
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;
            result.FilteredFifoValue = root.Value<decimal?>("filtered_fifo_value") ?? 0m;

            if (root["categories"] is JArray catArr)
            {
                foreach (var cTok in catArr.OfType<JObject>())
                {
                    result.Categories.Add(new Category
                    {
                        Id = cTok.Value<int?>("id") ?? 0,
                        Name = cTok.Value<string?>("name") ?? string.Empty,
                        Slug = cTok.Value<string?>("slug") ?? string.Empty,
                        ImageUrl = cTok.Value<string?>("image_url")
                    });
                }
            }

            if (root["brands"] is JArray brandArr)
            {
                foreach (var bTok in brandArr)
                {
                    var val = bTok.ToString().Trim();
                    if (!string.IsNullOrWhiteSpace(val))
                        result.Brands.Add(val);
                }
            }

            if (root["items"] is JArray itemsArr)
            {
                foreach (var row in itemsArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var pid))
                        continue;

                    var p = new Product
                    {
                        Id = pid,
                        Name = row.Value<string?>("name") ?? string.Empty,
                        PiecesPerCarton = row.Value<int?>("pieces_per_carton"),
                        PricePerUnit = row.Value<decimal?>("price_per_unit"),
                        PricePerCarton = row.Value<decimal?>("price_per_carton"),
                        CategoryId = row.Value<int?>("category_id"),
                        ImageUrl = row.Value<string?>("image_url"),
                        Reference = row.Value<string?>("reference"),
                        Brand = row.Value<string?>("brand"),
                        Barcode = row.Value<string?>("barcode"),
                        CreatedAt = row.Value<DateTime?>("created_at"),
                        BuyingPrice = row.Value<decimal?>("buying_price"),
                        StockActuel = row.Value<int?>("stock_actuel") ?? 0,
                        UpdatedAt = row.Value<DateTime?>("updated_at"),
                        StockMinimum = row.Value<int?>("stock_minimum") ?? 10,
                        IsActive = row.Value<bool?>("is_active") ?? true,
                        CategoryName = row.Value<string?>("category_name") ?? "-",
                        FifoQty = row.Value<decimal?>("fifo_qty") ?? 0m,
                        FifoValue = row.Value<decimal?>("fifo_value") ?? 0m,
                        FifoAvgCost = row.Value<decimal?>("fifo_avg_cost") ?? 0m,
                        TxItemsCount = row.Value<int?>("tx_items_count") ?? 0
                    };

                    ApplyComputedUiFields(p);
                    result.Items.Add(p);
                }
            }

            return result;
        }

        public static void ApplyComputedUiFields(Product p)
        {
            if (p.BuyingPrice.HasValue && p.PricePerUnit.HasValue)
            {
                p.RetailMarginValue = Math.Round(p.PricePerUnit.Value - p.BuyingPrice.Value, 2);
                p.RetailMarginPercent = p.BuyingPrice.Value > 0
                    ? Math.Round((p.RetailMarginValue.Value / p.BuyingPrice.Value) * 100m, 1)
                    : null;
            }
            else
            {
                p.RetailMarginValue = null;
                p.RetailMarginPercent = null;
            }

            if (p.BuyingPrice.HasValue && p.PricePerCarton.HasValue)
            {
                p.WholesaleMarginValue = Math.Round(p.PricePerCarton.Value - p.BuyingPrice.Value, 2);
                p.WholesaleMarginPercent = p.BuyingPrice.Value > 0
                    ? Math.Round((p.WholesaleMarginValue.Value / p.BuyingPrice.Value) * 100m, 1)
                    : null;
            }
            else
            {
                p.WholesaleMarginValue = null;
                p.WholesaleMarginPercent = null;
            }

            int currentStock = p.StockActuel ?? 0;
            int minStock = p.StockMinimum ?? 10;

            if (currentStock < 0)
            {
                p.StockStatusColor = "#DC2626";
                p.StockStatusText = "Stock négatif";
            }
            else if (currentStock == 0)
            {
                p.StockStatusColor = "#EF4444";
                p.StockStatusText = "Rupture de stock";
            }
            else if (currentStock <= minStock)
            {
                p.StockStatusColor = "#D97706";
                p.StockStatusText = "Stock faible";
            }
            else
            {
                p.StockStatusColor = "#059669";
                p.StockStatusText = "En stock";
            }

            if (p.IsActive ?? true)
            {
                p.IsActiveStatusIcon = "●";
                p.IsActiveStatusText = "Actif";
                p.IsActiveStatusColor = "#059669";
            }
            else
            {
                p.IsActiveStatusIcon = "●";
                p.IsActiveStatusText = "Inactif";
                p.IsActiveStatusColor = "#64748B";
            }

            p.WholesaleCartonTotalPrice =
                (p.PricePerCarton.HasValue && p.PiecesPerCarton.HasValue && p.PiecesPerCarton.Value > 0)
                    ? Math.Round(p.PricePerCarton.Value * p.PiecesPerCarton.Value, 2)
                    : null;
        }

        public async Task<List<Category>> GetCategoriesAsync()
        {
            var resp = await _supabase.From<Category>().Get();
            return resp.Models.OrderBy(c => c.Name).ToList();
        }

        public async Task<Category> CreateCategoryAsync(string name)
        {
            var clean = (name ?? string.Empty).Trim();
            if (string.IsNullOrWhiteSpace(clean))
                throw new ArgumentException("Le nom de la catégorie est requis.");

            var existing = await GetCategoriesAsync();
            var match = existing.FirstOrDefault(c =>
                string.Equals(c.Name?.Trim(), clean, StringComparison.OrdinalIgnoreCase));
            if (match != null) return match;

            string slug = BuildSlug(clean);
            if (existing.Any(c => string.Equals(c.Slug, slug, StringComparison.OrdinalIgnoreCase)))
                slug = $"{slug}-{DateTimeOffset.UtcNow.ToUnixTimeSeconds() % 10000}";

            var cat = new Category
            {
                Name = clean.ToUpperInvariant(),
                Slug = slug,
                CreatedAt = DateTime.UtcNow
            };

            var resp = await _supabase.From<Category>().Insert(cat);
            if (resp.Models == null || resp.Models.Count == 0)
                throw new Exception("Impossible de créer la catégorie (permissions insuffisantes).");

            InvalidateProductCache();
            return resp.Models[0];
        }

        public async Task<(bool Success, string Action, string Message)> SafeDeleteOrArchiveProductAsync(Guid productId, bool hardDelete)
        {
            try
            {
                var response = await _supabase.Rpc("safe_delete_or_archive_product", new Dictionary<string, object>
                {
                    { "p_product_id", productId.ToString() },
                    { "p_hard_delete", hardDelete }
                });

                InvalidateProductCache();
                if (response != null && !string.IsNullOrWhiteSpace(response.Content))
                {
                    var obj = JObject.Parse(response.Content);
                    string action = obj.Value<string?>("action") ?? (hardDelete ? "deleted" : "archived");
                    return (true, action, action == "deleted"
                        ? "Produit supprimé définitivement."
                        : "Produit archivé avec succès.");
                }

                return (true, hardDelete ? "deleted" : "archived", "Opération effectuée.");
            }
            catch (Exception ex)
            {
                return (false, "error", ex.Message);
            }
        }

        public async Task<(bool Success, string Message)> ReactivateProductAsync(Guid productId)
        {
            try
            {
                await _supabase.Rpc("reactivate_product", new Dictionary<string, object>
                {
                    { "p_product_id", productId.ToString() }
                });
                InvalidateProductCache();
                return (true, "Produit réactivé avec succès.");
            }
            catch (Exception ex)
            {
                return (false, ex.Message);
            }
        }

        public async Task<(bool Success, string Message, int CreatedCount, int UpdatedCount, int SkippedCount, List<string> Errors)> ImportProductsFromRowsAsync(
            List<List<string>> rows,
            CancellationToken cancellationToken = default)
        {
            if (rows == null || rows.Count < 2)
                return (false, "Le fichier ne contient aucune ligne de données.", 0, 0, 0, new List<string>());

            var headers = rows[0].Select(NormalizeHeader).ToList();
            int idxName = FindColumn(headers, "nom", "nom du produit", "designation", "désignation", "produit", "name");
            if (idxName < 0)
                return (false, "Colonne obligatoire 'Nom' ou 'Nom du produit' introuvable dans l'en-tête.", 0, 0, 0, new List<string>());

            int idxRef = FindColumn(headers, "reference", "référence", "ref", "réf.");
            int idxBarcode = FindColumn(headers, "code-barres", "code barres", "barcode", "ean", "cb");
            int idxBrand = FindColumn(headers, "marque", "brand");
            int idxCategory = FindColumn(headers, "categorie", "catégorie", "category");
            int idxPieces = FindColumn(headers, "pieces / carton", "pièces / carton", "pieces", "colisage", "pieces_per_carton");
            int idxBuying = FindColumn(headers, "prix d'achat", "prix achat", "cout", "buying_price", "achat");
            int idxRetail = FindColumn(headers, "prix de detail", "prix détail", "prix detail", "detail", "price_per_unit");
            int idxWholesale = FindColumn(headers, "prix de gros", "prix gros", "gros", "price_per_carton");
            int idxMinStock = FindColumn(headers, "stock minimum", "stock min", "stock_minimum");
            int idxStatus = FindColumn(headers, "statut", "actif", "is_active", "status");

            var existingDelta = await GetCatalogDeltaAsync(null, includeInactive: true, cancellationToken);
            var existingProducts = existingDelta.Items;
            var existingCats = await GetCategoriesAsync();

            var byBarcode = existingProducts
                .Where(p => !string.IsNullOrWhiteSpace(p.Barcode))
                .GroupBy(p => p.Barcode!.Trim(), StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

            var byRef = existingProducts
                .Where(p => !string.IsNullOrWhiteSpace(p.Reference))
                .GroupBy(p => p.Reference!.Trim(), StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

            var byName = existingProducts
                .Where(p => !string.IsNullOrWhiteSpace(p.Name))
                .GroupBy(p => p.Name!.Trim(), StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

            var catByName = existingCats
                .Where(c => !string.IsNullOrWhiteSpace(c.Name))
                .GroupBy(c => c.Name!.Trim(), StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);

            int created = 0, updated = 0, skipped = 0;
            var errors = new List<string>();

            for (int r = 1; r < rows.Count; r++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var cols = rows[r];
                string GetCol(int idx) => (idx >= 0 && idx < cols.Count) ? (cols[idx] ?? string.Empty).Trim() : string.Empty;

                string name = GetCol(idxName);
                if (string.IsNullOrWhiteSpace(name))
                {
                    skipped++;
                    continue;
                }

                try
                {
                    string reference = GetCol(idxRef);
                    string barcode = GetCol(idxBarcode);
                    string brand = GetCol(idxBrand);
                    string catName = GetCol(idxCategory);

                    int? categoryId = null;
                    if (!string.IsNullOrWhiteSpace(catName) && catName != "-" && !catName.Equals("Sans catégorie", StringComparison.OrdinalIgnoreCase))
                    {
                        if (catByName.TryGetValue(catName, out var foundCat))
                        {
                            categoryId = foundCat.Id;
                        }
                        else
                        {
                            var newCat = await CreateCategoryAsync(catName);
                            catByName[newCat.Name] = newCat;
                            categoryId = newCat.Id;
                        }
                    }

                    int pieces = TryParseInt(GetCol(idxPieces), 1);
                    if (pieces <= 0) pieces = 1;
                    decimal buying = Math.Max(0m, TryParseDecimal(GetCol(idxBuying), 0m));
                    decimal retail = Math.Max(0m, TryParseDecimal(GetCol(idxRetail), 0m));
                    decimal wholesale = Math.Max(0m, TryParseDecimal(GetCol(idxWholesale), 0m));
                    int minStock = Math.Max(0, TryParseInt(GetCol(idxMinStock), 10));
                    bool isActive = ParseIsActive(GetCol(idxStatus));

                    Product? match = null;
                    if (!string.IsNullOrWhiteSpace(barcode) && byBarcode.TryGetValue(barcode, out var bMatch))
                        match = bMatch;
                    else if (!string.IsNullOrWhiteSpace(reference) && byRef.TryGetValue(reference, out var rMatch))
                        match = rMatch;
                    else if (byName.TryGetValue(name, out var nMatch))
                        match = nMatch;

                    if (match != null)
                    {
                        var upd = await UpdateProductMetadataAsync(
                            match.Id,
                            name,
                            string.IsNullOrWhiteSpace(reference) ? match.Reference : reference,
                            string.IsNullOrWhiteSpace(brand) ? match.Brand : brand,
                            string.IsNullOrWhiteSpace(barcode) ? match.Barcode : barcode,
                            categoryId ?? match.CategoryId,
                            idxPieces >= 0 ? pieces : (match.PiecesPerCarton ?? 1),
                            idxBuying >= 0 ? buying : (match.BuyingPrice ?? 0m),
                            idxRetail >= 0 ? retail : (match.PricePerUnit ?? 0m),
                            idxWholesale >= 0 ? wholesale : (match.PricePerCarton ?? 0m),
                            idxMinStock >= 0 ? minStock : (match.StockMinimum ?? 10),
                            idxStatus >= 0 ? isActive : (match.IsActive ?? true));

                        if (upd.Success) updated++;
                        else
                        {
                            skipped++;
                            errors.Add($"Ligne {r + 1} ({name}) : {upd.Message}");
                        }
                    }
                    else
                    {
                        var inserted = await QuickAddProductAsync(
                            name, reference, brand, pieces, buying, retail, wholesale,
                            barcode, categoryId, minStock, isActive);
                        created++;
                        if (!string.IsNullOrWhiteSpace(inserted.Barcode)) byBarcode[inserted.Barcode] = inserted;
                        if (!string.IsNullOrWhiteSpace(inserted.Reference)) byRef[inserted.Reference] = inserted;
                        byName[inserted.Name] = inserted;
                    }
                }
                catch (Exception ex)
                {
                    skipped++;
                    errors.Add($"Ligne {r + 1} ({name}) : {ex.Message}");
                }
            }

            if (created > 0 || updated > 0)
                InvalidateProductCache();
            return (true, $"Import terminé : {created} créé(s), {updated} mis à jour, {skipped} ignoré(s).", created, updated, skipped, errors);
        }

        private static string NormalizeHeader(string h)
        {
            if (string.IsNullOrWhiteSpace(h)) return string.Empty;
            var formD = h.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder(formD.Length);
            foreach (char c in formD)
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark)
                    sb.Append(c);
            }
            return sb.ToString().Normalize(NormalizationForm.FormC);
        }

        private static int FindColumn(List<string> headers, params string[] candidates)
        {
            var normalizedCandidates = candidates.Select(NormalizeHeader).ToArray();
            for (int i = 0; i < headers.Count; i++)
            {
                if (normalizedCandidates.Any(c => headers[i] == c || headers[i].Contains(c)))
                    return i;
            }
            return -1;
        }

        private static int TryParseInt(string raw, int fallback)
        {
            if (string.IsNullOrWhiteSpace(raw)) return fallback;
            var cleaned = Regex.Replace(raw, @"[^\d\-]", "");
            return int.TryParse(cleaned, out int val) ? val : fallback;
        }

        private static decimal TryParseDecimal(string raw, decimal fallback)
        {
            if (string.IsNullOrWhiteSpace(raw)) return fallback;
            var cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                             .Replace(" ", "")
                             .Replace("\u00A0", "")
                             .Replace(",", ".")
                             .Trim();
            return decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out decimal val)
                ? Math.Round(val, 2)
                : fallback;
        }

        private static bool ParseIsActive(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return true;
            var v = raw.Trim().ToLowerInvariant();
            return v is not ("inactif" or "inactive" or "false" or "0" or "non" or "no");
        }

        private static string BuildSlug(string input)
        {
            var normalized = input.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder();
            foreach (char c in normalized)
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark)
                    sb.Append(c);
            }
            var slug = Regex.Replace(sb.ToString().Normalize(NormalizationForm.FormC), @"[^a-z0-9]+", "-").Trim('-');
            return string.IsNullOrWhiteSpace(slug) ? $"cat-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}" : slug;
        }

        public async Task<ProductStockCardResult> GetProductStockCardAsync(
            Guid productId,
            DateTime? startDate = null,
            DateTime? endDate = null,
            string movementType = "Tous",
            string? search = null,
            bool includeCancelled = false,
            int page = 1,
            int pageSize = 200,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_product_id", productId },
                { "p_start_date", startDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) },
                { "p_end_date", endDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) },
                { "p_movement_type", string.IsNullOrWhiteSpace(movementType) ? "Tous" : movementType },
                { "p_search", string.IsNullOrWhiteSpace(search) ? null : search.Trim() },
                { "p_include_cancelled", includeCancelled },
                { "p_page", Math.Max(page, 1) },
                { "p_page_size", Math.Clamp(pageSize, 1, 5000) }
            };

            var response = await _supabase.Rpc("get_product_stock_card", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            var result = new ProductStockCardResult();
            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return result;

            var root = JObject.Parse(response.Content);

            if (root["product"] is JObject pTok && Guid.TryParse(pTok.Value<string?>("id"), out var parsedPid))
            {
                result.Product = new ProductStockCardProductDto
                {
                    Id = parsedPid,
                    Name = pTok.Value<string?>("name") ?? string.Empty,
                    Reference = pTok.Value<string?>("reference"),
                    Barcode = pTok.Value<string?>("barcode"),
                    Brand = pTok.Value<string?>("brand"),
                    CategoryId = pTok.Value<int?>("category_id"),
                    CategoryName = pTok.Value<string?>("category_name") ?? "-",
                    PiecesPerCarton = pTok.Value<int?>("pieces_per_carton") ?? 1,
                    BuyingPrice = pTok.Value<decimal?>("buying_price") ?? 0m,
                    PricePerUnit = pTok.Value<decimal?>("price_per_unit") ?? 0m,
                    PricePerCarton = pTok.Value<decimal?>("price_per_carton") ?? 0m,
                    StockActuel = pTok.Value<int?>("stock_actuel") ?? 0,
                    StockMinimum = pTok.Value<int?>("stock_minimum") ?? 10,
                    IsActive = pTok.Value<bool?>("is_active") ?? true
                };
            }

            if (root["summary"] is JObject sTok)
            {
                result.Summary = new ProductStockCardSummaryDto
                {
                    OpeningQty = sTok.Value<decimal?>("opening_qty") ?? 0m,
                    ClosingQty = sTok.Value<decimal?>("closing_qty") ?? 0m,
                    UntrackedInitialDiff = sTok.Value<decimal?>("untracked_initial_diff") ?? 0m,
                    TotalInQty = sTok.Value<decimal?>("total_in_qty") ?? 0m,
                    InOpsCount = sTok.Value<int?>("in_ops_count") ?? 0,
                    TotalOutQty = sTok.Value<decimal?>("total_out_qty") ?? 0m,
                    OutOpsCount = sTok.Value<int?>("out_ops_count") ?? 0,
                    NetVariationQty = sTok.Value<decimal?>("net_variation_qty") ?? 0m,
                    CancelledCount = sTok.Value<int?>("cancelled_count") ?? 0,
                    SalesRevenueTotal = sTok.Value<decimal?>("sales_revenue_total") ?? 0m,
                    SalesFifoCostTotal = sTok.Value<decimal?>("sales_fifo_cost_total") ?? 0m,
                    SalesMarginTotal = sTok.Value<decimal?>("sales_margin_total") ?? 0m,
                    FifoQty = sTok.Value<decimal?>("fifo_qty") ?? 0m,
                    FifoValue = sTok.Value<decimal?>("fifo_value") ?? 0m,
                    FifoAvgCost = sTok.Value<decimal?>("fifo_avg_cost") ?? 0m,
                    DeficitQty = sTok.Value<decimal?>("deficit_qty") ?? 0m,
                    ReservedOrdersQty = sTok.Value<decimal?>("reserved_orders_qty") ?? 0m,
                    PendingPreOrdersQty = sTok.Value<decimal?>("pending_preorders_qty") ?? 0m,
                    IncomingPurchaseOrdersQty = sTok.Value<decimal?>("incoming_purchase_orders_qty") ?? 0m,
                    TotalReservedQty = sTok.Value<decimal?>("total_reserved_qty") ?? 0m
                };
            }

            result.TotalCount = root.Value<int?>("total_count") ?? 0;

            if (root["movements"] is JArray mArr)
            {
                foreach (var m in mArr.OfType<JObject>())
                {
                    result.Movements.Add(new ProductStockMovementDto
                    {
                        ItemId = Guid.TryParse(m.Value<string?>("item_id"), out var iid) ? iid : Guid.Empty,
                        TxId = Guid.TryParse(m.Value<string?>("tx_id"), out var tid) ? tid : Guid.Empty,
                        CreatedAt = m.Value<DateTime?>("created_at") ?? DateTime.UtcNow,
                        IsCancelled = m.Value<bool?>("is_cancelled") ?? false,
                        Category = m.Value<string?>("category") ?? string.Empty,
                        Source = m.Value<string?>("source") ?? string.Empty,
                        DocRef = m.Value<string?>("doc_ref") ?? string.Empty,
                        MovementType = m.Value<string?>("movement_type") ?? string.Empty,
                        Direction = m.Value<string?>("direction") ?? "OUT",
                        PartyName = m.Value<string?>("party_name") ?? "-",
                        OperatorName = m.Value<string?>("operator_name") ?? "-",
                        RawQty = m.Value<decimal?>("raw_qty") ?? 0m,
                        SignedQty = m.Value<decimal?>("signed_qty") ?? 0m,
                        ActiveDeltaQty = m.Value<decimal?>("active_delta_qty") ?? 0m,
                        UnitPrice = m.Value<decimal?>("unit_price") ?? 0m,
                        DiscountPercent = m.Value<decimal?>("discount_percent") ?? 0m,
                        LineTotal = m.Value<decimal?>("line_total") ?? 0m,
                        FifoCost = m.Value<decimal?>("fifo_cost") ?? 0m,
                        MarginAmount = m["margin_amount"]?.Type == JTokenType.Null ? null : m.Value<decimal?>("margin_amount"),
                        RunningBalance = m.Value<decimal?>("running_balance") ?? 0m,
                        PaymentMethod = m.Value<string?>("payment_method"),
                        Notes = m.Value<string?>("notes"),
                        CancellationReason = m.Value<string?>("cancellation_reason")
                    });
                }
            }

            if (root["fifo_batches"] is JArray bArr)
            {
                foreach (var b in bArr.OfType<JObject>())
                {
                    result.FifoBatches.Add(new ProductFifoBatchDto
                    {
                        BatchId = Guid.TryParse(b.Value<string?>("batch_id"), out var bid) ? bid : Guid.Empty,
                        BatchTimestamp = b.Value<DateTime?>("batch_timestamp") ?? DateTime.UtcNow,
                        SourceTxId = Guid.TryParse(b.Value<string?>("source_tx_id"), out var stid) ? stid : null,
                        SourceRef = b.Value<string?>("source_ref") ?? string.Empty,
                        SourceType = b.Value<string?>("source_type") ?? string.Empty,
                        PartyName = b.Value<string?>("party_name") ?? "-",
                        OriginalQuantity = b.Value<decimal?>("original_quantity") ?? 0m,
                        RemainingQuantity = b.Value<decimal?>("remaining_quantity") ?? 0m,
                        ConsumedQuantity = b.Value<decimal?>("consumed_quantity") ?? 0m,
                        UnitCost = b.Value<decimal?>("unit_cost") ?? 0m,
                        RemainingValue = b.Value<decimal?>("remaining_value") ?? 0m,
                        IsDeficit = b.Value<bool?>("is_deficit") ?? false,
                        IsDepleted = b.Value<bool?>("is_depleted") ?? false
                    });
                }
            }

            return result;
        }

        public async Task<CatalogDeltaResult> GetCatalogDeltaAsync(
            DateTime? sinceUtc = null,
            bool includeInactive = false,
            CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var parameters = new Dictionary<string, object?>
            {
                { "p_since", sinceUtc?.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture) },
                { "p_include_inactive", includeInactive }
            };

            var response = await _supabase.Rpc("get_products_catalog_delta", parameters);
            cancellationToken.ThrowIfCancellationRequested();

            if (response == null || string.IsNullOrWhiteSpace(response.Content))
                return new CatalogDeltaResult { ServerTimestampUtc = DateTime.UtcNow, CanViewBuyingPrice = false };

            return ParseCatalogDeltaResponse(response.Content, null);
        }

        public static CatalogDeltaResult ParseCatalogDeltaResponse(string jsonContent, IReadOnlyDictionary<int, string>? categoryNames)
        {
            var result = new CatalogDeltaResult
            {
                ServerTimestampUtc = DateTime.UtcNow,
                CanViewBuyingPrice = false
            };

            if (string.IsNullOrWhiteSpace(jsonContent))
                return result;

            var root = JObject.Parse(jsonContent);
            result.ServerTimestampUtc = root.Value<DateTime?>("server_ts")?.ToUniversalTime() ?? DateTime.UtcNow;
            result.CanViewBuyingPrice = root.Value<bool?>("can_view_buying_price") ?? false;

            if (root["items"] is JArray itemsArr)
            {
                foreach (var row in itemsArr.OfType<JObject>())
                {
                    if (!Guid.TryParse(row.Value<string?>("id"), out var pid))
                        continue;

                    int? catId = row.Value<int?>("category_id");
                    decimal? buyingPrice = result.CanViewBuyingPrice
                        ? row.Value<decimal?>("buying_price")
                        : null;

                    var product = new Product
                    {
                        Id = pid,
                        Name = row.Value<string?>("name") ?? string.Empty,
                        Reference = row.Value<string?>("reference"),
                        Barcode = row.Value<string?>("barcode"),
                        Brand = row.Value<string?>("brand"),
                        CategoryId = catId,
                        CategoryName = (catId.HasValue && categoryNames != null && categoryNames.TryGetValue(catId.Value, out var cname))
                            ? cname
                            : "-",
                        ImageUrl = row.Value<string?>("image_url"),
                        PiecesPerCarton = row.Value<int?>("pieces_per_carton") ?? 1,
                        BuyingPrice = buyingPrice,
                        PricePerUnit = row.Value<decimal?>("price_per_unit") ?? 0m,
                        PricePerCarton = row.Value<decimal?>("price_per_carton") ?? 0m,
                        StockActuel = row.Value<int?>("stock_actuel") ?? 0,
                        StockMinimum = row.Value<int?>("stock_minimum") ?? 10,
                        IsActive = row.Value<bool?>("is_active") ?? true,
                        CreatedAt = row.Value<DateTime?>("created_at"),
                        UpdatedAt = row.Value<DateTime?>("updated_at")
                    };

                    ApplyComputedUiFields(product);
                    result.Items.Add(product);
                }
            }

            return result;
        }
    }
}
