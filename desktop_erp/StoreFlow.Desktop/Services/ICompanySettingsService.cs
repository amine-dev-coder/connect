using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ICompanySettingsService
    {
        Task<CompanySettings> GetSettingsAsync();
        Task SaveSettingsAsync(CompanySettings settings);
    }
}
