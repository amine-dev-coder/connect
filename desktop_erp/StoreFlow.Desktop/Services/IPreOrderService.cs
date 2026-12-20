using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IPreOrderService
    {
        Task<PreOrderWorkspaceResult> GetPreOrdersWorkspaceAsync(
            string type,
            string status = "Tous",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            Guid? partyId = null,
            int page = 1,
            int pageSize = 50,
            bool includeLookups = true,
            CancellationToken cancellationToken = default);

        Task<PreOrderSaveResult> SavePreOrderAtomicAsync(
            Guid? preOrderId,
            string type,
            Guid partyId,
            decimal discount,
            DateTime? validUntil,
            string? notes,
            List<PreOrderLineRequest> items,
            string? status = null,
            bool? visibleToDrivers = null,
            CancellationToken cancellationToken = default);

        Task<bool> SetGlobalProformaDriverVisibilityAsync(bool enabled, CancellationToken cancellationToken = default);
        Task<bool> SetPreOrderDriverVisibilityAsync(Guid preOrderId, bool visible, CancellationToken cancellationToken = default);

        Task<PreOrderConvertResult> ConvertPreOrderAtomicAsync(
            Guid preOrderId,
            decimal amountPaid = 0m,
            string paymentMethod = "Espèces",
            Guid? registerId = null,
            string? notes = null,
            bool allowRefusedOrCancelled = false,
            CancellationToken cancellationToken = default,
            string? clientRequestId = null);

        Task<List<PreOrder>> GetPreOrdersAsync(string type, string? partyId = null);
        Task<PreOrder?> GetPreOrderByIdAsync(string preOrderId);
        Task<List<PreOrderItem>> GetPreOrderItemsAsync(string preOrderId);
        Task<PreOrder> CreatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> items);
        Task UpdatePreOrderAsync(PreOrder preOrder, List<PreOrderItem> newItems);
        Task UpdatePreOrderStatusAsync(string preOrderId, string newStatus);
        Task DeletePreOrderAsync(string preOrderId);
        Task<(bool Success, string Message, string? TransactionId)> ConvertToTransactionAsync(string preOrderId, string currentUserId);

        // Avoir Methods
        Task<AvoirWorkspaceResult> GetAvoirsWorkspaceAsync(
            string type,
            string status = "Tous",
            DateTime? startDate = null,
            DateTime? endDate = null,
            string? search = null,
            Guid? partyId = null,
            int page = 1,
            int pageSize = 50,
            bool includeLookups = true,
            CancellationToken cancellationToken = default);

        Task<PartyReturnableHistoryResult> GetPartyReturnableHistoryAsync(
            Guid partyId,
            string category,
            string? search = null,
            CancellationToken cancellationToken = default);

        Task<AvoirSaveResult> SaveAvoirDraftAtomicAsync(
            Guid? avoirId,
            string type,
            Guid partyId,
            Guid? parentTxId,
            string settlementMode,
            Guid? cashRegisterId,
            string? notes,
            DateTime? avoirDate,
            List<AvoirDraftLineRequest> items,
            CancellationToken cancellationToken = default);

        Task<(bool Success, string Message, string? TransactionId)> ConvertAvoirToTransactionAsync(
            string preOrderId,
            string currentUserId,
            string? activeRegisterId,
            bool applyToDebt,
            string? notes = null,
            string? clientRequestId = null);

        Task<(bool Success, string Message)> CancelValidatedAvoirAsync(string preOrderId, string currentUserId);
    }
}
