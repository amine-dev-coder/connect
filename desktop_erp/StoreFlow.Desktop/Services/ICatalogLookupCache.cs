using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICatalogLookupCache
    {
        bool HasParties(string role);
        bool HasProducts { get; }

        void SeedParties(string role, IEnumerable<Profile> parties);
        void SeedProducts(IEnumerable<Product> products);

        Task<List<Profile>> GetPartiesAsync(string role, bool deltaRefresh = true, CancellationToken cancellationToken = default);
        Task<List<Product>> GetProductsAsync(bool deltaRefresh = true, CancellationToken cancellationToken = default);
        Task<List<ExpenseRegisterOptionDto>> GetOpenRegistersAsync(CancellationToken cancellationToken = default);

        void UpsertParty(Profile party);
        void UpsertProduct(Product product);

        void ApplySalePatch(Guid customerId, decimal customerNewDebt, IEnumerable<(Guid ProductId, int SoldQty)> lines);
        void ApplyPurchasePatch(
            Guid supplierId,
            decimal supplierNewDebt,
            IEnumerable<(Guid ProductId, int BoughtQty, decimal NetUnitCost, bool UpdateSellingPrices, decimal RetailPrice, decimal WholesalePrice)> lines);

        void InvalidateParties(string? role = null);
        void InvalidateProducts();
        void MaskBuyingPrice();
        void Clear();
    }
}
