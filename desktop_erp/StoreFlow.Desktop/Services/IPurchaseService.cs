using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPurchaseService
    {
        Task<string> CreatePurchaseAsync(
            Profile supplier,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount,
            List<ProductPriceUpdate> priceUpdates = null);
    }
}
