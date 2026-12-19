using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Postgrest;

namespace StoreFlow.Desktop.Services
{
    public interface ILocationService
    {
        // Triggers dotnet watch rebuild
        Task<List<Wilaya>> GetWilayasAsync();
        Task<List<Commune>> GetCommunesAsync(int wilayaId);
        Task InitializeCacheAsync(bool force = false);
    }

    public class LocationService : ILocationService
    {
        private readonly SupabaseService _supabaseService;
        private List<Wilaya> _cachedWilayas;
        private List<Commune> _cachedCommunes;
        private bool _isInitialized;

        public LocationService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
            _cachedWilayas = new List<Wilaya>();
            _cachedCommunes = new List<Commune>();
        }

        public async Task InitializeCacheAsync(bool force = false)
        {
            if (_isInitialized && !force) return;

            try
            {
                var wilayasTask = _supabaseService.Client.From<Wilaya>().Get();
                var communesTask = _supabaseService.Client.From<Commune>().Get();

                await Task.WhenAll(wilayasTask, communesTask);

                _cachedWilayas = (await wilayasTask).Models.OrderBy(w => w.WilayaId).ToList();
                _cachedCommunes = (await communesTask).Models.ToList();
                
                System.Console.WriteLine($"LocationService: Loaded {_cachedWilayas.Count} wilayas and {_cachedCommunes.Count} communes.");
                
                _isInitialized = true;
            }
            catch (System.Exception ex)
            {
                System.Console.WriteLine($"LocationService Error: {ex}");
                throw;
            }
        }

        public async Task<List<Wilaya>> GetWilayasAsync()
        {
            if (!_isInitialized || _cachedWilayas == null || _cachedWilayas.Count == 0) await InitializeCacheAsync(true);
            return _cachedWilayas;
        }

        public async Task<List<Commune>> GetCommunesAsync(int wilayaId)
        {
            if (!_isInitialized || _cachedCommunes == null || _cachedCommunes.Count == 0) await InitializeCacheAsync(true);
            return _cachedCommunes.Where(c => c.WilayaId == wilayaId).OrderBy(c => c.CommuneNameLatin).ToList();
        }
    }
}
