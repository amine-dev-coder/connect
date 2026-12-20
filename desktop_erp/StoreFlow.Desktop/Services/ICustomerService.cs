using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICustomerService
    {
        bool IsAdmin { get; }
        Task<List<Profile>> GetCustomersAsync(string searchQuery = null);
        Task<bool> AddCustomerAsync(Profile customer);
        Task<bool> UpdateCustomerAsync(Profile customer);
        Task<bool> DeleteCustomerAsync(string customerId);
        Task<Profile> GetCustomerByIdAsync(string id);
        Task<Profile> QuickAddCustomerAsync(string name, string phone, string email, string address);
        Task<bool> CustomerExistsAsync(string name, string phone);
        Task<int> BulkAddCustomersAsync(List<Profile> customers);
    }
}
