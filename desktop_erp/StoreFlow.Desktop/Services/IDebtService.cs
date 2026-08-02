using System.Threading.Tasks;

namespace StoreFlow.Desktop.Services
{
    public interface IDebtService
    {
        Task<decimal> GetTotalCustomerDebtsAsync();
        Task<decimal> GetTotalSupplierDebtsAsync();
        Task<System.Collections.Generic.List<StoreFlow.Desktop.Models.Profile>> GetDebtorsAsync(bool isCustomer);
        Task<(bool Success, string Message)> ProcessPaymentAllocationAsync(string partyId, string partyType, decimal amount, string paymentMethod, string notes, string driverId);
    }
}
