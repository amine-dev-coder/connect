using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Supabase;

namespace StoreFlow.Desktop.Services
{
    public class CustomerService : ICustomerService
    {
        private readonly Client _supabase;
        private readonly SupabaseService _supabaseService;

        public bool IsAdmin => _supabaseService.IsAdmin;

        public CustomerService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
            _supabase = supabaseService.Client;
        }

        public async Task<List<Profile>> GetCustomersAsync(string searchQuery = null)
        {
            try
            {
                const int pageSize = 1000;
                var allModels = new List<Profile>();
                int offset = 0;

                while (true)
                {
                    var query = _supabase.From<Profile>()
                        .Where(x => x.Role == "customer");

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
                Console.WriteLine($"Error fetching customers: {ex.Message}");
                throw;
            }
        }

        public async Task<bool> AddCustomerAsync(Profile customer)
        {
            ArgumentNullException.ThrowIfNull(customer);
            if (string.IsNullOrWhiteSpace(customer.Id))
                customer.Id = Guid.NewGuid().ToString();
            if (string.IsNullOrWhiteSpace(customer.Email))
                customer.Email = $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int";
            customer.Role = "customer";
            customer.CreatedAt ??= DateTime.UtcNow;
            customer.TotalDebt = _supabaseService.IsAdmin ? Math.Round(customer.TotalDebt ?? 0m, 2) : 0m;
            var response = await _supabase.From<Profile>().Insert(customer);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué : 0 ligne ajoutée (Vérifiez les permissions RLS).");
            }
            InvalidateCustomerCache();
            return true;
        }

        public async Task<bool> UpdateCustomerAsync(Profile customer)
        {
            ArgumentNullException.ThrowIfNull(customer);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(customer.Id);

            if (_supabaseService.IsAdmin)
            {
                await _supabase.Rpc("admin_upsert_party_profile", new Dictionary<string, object?>
                {
                    { "p_id", customer.Id },
                    { "p_party_type", "customer" },
                    { "p_name", customer.Name?.Trim() ?? string.Empty },
                    { "p_phone", string.IsNullOrWhiteSpace(customer.Phone) ? null : customer.Phone.Trim() },
                    { "p_address", string.IsNullOrWhiteSpace(customer.Address) ? null : customer.Address.Trim() },
                    { "p_wilaya_id", customer.WilayaId },
                    { "p_commune_id", customer.CommuneId },
                    { "p_contact_name", null },
                    { "p_rc", null },
                    { "p_nif", null }
                });

                if (!string.IsNullOrWhiteSpace(customer.Email))
                {
                    await _supabase.From<Profile>()
                        .Where(p => p.Id == customer.Id)
                        .Set(p => p.Email!, customer.Email.Trim())
                        .Update();
                }

                InvalidateCustomerCache();
                return true;
            }

            var response = await _supabase.From<Profile>()
                .Where(p => p.Id == customer.Id)
                .Set(p => p.Name!, customer.Name?.Trim() ?? string.Empty)
                .Set(p => p.Phone!, string.IsNullOrWhiteSpace(customer.Phone) ? null : customer.Phone.Trim())
                .Set(p => p.Email!, string.IsNullOrWhiteSpace(customer.Email) ? null : customer.Email.Trim())
                .Set(p => p.Address!, string.IsNullOrWhiteSpace(customer.Address) ? null : customer.Address.Trim())
                .Set(p => p.WilayaId!, customer.WilayaId)
                .Set(p => p.CommuneId!, customer.CommuneId)
                .Set(p => p.UpdatedAt!, DateTime.UtcNow)
                .Update();

            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("La mise à jour a échoué : 0 ligne modifiée (Vérifiez les permissions RLS ou la clé primaire).");
            }
            InvalidateCustomerCache();
            return true;
        }

        public async Task<bool> DeleteCustomerAsync(string customerId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(customerId);
            await _supabase.Rpc("delete_party_profile", new Dictionary<string, object>
            {
                { "p_party_id", customerId }
            });
            InvalidateCustomerCache();
            return true;
        }

        private static void InvalidateCustomerCache()
        {
            (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.InvalidateParties("customer");
        }

        public async Task<bool> CustomerExistsAsync(string name, string phone)
        {
            try
            {
                var query = _supabase.From<Profile>()
                    .Where(x => x.Role == "customer" && x.Name == name);
                
                var response = await query.Get();
                if (response.Models.Count > 0) return true;

                if (!string.IsNullOrWhiteSpace(phone))
                {
                    var phoneQuery = _supabase.From<Profile>()
                        .Where(x => x.Role == "customer" && x.Phone == phone);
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

        public async Task<Profile> GetCustomerByIdAsync(string id)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(id);
            var response = await _supabase.From<Profile>().Where(x => x.Id == id).Get();
            return response.Models.Count > 0 ? response.Models[0] : null;
        }

        public async Task<Profile> QuickAddCustomerAsync(string name, string phone, string email, string address)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(name);
            var customer = new Profile
            {
                Id = Guid.NewGuid().ToString(),
                Name = name,
                Phone = phone,
                Email = string.IsNullOrWhiteSpace(email)
                    ? $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int"
                    : email.Trim(),
                Address = address,
                Role = "customer",
                CreatedAt = DateTime.UtcNow,
                TotalDebt = 0
            };

            var response = await _supabase.From<Profile>().Insert(customer);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué.");
            }
            InvalidateCustomerCache();
            return response.Models[0];
        }

        public async Task<int> BulkAddCustomersAsync(List<Profile> customers)
        {
            if (customers == null || customers.Count == 0) return 0;

            int insertedCount = 0;
            const int batchSize = 100;

            for (int i = 0; i < customers.Count; i += batchSize)
            {
                var batch = customers.Skip(i).Take(batchSize).ToList();
                foreach (var c in batch)
                {
                    if (string.IsNullOrWhiteSpace(c.Id)) c.Id = Guid.NewGuid().ToString();
                    c.Role = "customer";
                    c.CreatedAt ??= DateTime.UtcNow;
                    c.TotalDebt ??= 0m;
                    if (string.IsNullOrWhiteSpace(c.Email))
                    {
                        c.Email = $"customer_{Guid.NewGuid():N}"[..21] + "@storeflow.int";
                    }
                }

                var response = await _supabase.From<Profile>().Insert(batch);
                insertedCount += response.Models?.Count ?? batch.Count;
            }

            InvalidateCustomerCache();
            return insertedCount;
        }
    }
}
