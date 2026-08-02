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
                var query = _supabase.From<Profile>()
                    .Where(x => x.Role == "customer");

                if (!string.IsNullOrWhiteSpace(searchQuery))
                {
                    // Simple search on name or phone
                    query = query.Filter("name", Postgrest.Constants.Operator.ILike, $"%{searchQuery}%");
                }

                var response = await query
                    .Order(x => x.Name, Postgrest.Constants.Ordering.Ascending)
                    .Get();

                return response.Models;
            }
            catch (Exception ex)
            {
                // In a production app, we'd log this properly
                Console.WriteLine($"Error fetching customers: {ex.Message}");
                throw;
            }
        }

        public async Task<bool> AddCustomerAsync(Profile customer)
        {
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
            var response = await _supabase.From<Profile>().Update(customer);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("La mise à jour a échoué : 0 ligne modifiée (Vérifiez les permissions RLS ou la clé primaire).");
            }
            return true;
        }

        public async Task<bool> DeleteCustomerAsync(string customerId)
        {
            await _supabase.From<Profile>().Where(x => x.Id == customerId).Delete();
            // Delete might not return models depending on preferences, so we won't throw if empty for now.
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
            var response = await _supabase.From<Profile>().Where(x => x.Id == id).Get();
            return response.Models.Count > 0 ? response.Models[0] : null;
        }

        public async Task<Profile> QuickAddCustomerAsync(string name, string phone, string email, string address)
        {
            var customer = new Profile
            {
                Id = Guid.NewGuid().ToString(),
                Name = name,
                Phone = phone,
                Email = string.IsNullOrWhiteSpace(email) ? "no-email@example.com" : email,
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
    }
}
