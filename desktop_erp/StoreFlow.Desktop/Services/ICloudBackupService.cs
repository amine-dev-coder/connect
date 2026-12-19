using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public sealed class CloudBackupListResult
    {
        public string FolderName { get; init; } = "StoreFlow-Backups";
        public List<CloudBackupFileItem> Files { get; init; } = new();
    }

    public sealed class CloudBackupDispatchResult
    {
        public string Message { get; init; } = string.Empty;
        public BackupJobRecord? Job { get; init; }
    }

    public interface ICloudBackupService
    {
        Task<bool> EnsureCurrentUserIsAdminAsync();
        Task<CloudBackupListResult> ListBackupsAsync(CancellationToken cancellationToken = default);
        Task<CloudBackupDispatchResult> TriggerBackupAsync(CancellationToken cancellationToken = default);
        Task<CloudBackupDispatchResult> TriggerRestoreAsync(string backupFilename, CancellationToken cancellationToken = default);
        Task SyncActiveJobsAsync(CancellationToken cancellationToken = default);
        Task<List<BackupJobRecord>> GetRecentJobsAsync(int limit = 25);
    }
}
