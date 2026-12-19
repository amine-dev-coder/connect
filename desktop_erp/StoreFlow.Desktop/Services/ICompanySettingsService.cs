using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICompanySettingsService
    {
        Task<CompanySettings> GetSettingsAsync(bool forceRefresh = false);
        void InvalidateCache();
        Task SaveSettingsAsync(CompanySettings settings);
        Task<(string PublicUrl, string LocalCachePath)> UploadLogoAsync(string localFilePath);
        Task RemoveCloudLogoAsync();
    }
}
