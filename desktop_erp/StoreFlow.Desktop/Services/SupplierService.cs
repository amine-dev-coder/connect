using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Supabase;

namespace StoreFlow.Desktop.Services
{
    public class SupplierService : ISupplierService
    {
        private readonly Client _supabase;
        private readonly SupabaseService _supabaseService;

        public bool IsAdmin => _supabaseService.IsAdmin;

        public SupplierService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
            _supabase = supabaseService.Client;
        }

        public async Task<List<Profile>> GetSuppliersAsync(string searchQuery = null)
        {
            try
            {
                const int pageSize = 1000;
                var allModels = new List<Profile>();
                int offset = 0;

                while (true)
                {
                    var query = _supabase.From<Profile>()
                        .Where(x => x.Role == "supplier");

                    if (!string.IsNullOrWhiteSpace(searchQuery))
                    {
                        query = query.Filter("name", Postgrest.Constants.Operator.ILike, $"%{searchQuery}%");
                    }

                    var response = await query
                        .Order(x => x.Name, Postgrest.Constants.Ordering.Ascending)
                        .Range(offset, offset + pageSize - 1)
                        .Get();

                    if (response.Models == null || response.Models.Count == 0)
                        break;

                    allModels.AddRange(response.Models);
                    if (response.Models.Count < pageSize)
                        break;

                    offset += pageSize;
                }

                return allModels;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching suppliers: {ex.Message}");
                throw;
            }
        }

        public async Task<bool> AddSupplierAsync(Profile supplier)
        {
            ArgumentNullException.ThrowIfNull(supplier);
            supplier.Role = "supplier";
            supplier.CreatedAt ??= DateTime.UtcNow;
            supplier.TotalDebt = _supabaseService.IsAdmin ? Math.Round(supplier.TotalDebt ?? 0m, 2) : 0m;
            if (string.IsNullOrWhiteSpace(supplier.Id))
                supplier.Id = Guid.NewGuid().ToString();
            if (string.IsNullOrWhiteSpace(supplier.Email))
                supplier.Email = $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int";

            var response = await _supabase.From<Profile>().Insert(supplier);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué : 0 ligne ajoutée (Vérifiez les permissions RLS).");
            }
            InvalidateSupplierCache();
            return true;
        }

        public async Task<bool> UpdateSupplierAsync(Profile supplier)
        {
            ArgumentNullException.ThrowIfNull(supplier);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(supplier.Id);

            if (_supabaseService.IsAdmin)
            {
                await _supabase.Rpc("admin_upsert_party_profile", new Dictionary<string, object?>
                {
                    { "p_id", supplier.Id },
                    { "p_party_type", "supplier" },
                    { "p_name", supplier.Name?.Trim() ?? string.Empty },
                    { "p_phone", string.IsNullOrWhiteSpace(supplier.Phone) ? null : supplier.Phone.Trim() },
                    { "p_address", string.IsNullOrWhiteSpace(supplier.Address) ? null : supplier.Address.Trim() },
                    { "p_wilaya_id", supplier.WilayaId },
                    { "p_commune_id", supplier.CommuneId },
                    { "p_contact_name", string.IsNullOrWhiteSpace(supplier.ContactName) ? null : supplier.ContactName.Trim() },
                    { "p_rc", string.IsNullOrWhiteSpace(supplier.RC) ? null : supplier.RC.Trim() },
                    { "p_nif", string.IsNullOrWhiteSpace(supplier.NIF) ? null : supplier.NIF.Trim() }
                });

                if (!string.IsNullOrWhiteSpace(supplier.Email))
                {
                    await _supabase.From<Profile>()
                        .Where(p => p.Id == supplier.Id)
                        .Set(p => p.Email!, supplier.Email.Trim())
                        .Update();
                }

                InvalidateSupplierCache();
                return true;
            }

            var response = await _supabase.From<Profile>()
                .Where(p => p.Id == supplier.Id)
                .Set(p => p.Name!, supplier.Name?.Trim() ?? string.Empty)
                .Set(p => p.ContactName!, string.IsNullOrWhiteSpace(supplier.ContactName) ? null : supplier.ContactName.Trim())
                .Set(p => p.Phone!, string.IsNullOrWhiteSpace(supplier.Phone) ? null : supplier.Phone.Trim())
                .Set(p => p.Email!, string.IsNullOrWhiteSpace(supplier.Email) ? null : supplier.Email.Trim())
                .Set(p => p.RC!, string.IsNullOrWhiteSpace(supplier.RC) ? null : supplier.RC.Trim())
                .Set(p => p.NIF!, string.IsNullOrWhiteSpace(supplier.NIF) ? null : supplier.NIF.Trim())
                .Set(p => p.Address!, string.IsNullOrWhiteSpace(supplier.Address) ? null : supplier.Address.Trim())
                .Set(p => p.WilayaId!, supplier.WilayaId)
                .Set(p => p.CommuneId!, supplier.CommuneId)
                .Set(p => p.UpdatedAt!, DateTime.UtcNow)
                .Update();

            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("La mise à jour a échoué : 0 ligne modifiée (Vérifiez les permissions RLS ou la clé primaire).");
            }
            InvalidateSupplierCache();
            return true;
        }

        public async Task<bool> DeleteSupplierAsync(string supplierId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(supplierId);
            await _supabase.Rpc("delete_party_profile", new Dictionary<string, object>
            {
                { "p_party_id", supplierId }
            });
            InvalidateSupplierCache();
            return true;
        }

        private static void InvalidateSupplierCache()
        {
            (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.InvalidateParties("supplier");
        }

        public async Task<bool> SupplierExistsAsync(string name, string phone)
        {
            try
            {
                var query = _supabase.From<Profile>()
                    .Where(x => x.Role == "supplier" && x.Name == name);

                var response = await query.Get();
                if (response.Models.Count > 0) return true;

                if (!string.IsNullOrWhiteSpace(phone))
                {
                    var phoneQuery = _supabase.From<Profile>()
                        .Where(x => x.Role == "supplier" && x.Phone == phone);
                    var phoneResponse = await phoneQuery.Get();
                    if (phoneResponse.Models.Count > 0) return true;
                }

                return false;
            }
            catch
            {
                return false;
            }
        }

        public async Task<Profile> GetSupplierByIdAsync(string id)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(id);
            var response = await _supabase.From<Profile>().Where(x => x.Id == id).Get();
            return response.Models.Count > 0 ? response.Models[0] : null;
        }

        public async Task<Profile> QuickAddSupplierAsync(string name, string phone, string address)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(name);
            var supplier = new Profile
            {
                Id = Guid.NewGuid().ToString(),
                Name = name.Trim(),
                Phone = string.IsNullOrWhiteSpace(phone) ? null : phone.Trim(),
                Email = $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int",
                Address = string.IsNullOrWhiteSpace(address) ? null : address.Trim(),
                Role = "supplier",
                CreatedAt = DateTime.UtcNow,
                TotalDebt = 0
            };

            var response = await _supabase.From<Profile>().Insert(supplier);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué.");
            }
            InvalidateSupplierCache();
            return response.Models[0];
        }

        public async Task<int> BulkAddSuppliersAsync(List<Profile> suppliers)
        {
            if (suppliers == null || suppliers.Count == 0) return 0;

            int insertedCount = 0;
            const int batchSize = 100;

            for (int i = 0; i < suppliers.Count; i += batchSize)
            {
                var batch = suppliers.Skip(i).Take(batchSize).ToList();
                foreach (var s in batch)
                {
                    if (string.IsNullOrWhiteSpace(s.Id)) s.Id = Guid.NewGuid().ToString();
                    s.Role = "supplier";
                    s.CreatedAt ??= DateTime.UtcNow;
                    s.TotalDebt ??= 0m;
                    if (string.IsNullOrWhiteSpace(s.Email))
                    {
                        s.Email = $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int";
                    }
                }

                var response = await _supabase.From<Profile>().Insert(batch);
                insertedCount += response.Models?.Count ?? batch.Count;
            }

            InvalidateSupplierCache();
            return insertedCount;
        }
    }
}
