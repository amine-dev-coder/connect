using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Postgrest;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    /// <summary>
    /// Session-scoped singleton lookup cache with incremental `updated_at` delta sync
    /// so POS, Purchases, Proformas, Purchase Orders, and Credit Notes do not re-download
    /// full customer/supplier/product catalogs on every navigation or save.
    /// </summary>
    public class CatalogLookupCache : ICatalogLookupCache
    {
        private const string PartyColumns =
            "id, name, phone, email, address, wilaya_id, commune_id, total_debt, contact_name, rc, nif, role, updated_at";

        private readonly SupabaseService _supabaseService;
        private readonly ILocationService _locationService;

        private readonly SemaphoreSlim _customerGate = new(1, 1);
        private readonly SemaphoreSlim _supplierGate = new(1, 1);
        private readonly SemaphoreSlim _productGate = new(1, 1);

        private List<Profile>? _customers;
        private DateTime? _lastCustomersSyncUtc;

        private List<Profile>? _suppliers;
        private DateTime? _lastSuppliersSyncUtc;

        private List<Product>? _products;
        private DateTime? _lastProductsSyncUtc;
        private Dictionary<int, string>? _categoryNames;
        private bool? _cachedCanViewBuyingPrice;

        private string? _cacheUserId;

        public CatalogLookupCache(SupabaseService supabaseService, ILocationService locationService)
        {
            _supabaseService = supabaseService;
            _locationService = locationService;
        }

        private void EnsureSameSessionUser()
        {
            var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id;
            if (!string.Equals(_cacheUserId, currentUserId, StringComparison.Ordinal))
            {
                Clear();
                _cacheUserId = currentUserId;
            }
        }

        public bool HasParties(string role)
        {
            EnsureSameSessionUser();
            return string.Equals(role, "supplier", StringComparison.OrdinalIgnoreCase)
                ? _suppliers != null
                : _customers != null;
        }

        public bool HasProducts
        {
            get
            {
                EnsureSameSessionUser();
                return _products != null;
            }
        }

        public void SeedParties(string role, IEnumerable<Profile> parties)
        {
            if (parties == null) return;
            EnsureSameSessionUser();

            var isSupplier = string.Equals(role, "supplier", StringComparison.OrdinalIgnoreCase);
            var gate = isSupplier ? _supplierGate : _customerGate;
            gate.Wait();
            try
            {
                var list = parties
                    .Where(p => p != null && !string.IsNullOrWhiteSpace(p.Id))
                    .Select(CloneParty)
                    .ToList();

                var syncAnchor = MaxUpdatedAtOrDefault(list.Select(p => p.UpdatedAt), DateTime.UtcNow.AddSeconds(-5));
                if (isSupplier)
                {
                    _suppliers = list;
                    _lastSuppliersSyncUtc = syncAnchor;
                }
                else
                {
                    _customers = list;
                    _lastCustomersSyncUtc = syncAnchor;
                }
            }
            finally
            {
                gate.Release();
            }
        }

        public void SeedProducts(IEnumerable<Product> products)
        {
            if (products == null) return;
            EnsureSameSessionUser();

            _productGate.Wait();
            try
            {
                bool canViewBuying = _supabaseService.IsAdmin ||
                    _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);
                _cachedCanViewBuyingPrice = canViewBuying;

                var list = new List<Product>();
                foreach (var p in products.Where(x => x != null && x.Id != Guid.Empty))
                {
                    var copy = CloneProduct(p);
                    if (!canViewBuying)
                    {
                        copy.BuyingPrice = null;
                        copy.FifoAvgCost = 0m;
                    }
                    ProductService.ApplyComputedUiFields(copy);
                    list.Add(copy);
                }
                _products = list;
                _lastProductsSyncUtc = MaxUpdatedAtOrDefault(list.Select(p => p.UpdatedAt), DateTime.UtcNow.AddSeconds(-5));
            }
            finally
            {
                _productGate.Release();
            }
        }

        public async Task<List<Profile>> GetPartiesAsync(string role, bool deltaRefresh = true, CancellationToken cancellationToken = default)
        {
            EnsureSameSessionUser();
            bool isSupplier = string.Equals(role, "supplier", StringComparison.OrdinalIgnoreCase);
            var gate = isSupplier ? _supplierGate : _customerGate;

            await gate.WaitAsync(cancellationToken);
            try
            {
                EnsureSameSessionUser();
                await _locationService.InitializeCacheAsync();

                var existing = isSupplier ? _suppliers : _customers;
                var lastSync = isSupplier ? _lastSuppliersSyncUtc : _lastCustomersSyncUtc;

                if (existing == null)
                {
                    var all = await FetchAllPartiesAsync(isSupplier ? "supplier" : "customer", null, cancellationToken);
                    var nowUtc = MaxUpdatedAtOrDefault(all.Select(p => p.UpdatedAt), DateTime.UtcNow.AddSeconds(-2));
                    if (isSupplier)
                    {
                        _suppliers = all;
                        _lastSuppliersSyncUtc = nowUtc;
                    }
                    else
                    {
                        _customers = all;
                        _lastCustomersSyncUtc = nowUtc;
                    }
                    return all.Select(CloneParty).ToList();
                }

                if (deltaRefresh && lastSync.HasValue)
                {
                    var delta = await FetchAllPartiesAsync(isSupplier ? "supplier" : "customer", lastSync.Value, cancellationToken);
                    if (delta.Count > 0)
                    {
                        var map = existing.ToDictionary(p => p.Id, StringComparer.OrdinalIgnoreCase);
                        foreach (var row in delta)
                        {
                            map[row.Id] = row;
                        }
                        var merged = map.Values
                            .OrderBy(p => p.Name ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                            .ToList();

                        if (isSupplier)
                            _suppliers = merged;
                        else
                            _customers = merged;

                        existing = merged;

                        var nextSync = MaxUpdatedAtOrDefault(delta.Select(p => p.UpdatedAt), lastSync.Value);
                        if (isSupplier)
                            _lastSuppliersSyncUtc = nextSync;
                        else
                            _lastCustomersSyncUtc = nextSync;
                    }
                }

                return existing.Select(CloneParty).ToList();
            }
            finally
            {
                gate.Release();
            }
        }

        public async Task<List<Product>> GetProductsAsync(bool deltaRefresh = true, CancellationToken cancellationToken = default)
        {
            EnsureSameSessionUser();
            await _productGate.WaitAsync(cancellationToken);
            try
            {
                EnsureSameSessionUser();
                var catMap = await EnsureCategoriesAsync();
                bool currentPermCanView = _supabaseService.IsAdmin ||
                    _supabaseService.HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice);

                if (_cachedCanViewBuyingPrice.HasValue && _cachedCanViewBuyingPrice.Value != currentPermCanView)
                {
                    if (!currentPermCanView && _products != null)
                    {
                        foreach (var prod in _products)
                        {
                            prod.BuyingPrice = null;
                            prod.FifoAvgCost = 0m;
                            ProductService.ApplyComputedUiFields(prod);
                        }
                        _cachedCanViewBuyingPrice = false;
                    }
                    else
                    {
                        _products = null;
                        _lastProductsSyncUtc = null;
                    }
                }

                if (_products == null)
                {
                    var fullRes = await FetchProductsDeltaAsync(null, catMap, cancellationToken);
                    _products = fullRes.Items.Where(p => p.IsActive ?? true).ToList();
                    _cachedCanViewBuyingPrice = fullRes.CanViewBuyingPrice;
                    _lastProductsSyncUtc = fullRes.ServerTimestampUtc;
                    return _products.Select(CloneProduct).ToList();
                }

                if (deltaRefresh && _lastProductsSyncUtc.HasValue)
                {
                    var deltaRes = await FetchProductsDeltaAsync(_lastProductsSyncUtc.Value, catMap, cancellationToken);
                    _cachedCanViewBuyingPrice = deltaRes.CanViewBuyingPrice;
                    if (!deltaRes.CanViewBuyingPrice)
                    {
                        foreach (var prod in _products)
                        {
                            prod.BuyingPrice = null;
                            prod.FifoAvgCost = 0m;
                            ProductService.ApplyComputedUiFields(prod);
                        }
                    }

                    if (deltaRes.Items.Count > 0)
                    {
                        var map = _products.ToDictionary(p => p.Id);
                        foreach (var row in deltaRes.Items)
                        {
                            if (row.IsActive == false)
                            {
                                map.Remove(row.Id);
                                continue;
                            }

                            if (!deltaRes.CanViewBuyingPrice)
                            {
                                row.BuyingPrice = null;
                                row.FifoAvgCost = 0m;
                            }
                            else if (map.TryGetValue(row.Id, out var old) && old.FifoAvgCost > 0m && row.BuyingPrice == old.BuyingPrice)
                            {
                                row.FifoAvgCost = old.FifoAvgCost;
                            }
                            ProductService.ApplyComputedUiFields(row);
                            map[row.Id] = row;
                        }

                        _products = map.Values
                            .OrderBy(p => p.Name ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                            .ToList();
                    }
                    _lastProductsSyncUtc = deltaRes.ServerTimestampUtc;
                }

                return _products.Select(CloneProduct).ToList();
            }
            finally
            {
                _productGate.Release();
            }
        }

        public async Task<List<ExpenseRegisterOptionDto>> GetOpenRegistersAsync(CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var regResp = await _supabaseService.Client
                .From<CashRegister>()
                .Select("id, type, driver_id, current_balance, is_closed, status, date")
                .Filter("is_closed", Constants.Operator.Equals, "false")
                .Order(x => x.CreatedAt, Constants.Ordering.Descending)
                .Get();

            var openRegs = regResp.Models
                .Where(r => !r.IsClosed && string.Equals(r.Status ?? "open", "open", StringComparison.OrdinalIgnoreCase))
                .ToList();

            if (_supabaseService.IsDriver)
            {
                var myId = _supabaseService.Client.Auth.CurrentUser?.Id;
                openRegs = openRegs.Where(r =>
                    !string.IsNullOrWhiteSpace(myId) &&
                    string.Equals(r.DriverId, myId, StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase)).ToList();
            }

            if (openRegs.Count == 0)
                return new List<ExpenseRegisterOptionDto>();

            var openBalResp = await _supabaseService.Client.From<OpenRegisterBalance>().Get();
            var openBalMap = openBalResp.Models
                .Where(o => !string.IsNullOrWhiteSpace(o.RegisterId))
                .ToDictionary(o => o.RegisterId!, o => o.ExpectedBalance, StringComparer.OrdinalIgnoreCase);

            var driverIds = openRegs
                .Select(r => r.DriverId)
                .Where(id => !string.IsNullOrWhiteSpace(id))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

            var driverNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (driverIds.Count > 0)
            {
                var drvResp = await _supabaseService.Client
                    .From<Profile>()
                    .Select("id, name")
                    .Filter("id", Constants.Operator.In, driverIds)
                    .Get();
                foreach (var d in drvResp.Models)
                {
                    if (!string.IsNullOrWhiteSpace(d.Id))
                        driverNames[d.Id] = d.Name ?? string.Empty;
                }
            }

            return openRegs
                .Select(r =>
                {
                    bool isAdmin = string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase);
                    string driverName = !string.IsNullOrWhiteSpace(r.DriverId) && driverNames.TryGetValue(r.DriverId, out var dn) && !string.IsNullOrWhiteSpace(dn)
                        ? dn.Trim()
                        : (isAdmin ? "Administration" : "Livreur");
                    string shortLabel = isAdmin ? "Caisse Admin" : $"Caisse {driverName}";
                    decimal bal = !string.IsNullOrWhiteSpace(r.Id) && openBalMap.TryGetValue(r.Id, out var ob)
                        ? ob
                        : r.CurrentBalance;

                    return new ExpenseRegisterOptionDto
                    {
                        Id = Guid.TryParse(r.Id, out var gid) ? gid : null,
                        Type = r.Type ?? "driver",
                        DriverId = Guid.TryParse(r.DriverId, out var did) ? did : null,
                        DriverName = driverName,
                        Label = shortLabel,
                        ShortLabel = shortLabel,
                        CurrentBalance = Math.Round(bal, 2),
                        IsClosed = false,
                        Date = r.Date
                    };
                })
                .Where(o => o.Id.HasValue)
                .OrderBy(o => string.Equals(o.Type, "admin", StringComparison.OrdinalIgnoreCase) ? 0 : 1)
                .ThenByDescending(o => o.Date)
                .ToList();
        }

        public void UpsertParty(Profile party)
        {
            if (party == null || string.IsNullOrWhiteSpace(party.Id)) return;
            EnsureSameSessionUser();

            var copy = CloneParty(party);
            bool isSupplier = string.Equals(copy.Role, "supplier", StringComparison.OrdinalIgnoreCase);
            var gate = isSupplier ? _supplierGate : _customerGate;
            gate.Wait();
            try
            {
                var target = isSupplier ? _suppliers : _customers;
                if (target == null) return;

                var idx = target.FindIndex(p => string.Equals(p.Id, copy.Id, StringComparison.OrdinalIgnoreCase));
                if (idx >= 0)
                    target[idx] = copy;
                else
                    target.Insert(0, copy);
            }
            finally
            {
                gate.Release();
            }
        }

        public void UpsertProduct(Product product)
        {
            if (product == null || product.Id == Guid.Empty) return;
            EnsureSameSessionUser();
            _productGate.Wait();
            try
            {
                if (_products == null) return;

                var copy = CloneProduct(product);
                ProductService.ApplyComputedUiFields(copy);
                var idx = _products.FindIndex(p => p.Id == copy.Id);
                if (idx >= 0)
                    _products[idx] = copy;
                else
                    _products.Insert(0, copy);
            }
            finally
            {
                _productGate.Release();
            }
        }

        public void ApplySalePatch(Guid customerId, decimal customerNewDebt, IEnumerable<(Guid ProductId, int SoldQty)> lines)
        {
            EnsureSameSessionUser();
            _customerGate.Wait();
            try
            {
                if (_customers != null)
                {
                    var cust = _customers.FirstOrDefault(c => string.Equals(c.Id, customerId.ToString(), StringComparison.OrdinalIgnoreCase));
                    if (cust != null)
                    {
                        cust.TotalDebt = Math.Round(customerNewDebt, 2);
                    }
                }
            }
            finally
            {
                _customerGate.Release();
            }

            if (lines != null)
            {
                _productGate.Wait();
                try
                {
                    if (_products != null)
                    {
                        foreach (var (prodId, soldQty) in lines)
                        {
                            var prod = _products.FirstOrDefault(p => p.Id == prodId);
                            if (prod != null)
                            {
                                prod.StockActuel = (prod.StockActuel ?? 0) - soldQty;
                                ProductService.ApplyComputedUiFields(prod);
                            }
                        }
                    }
                }
                finally
                {
                    _productGate.Release();
                }
            }
        }

        public void ApplyPurchasePatch(
            Guid supplierId,
            decimal supplierNewDebt,
            IEnumerable<(Guid ProductId, int BoughtQty, decimal NetUnitCost, bool UpdateSellingPrices, decimal RetailPrice, decimal WholesalePrice)> lines)
        {
            EnsureSameSessionUser();
            _supplierGate.Wait();
            try
            {
                if (_suppliers != null)
                {
                    var sup = _suppliers.FirstOrDefault(s => string.Equals(s.Id, supplierId.ToString(), StringComparison.OrdinalIgnoreCase));
                    if (sup != null)
                    {
                        sup.TotalDebt = Math.Round(supplierNewDebt, 2);
                    }
                }
            }
            finally
            {
                _supplierGate.Release();
            }

            if (lines != null)
            {
                _productGate.Wait();
                try
                {
                    if (_products != null)
                    {
                        foreach (var line in lines)
                        {
                            var prod = _products.FirstOrDefault(p => p.Id == line.ProductId);
                            if (prod != null)
                            {
                                prod.StockActuel = (prod.StockActuel ?? 0) + line.BoughtQty;
                                if (line.NetUnitCost > 0m)
                                {
                                    prod.BuyingPrice = Math.Round(line.NetUnitCost, 2);
                                }
                                if (line.UpdateSellingPrices)
                                {
                                    prod.PricePerUnit = Math.Round(line.RetailPrice, 2);
                                    prod.PricePerCarton = Math.Round(line.WholesalePrice, 2);
                                }
                                ProductService.ApplyComputedUiFields(prod);
                            }
                        }
                    }
                }
                finally
                {
                    _productGate.Release();
                }
            }
        }

        public void InvalidateParties(string? role = null)
        {
            if (string.IsNullOrWhiteSpace(role) || string.Equals(role, "customer", StringComparison.OrdinalIgnoreCase))
            {
                _customerGate.Wait();
                try
                {
                    _customers = null;
                    _lastCustomersSyncUtc = null;
                }
                finally { _customerGate.Release(); }
            }
            if (string.IsNullOrWhiteSpace(role) || string.Equals(role, "supplier", StringComparison.OrdinalIgnoreCase))
            {
                _supplierGate.Wait();
                try
                {
                    _suppliers = null;
                    _lastSuppliersSyncUtc = null;
                }
                finally { _supplierGate.Release(); }
            }
        }

        public void InvalidateProducts()
        {
            _productGate.Wait();
            try
            {
                _products = null;
                _lastProductsSyncUtc = null;
                _categoryNames = null;
                _cachedCanViewBuyingPrice = null;
            }
            finally { _productGate.Release(); }
        }

        public void MaskBuyingPrice()
        {
            _productGate.Wait();
            try
            {
                _cachedCanViewBuyingPrice = false;
                if (_products == null) return;
                foreach (var prod in _products)
                {
                    prod.BuyingPrice = null;
                    prod.FifoAvgCost = 0m;
                    ProductService.ApplyComputedUiFields(prod);
                }
            }
            finally { _productGate.Release(); }
        }

        public void Clear()
        {
            _customerGate.Wait();
            try
            {
                _customers = null;
                _lastCustomersSyncUtc = null;
            }
            finally { _customerGate.Release(); }

            _supplierGate.Wait();
            try
            {
                _suppliers = null;
                _lastSuppliersSyncUtc = null;
            }
            finally { _supplierGate.Release(); }

            _productGate.Wait();
            try
            {
                _products = null;
                _lastProductsSyncUtc = null;
                _categoryNames = null;
                _cachedCanViewBuyingPrice = null;
            }
            finally { _productGate.Release(); }

            _cacheUserId = null;
        }

        private async Task<List<Profile>> FetchAllPartiesAsync(string role, DateTime? sinceUtc, CancellationToken ct)
        {
            const int chunkSize = 1000;
            int offset = 0;
            var results = new List<Profile>();
            string? sinceIso = sinceUtc?.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);

            var wilayas = await _locationService.GetWilayasAsync();
            var wilayaMap = wilayas.ToDictionary(w => w.WilayaId, w => w.WilayaNameLatin ?? string.Empty);

            while (true)
            {
                ct.ThrowIfCancellationRequested();
                var query = _supabaseService.Client
                    .From<Profile>()
                    .Select(PartyColumns)
                    .Filter("role", Constants.Operator.Equals, role);

                if (sinceIso != null)
                {
                    query = query.Filter("updated_at", Constants.Operator.GreaterThan, sinceIso);
                }

                var resp = await query
                    .Order(p => p.Name, Constants.Ordering.Ascending)
                    .Range(offset, offset + chunkSize - 1)
                    .Get();

                var batch = resp.Models;
                if (batch == null || batch.Count == 0)
                    break;

                foreach (var p in batch)
                {
                    if (p.WilayaId.HasValue && wilayaMap.TryGetValue(p.WilayaId.Value, out var wn))
                        p.WilayaName = wn;
                    results.Add(p);
                }

                if (batch.Count < chunkSize)
                    break;

                offset += chunkSize;
            }

            return results;
        }

        private async Task<CatalogDeltaResult> FetchProductsDeltaAsync(DateTime? sinceUtc, Dictionary<int, string> catMap, CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            var parameters = new Dictionary<string, object?>
            {
                { "p_since", sinceUtc?.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture) },
                { "p_include_inactive", sinceUtc.HasValue }
            };

            var resp = await _supabaseService.Client.Rpc("get_products_catalog_delta", parameters);
            ct.ThrowIfCancellationRequested();

            if (resp == null || string.IsNullOrWhiteSpace(resp.Content))
                return new CatalogDeltaResult { ServerTimestampUtc = DateTime.UtcNow, CanViewBuyingPrice = false };

            return ProductService.ParseCatalogDeltaResponse(resp.Content, catMap);
        }

        private async Task<Dictionary<int, string>> EnsureCategoriesAsync()
        {
            if (_categoryNames != null) return _categoryNames;
            try
            {
                var resp = await _supabaseService.Client
                    .From<Category>()
                    .Select("id, name")
                    .Get();
                _categoryNames = resp.Models
                    .Where(c => c.Id > 0)
                    .ToDictionary(c => c.Id, c => c.Name ?? "-");
            }
            catch
            {
                _categoryNames = new Dictionary<int, string>();
            }
            return _categoryNames;
        }

        private static DateTime MaxUpdatedAtOrDefault(IEnumerable<DateTime?> timestamps, DateTime fallbackUtc)
        {
            DateTime max = fallbackUtc;
            bool any = false;
            foreach (var ts in timestamps)
            {
                if (!ts.HasValue) continue;
                var utc = ts.Value.Kind == DateTimeKind.Utc ? ts.Value : ts.Value.ToUniversalTime();
                if (!any || utc > max)
                {
                    max = utc;
                    any = true;
                }
            }
            return any ? max : fallbackUtc;
        }

        private static Profile CloneParty(Profile p) => new()
        {
            Id = p.Id,
            Name = p.Name,
            Email = p.Email,
            Phone = p.Phone,
            Role = p.Role,
            Address = p.Address,
            WilayaId = p.WilayaId,
            CommuneId = p.CommuneId,
            WilayaName = p.WilayaName,
            TotalDebt = p.TotalDebt,
            CreatedAt = p.CreatedAt,
            UpdatedAt = p.UpdatedAt,
            ContactName = p.ContactName,
            RC = p.RC,
            NIF = p.NIF
        };

        private static Product CloneProduct(Product p) => new()
        {
            Id = p.Id,
            Name = p.Name,
            Reference = p.Reference,
            Barcode = p.Barcode,
            Brand = p.Brand,
            CategoryId = p.CategoryId,
            CategoryName = p.CategoryName,
            PiecesPerCarton = p.PiecesPerCarton,
            BuyingPrice = p.BuyingPrice,
            PricePerUnit = p.PricePerUnit,
            PricePerCarton = p.PricePerCarton,
            StockActuel = p.StockActuel,
            StockMinimum = p.StockMinimum,
            IsActive = p.IsActive,
            FifoAvgCost = p.FifoAvgCost,
            CreatedAt = p.CreatedAt,
            UpdatedAt = p.UpdatedAt
        };
    }
}
