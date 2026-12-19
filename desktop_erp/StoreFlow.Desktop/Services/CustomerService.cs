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

        public CustomerService(SupabaseService supabaseService)
        {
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
            customer.Role = "customer";
            customer.CreatedAt = DateTime.UtcNow;
            var response = await _supabase.From<Profile>().Insert(customer);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion a échoué : 0 ligne ajoutée (Vérifiez les permissions RLS).");
            }
            return true;
        }

        public async Task<bool> UpdateCustomerAsync(Profile customer)
        {
            ArgumentNullException.ThrowIfNull(customer);
            ArgumentNullException.ThrowIfNullOrWhiteSpace(customer.Id);
            var response = await _supabase.From<Profile>().Update(customer);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("La mise à jour a échoué : 0 ligne modifiée (Vérifiez les permissions RLS ou la clé primaire).");
            }
            return true;
        }

        public async Task<bool> DeleteCustomerAsync(string customerId)
        {
            ArgumentNullException.ThrowIfNullOrWhiteSpace(customerId);
            await _supabase.Rpc("delete_party_profile", new Dictionary<string, object>
            {
                { "p_party_id", customerId }
            });
            return true;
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

            return insertedCount;
        }
    }
}
