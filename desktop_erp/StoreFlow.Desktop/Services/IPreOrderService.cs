using System.Collections.Generic;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPreOrderService
    {
        Task<List<PreOrder>> GetPreOrdersAsync(string type, string? partyId = null);
        Task<List<PreOrderItem>> GetPreOrderItemsAsync(string preOrderId);
        Task<PreOrder> CreatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> items);
        Task UpdatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> newItems);
        Task UpdatePreOrderStatusAsync(string preOrderId, string newStatus);
        Task DeletePreOrderAsync(string preOrderId);
        Task<(bool Success, string Message, string? TransactionId)> ConvertToTransactionAsync(string preOrderId, string currentUserId);
        
        // Avoir Methods
        Task<(bool Success, string Message, string? TransactionId)> ConvertAvoirToTransactionAsync(string preOrderId, string currentUserId, string? activeRegisterId, bool applyToDebt);
        Task<(bool Success, string Message)> CancelValidatedAvoirAsync(string preOrderId, string currentUserId);
    }
}
