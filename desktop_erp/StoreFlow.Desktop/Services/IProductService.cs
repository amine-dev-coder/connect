using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public sealed class ProductsWorkspaceSummaryDto
    {
        public int TotalProducts { get; set; }
        public int ActiveCount { get; set; }
        public int InactiveCount { get; set; }
        public int InStockCount { get; set; }
        public int NormalStockCount { get; set; }
        public int LowStockCount { get; set; }
        public int OutOrNegativeCount { get; set; }
        public int NegativeStockCount { get; set; }
        public decimal FifoStockValue { get; set; }
        public int TotalUnitsInStock { get; set; }
    }

    public sealed class ProductsWorkspaceResult
    {
        public ProductsWorkspaceSummaryDto Summary { get; set; } = new();
        public int TotalCount { get; set; }
        public decimal FilteredFifoValue { get; set; }
        public List<Product> Items { get; set; } = new();
        public List<Category> Categories { get; set; } = new();
        public List<string> Brands { get; set; } = new();
    }

    public interface IProductService
    {
        Task<Product?> GetProductByIdAsync(string id);
        Task<bool> UpdateProductAsync(Product product);
        Task<(bool Success, string Message)> UpdateProductMetadataAsync(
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
            bool isActive);
        Task<Product> QuickAddProductAsync(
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
            bool isActive = true);
        Task<bool> ProductExistsAsync(string name, Guid? excludeProductId = null);

        Task<ProductsWorkspaceResult> GetProductsWorkspaceAsync(
            string statusFilter = "Produits actifs",
            int? categoryId = null,
            string brand = "Tous",
            string stockFilter = "Tous",
            string? search = null,
            string searchColumn = "Tous",
            int page = 1,
            int pageSize = 25,
            CancellationToken cancellationToken = default);

        Task<List<Category>> GetCategoriesAsync();
        Task<Category> CreateCategoryAsync(string name);
        Task<(bool Success, string Action, string Message)> SafeDeleteOrArchiveProductAsync(Guid productId, bool hardDelete);
        Task<(bool Success, string Message)> ReactivateProductAsync(Guid productId);
        Task<(bool Success, string Message, int CreatedCount, int UpdatedCount, int SkippedCount, List<string> Errors)> ImportProductsFromRowsAsync(
            List<List<string>> rows,
            CancellationToken cancellationToken = default);

        Task<ProductStockCardResult> GetProductStockCardAsync(
            Guid productId,
            DateTime? startDate = null,
            DateTime? endDate = null,
            string movementType = "Tous",
            string? search = null,
            bool includeCancelled = false,
            int page = 1,
            int pageSize = 200,
            CancellationToken cancellationToken = default);

        Task<CatalogDeltaResult> GetCatalogDeltaAsync(
            DateTime? sinceUtc = null,
            bool includeInactive = false,
            CancellationToken cancellationToken = default);
    }
}
