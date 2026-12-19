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

        public SupplierService(SupabaseService supabaseService)
        {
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
            if (string.IsNullOrWhiteSpace(supplier.Id))
                supplier.Id = Guid.NewGuid().ToString();
            if (string.IsNullOrWhiteSpace(supplier.Email))
                supplier.Email = $"supplier_{Guid.NewGuid():N}"[..21] + "@storeflow.int";

            var response = await _supabase.From<Profile>().Insert(supplier);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué : 0 ligne ajoutée (Vérifiez les permissions RLS).");
            }
            return true;
        }

        public async Task<bool> UpdateSupplierAsync(Profile supplier)
        {
            ArgumentNullException.ThrowIfNull(supplier);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(supplier.Id);
            var response = await _supabase.From<Profile>().Update(supplier);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("La mise à jour a échoué : 0 ligne modifiée (Vérifiez les permissions RLS ou la clé primaire).");
            }
            return true;
        }

        public async Task<bool> DeleteSupplierAsync(string supplierId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(supplierId);
            await _supabase.Rpc("delete_party_profile", new Dictionary<string, object>
            {
                { "p_party_id", supplierId }
            });
            return true;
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

            return insertedCount;
        }
    }
}
