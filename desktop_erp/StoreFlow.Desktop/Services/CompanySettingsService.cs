using System;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class CompanySettingsService : ICompanySettingsService
    {
        private readonly SupabaseService _supabaseService;

        public CompanySettingsService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public async Task<CompanySettings> GetSettingsAsync()
        {
            var response = await _supabaseService.Client.From<CompanySettings>().Get();
            var settings = response.Models.FirstOrDefault();
            
            if (settings == null)
            {
                // Create default if not exists
                settings = new CompanySettings { CompanyName = "Connect Store" };
                var insertResponse = await _supabaseService.Client.From<CompanySettings>().Insert(settings);
                settings = insertResponse.Models.FirstOrDefault() ?? settings;
            }
            
            return settings;
        }

        public async Task SaveSettingsAsync(CompanySettings settings)
        {
            settings.UpdatedAt = DateTime.UtcNow;
            await _supabaseService.Client.From<CompanySettings>().Update(settings);
        }
    }
}
