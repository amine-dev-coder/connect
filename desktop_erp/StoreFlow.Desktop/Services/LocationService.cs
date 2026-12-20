using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface ILocationService
    {
        Task<List<Wilaya>> GetWilayasAsync();
        Task<List<Commune>> GetCommunesAsync(int wilayaId);
        Task InitializeCacheAsync(bool force = false);
    }

    public class LocationService : ILocationService
    {
        private readonly SupabaseService _supabaseService;
        private readonly SemaphoreSlim _initGate = new(1, 1);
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

            await _initGate.WaitAsync();
            try
            {
                if (_isInitialized && !force) return;

                var wilayasTask = FetchAllWilayasAsync();
                var communesTask = FetchAllCommunesAsync();

                await Task.WhenAll(wilayasTask, communesTask);

                _cachedWilayas = (await wilayasTask).OrderBy(w => w.WilayaId).ToList();
                _cachedCommunes = await communesTask;

                System.Console.WriteLine($"LocationService: Loaded {_cachedWilayas.Count} wilayas and {_cachedCommunes.Count} communes.");
                _isInitialized = true;
            }
            catch (System.Exception ex)
            {
                System.Console.WriteLine($"LocationService Error: {ex}");
                throw;
            }
            finally
            {
                _initGate.Release();
            }
        }

        private async Task<List<Wilaya>> FetchAllWilayasAsync()
        {
            const int pageSize = 1000;
            var all = new List<Wilaya>();
            int offset = 0;

            while (true)
            {
                var resp = await _supabaseService.Client.From<Wilaya>()
                    .Order(w => w.WilayaId, Postgrest.Constants.Ordering.Ascending)
                    .Range(offset, offset + pageSize - 1)
                    .Get();
                var batch = resp?.Models ?? new List<Wilaya>();
                if (batch.Count == 0) break;
                all.AddRange(batch);
                if (batch.Count < pageSize) break;
                offset += pageSize;
            }
            return all;
        }

        private async Task<List<Commune>> FetchAllCommunesAsync()
        {
            const int pageSize = 1000;
            var all = new List<Commune>();
            int offset = 0;

            while (true)
            {
                var resp = await _supabaseService.Client.From<Commune>()
                    .Order(c => c.CommuneId, Postgrest.Constants.Ordering.Ascending)
                    .Range(offset, offset + pageSize - 1)
                    .Get();
                var batch = resp?.Models ?? new List<Commune>();
                if (batch.Count == 0) break;
                all.AddRange(batch);
                if (batch.Count < pageSize) break;
                offset += pageSize;
            }
            return all;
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
