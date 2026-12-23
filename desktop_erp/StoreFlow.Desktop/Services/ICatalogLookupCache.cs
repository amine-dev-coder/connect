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

        bool TryGetCachedPosBootstrap(
            out DateTime? serverTsUtc,
            out List<Profile> customers,
            out List<Product> products,
            out List<ExpenseRegisterOptionDto> openRegisters);
        (List<Profile> Customers, List<Product> Products, List<ExpenseRegisterOptionDto> OpenRegisters) ApplyPosBootstrapDelta(
            PosBootstrapResult delta,
            List<Profile>? fallbackCustomers = null,
            List<Product>? fallbackProducts = null,
            List<ExpenseRegisterOptionDto>? fallbackRegisters = null);

        bool TryGetCachedPurchaseBootstrap(
            out DateTime? serverTsUtc,
            out List<Profile> suppliers,
            out List<Product> products,
            out List<ExpenseRegisterOptionDto> openRegisters);
        (List<Profile> Suppliers, List<Product> Products, List<ExpenseRegisterOptionDto> OpenRegisters) ApplyPurchaseBootstrapDelta(
            PurchaseBootstrapResult delta,
            List<Profile>? fallbackSuppliers = null,
            List<Product>? fallbackProducts = null,
            List<ExpenseRegisterOptionDto>? fallbackRegisters = null);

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
