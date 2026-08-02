using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ISalesService
    {
        Task<string> CreateSaleAsync(
            Profile customer,
            decimal totalAmount,
            decimal amountPaid,
            string paymentMethod,
            List<TransactionItem> items,
            string notes,
            decimal discount);
    }
}
