using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ISupplierService
    {
        bool IsAdmin { get; }
        Task<List<Profile>> GetSuppliersAsync(string searchQuery = null);
        Task<bool> AddSupplierAsync(Profile supplier);
        Task<bool> UpdateSupplierAsync(Profile supplier);
        Task<bool> DeleteSupplierAsync(string supplierId);
        Task<Profile> GetSupplierByIdAsync(string id);
        Task<Profile> QuickAddSupplierAsync(string name, string phone, string address);
        Task<bool> SupplierExistsAsync(string name, string phone);
        Task<int> BulkAddSuppliersAsync(List<Profile> suppliers);
    }
}
