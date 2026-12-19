using System.Threading;
using System.Threading.Tasks;

namespace StoreFlow.Desktop.Services
{
    public sealed class ExcelBackupExportResult
    {
        public string FilePath { get; init; } = string.Empty;
        public int TableCount { get; init; }
        public int TotalRows { get; init; }
    }

    public interface IBackupExportService
    {
        Task<ExcelBackupExportResult> ExportFullExcelSnapshotAsync(string destinationFilePath, CancellationToken cancellationToken = default);
    }
}
