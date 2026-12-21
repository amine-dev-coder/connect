using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IDriverPermissionService
    {
        Task<MyDriverPermissionsResult> GetMyDriverPermissionsAsync(CancellationToken cancellationToken = default);
        Task<DriverPermissionsWorkspaceResult> GetAdminWorkspaceAsync(CancellationToken cancellationToken = default);
        Task<UpsertDriverPermissionsResult> UpsertDriverPermissionsAsync(
            Guid driverId,
            string preset,
            IDictionary<string, bool> permissions,
            string? reason = null,
            CancellationToken cancellationToken = default);
    }
}
