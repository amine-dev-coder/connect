using System;
using System.Collections.Generic;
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
                var query = _supabase.From<Profile>().Where(x => x.Role == "supplier");

                if (!string.IsNullOrWhiteSpace(searchQuery))
                {
                    return (await query
                        .Filter("name", Postgrest.Constants.Operator.ILike, $"%{searchQuery}%")
                        .Order(x => x.Name, Postgrest.Constants.Ordering.Ascending)
                        .Range(0, 99)
                        .Get()).Models;
                }

                return (await query
                    .Order(x => x.Name, Postgrest.Constants.Ordering.Ascending)
                    .Range(0, 99)
                    .Get()).Models;
            }
            catch (Exception ex)
            {
                Console.WriteLine($"Error fetching suppliers: {ex.Message}");
                throw;
            }
        }

        public async Task<bool> AddSupplierAsync(Profile supplier)
        {
            try
            {
                supplier.Role = "supplier";
                supplier.CreatedAt = DateTime.UtcNow;
                await _supabase.From<Profile>().Insert(supplier);
                return true;
            }
            catch (Exception)
            {
                return false;
            }
        }

        public async Task<bool> UpdateSupplierAsync(Profile supplier)
        {
            try
            {
                await _supabase.From<Profile>().Update(supplier);
                return true;
            }
            catch (Exception)
            {
                return false;
            }
        }

        public async Task<bool> DeleteSupplierAsync(string supplierId)
        {
            try
            {
                await _supabase.From<Profile>().Where(x => x.Id == supplierId).Delete();
                return true;
            }
            catch (Exception)
            {
                return false;
            }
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
            var response = await _supabase.From<Profile>().Where(x => x.Id == id).Get();
            return response.Models.Count > 0 ? response.Models[0] : null;
        }

        public async Task<Profile> QuickAddSupplierAsync(string name, string phone, string address)
        {
            var supplier = new Profile
            {
                Id = Guid.NewGuid().ToString(),
                Name = name,
                Phone = phone,
                Email = "no-email@storeflow.com",
                Address = address,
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
    }
}
