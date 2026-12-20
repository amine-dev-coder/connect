using System;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Net.Mail;
using System.Threading.Tasks;
using Postgrest;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public class CompanySettingsService : ICompanySettingsService
    {
        private const string LogoBucketName = "company-assets";
        private static readonly TimeSpan CacheTtl = TimeSpan.FromMinutes(10);
        private static readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(15) };
        private readonly SupabaseService _supabaseService;
        private readonly object _cacheLock = new();
        private CompanySettings? _cachedSettings;
        private DateTime _cacheLoadedUtc;
        private string? _cachedUserId;

        public CompanySettingsService(SupabaseService supabaseService)
        {
            _supabaseService = supabaseService;
        }

        public void InvalidateCache()
        {
            lock (_cacheLock)
            {
                _cachedSettings = null;
                _cacheLoadedUtc = default;
                _cachedUserId = null;
            }
        }

        public async Task<CompanySettings> GetSettingsAsync(bool forceRefresh = false)
        {
            var currentUserId = _supabaseService.Client.Auth.CurrentUser?.Id;
            lock (_cacheLock)
            {
                if (!forceRefresh
                    && _cachedSettings != null
                    && string.Equals(_cachedUserId, currentUserId, StringComparison.Ordinal)
                    && (DateTime.UtcNow - _cacheLoadedUtc) < CacheTtl)
                {
                    return CloneSettings(_cachedSettings);
                }
            }

            var response = await _supabaseService.Client
                .From<CompanySettings>()
                .Order("updated_at", Constants.Ordering.Descending)
                .Limit(1)
                .Get();

            var settings = response.Models.FirstOrDefault();

            if (settings == null)
            {
                settings = new CompanySettings { CompanyName = "CONNECT" };
                if (_supabaseService.IsAdmin)
                {
                    var insertResponse = await _supabaseService.Client.From<CompanySettings>().Insert(settings);
                    settings = insertResponse.Models.FirstOrDefault() ?? settings;
                }
            }

            await EnsureLocalLogoCachedAsync(settings);
            lock (_cacheLock)
            {
                _cachedSettings = CloneSettings(settings);
                _cacheLoadedUtc = DateTime.UtcNow;
                _cachedUserId = currentUserId;
            }
            return settings;
        }

        private static CompanySettings CloneSettings(CompanySettings s) => new()
        {
            Id = s.Id,
            CompanyName = s.CompanyName,
            Address = s.Address,
            Phone = s.Phone,
            Email = s.Email,
            Nif = s.Nif,
            Nis = s.Nis,
            Rc = s.Rc,
            Ai = s.Ai,
            LogoPath = s.LogoPath,
            LogoUrl = s.LogoUrl,
            BackupFolderPath = s.BackupFolderPath,
            DriversCanViewAdminProformas = s.DriversCanViewAdminProformas,
            UpdatedAt = s.UpdatedAt
        };

        public async Task SaveSettingsAsync(CompanySettings settings)
        {
            ArgumentNullException.ThrowIfNull(settings);

            settings.CompanyName = settings.CompanyName?.Trim() ?? string.Empty;
            settings.Address = settings.Address?.Trim() ?? string.Empty;
            settings.Phone = settings.Phone?.Trim() ?? string.Empty;
            settings.Email = settings.Email?.Trim() ?? string.Empty;
            settings.Nif = settings.Nif?.Trim() ?? string.Empty;
            settings.Nis = settings.Nis?.Trim() ?? string.Empty;
            settings.Rc = settings.Rc?.Trim() ?? string.Empty;
            settings.Ai = settings.Ai?.Trim() ?? string.Empty;
            settings.BackupFolderPath = string.IsNullOrWhiteSpace(settings.BackupFolderPath)
                ? null
                : settings.BackupFolderPath.Trim();

            if (string.IsNullOrWhiteSpace(settings.CompanyName))
                throw new InvalidOperationException("Le nom de l'entreprise est obligatoire.");

            if (!string.IsNullOrWhiteSpace(settings.Email))
            {
                try
                {
                    var mail = new MailAddress(settings.Email);
                    if (!string.Equals(mail.Address, settings.Email, StringComparison.OrdinalIgnoreCase))
                        throw new FormatException();
                }
                catch
                {
                    throw new InvalidOperationException("L'adresse email de l'entreprise est invalide.");
                }
            }

            var dbPayload = CloneSettings(settings);
            dbPayload.LogoPath = string.Empty; // Never persist machine-local %LocalAppData% paths in shared DB
            dbPayload.UpdatedAt = DateTime.UtcNow;
            await _supabaseService.Client.From<CompanySettings>().Update(dbPayload);
            settings.UpdatedAt = dbPayload.UpdatedAt;
            InvalidateCache();
        }

        public async Task<(string PublicUrl, string LocalCachePath)> UploadLogoAsync(string localFilePath)
        {
            if (string.IsNullOrWhiteSpace(localFilePath) || !File.Exists(localFilePath))
                throw new FileNotFoundException("Fichier logo introuvable.", localFilePath);

            var info = new FileInfo(localFilePath);
            if (info.Length > 5 * 1024 * 1024)
                throw new InvalidOperationException("Le logo dépasse la taille maximale autorisée de 5 Mo.");

            var ext = Path.GetExtension(localFilePath).ToLowerInvariant();
            string contentType = ext switch
            {
                ".png" => "image/png",
                ".jpg" or ".jpeg" => "image/jpeg",
                ".webp" => "image/webp",
                _ => throw new InvalidOperationException("Format non supporté. Utilisez PNG, JPG ou WEBP.")
            };

            string objectName = $"company_logo{ext}";
            byte[] bytes = await File.ReadAllBytesAsync(localFilePath);
            (bytes, ext, contentType) = OptimizeLogoIfLarge(bytes, ext, contentType);
            objectName = $"company_logo{ext}";

            await _supabaseService.Client.Storage
                .From(LogoBucketName)
                .Upload(bytes, objectName, new Supabase.Storage.FileOptions
                {
                    Upsert = true,
                    ContentType = contentType
                });

            long versionStamp = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            string basePublicUrl = _supabaseService.Client.Storage
                .From(LogoBucketName)
                .GetPublicUrl(objectName);

            string separator = basePublicUrl.Contains('?') ? "&" : "?";
            string versionedUrl = $"{basePublicUrl}{separator}v={versionStamp}";

            string cachePath = GetLocalCacheLogoPath(objectName);
            Directory.CreateDirectory(Path.GetDirectoryName(cachePath)!);
            await File.WriteAllBytesAsync(cachePath, bytes);
            WriteCacheMarker(cachePath, versionedUrl);
            InvalidateCache();

            return (versionedUrl, cachePath);
        }

        public async Task RemoveCloudLogoAsync()
        {
            InvalidateCache();
            try
            {
                var targets = new[] { "company_logo.png", "company_logo.jpg", "company_logo.jpeg", "company_logo.webp" };
                await _supabaseService.Client.Storage
                    .From(LogoBucketName)
                    .Remove(targets.ToList());
            }
            catch
            {
                // Best-effort storage cleanup; DB clearing remains authoritative.
            }

            try
            {
                var assetsDir = Path.GetDirectoryName(GetLocalCacheLogoPath("company_logo.png"));
                if (!string.IsNullOrWhiteSpace(assetsDir) && Directory.Exists(assetsDir))
                {
                    foreach (var file in Directory.GetFiles(assetsDir, "company_logo.*"))
                    {
                        File.Delete(file);
                    }
                }
            }
            catch
            {
                // Non-blocking local cache cleanup.
            }
        }

        private static async Task EnsureLocalLogoCachedAsync(CompanySettings settings)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(settings.LogoUrl))
                {
                    return;
                }

                string ext = ".png";
                try
                {
                    var uriExt = Path.GetExtension(new Uri(settings.LogoUrl).AbsolutePath);
                    if (!string.IsNullOrWhiteSpace(uriExt)) ext = uriExt.ToLowerInvariant();
                }
                catch { }

                string cachePath = GetLocalCacheLogoPath($"company_logo{ext}");
                string? cachedMarker = ReadCacheMarker(cachePath);

                bool isCacheFresh = File.Exists(cachePath)
                    && string.Equals(cachedMarker, settings.LogoUrl, StringComparison.Ordinal);

                if (isCacheFresh)
                {
                    settings.LogoPath = cachePath;
                    return;
                }

                Directory.CreateDirectory(Path.GetDirectoryName(cachePath)!);
                byte[] imgBytes = await _http.GetByteArrayAsync(settings.LogoUrl);
                await File.WriteAllBytesAsync(cachePath, imgBytes);
                WriteCacheMarker(cachePath, settings.LogoUrl);
                settings.LogoPath = cachePath;
            }
            catch
            {
                // Best-effort offline fallback: preserve existing file if reachable.
            }
        }

        private static string GetMarkerPath(string cachePath) => cachePath + ".url";

        private static string? ReadCacheMarker(string cachePath)
        {
            try
            {
                var marker = GetMarkerPath(cachePath);
                return File.Exists(marker) ? File.ReadAllText(marker).Trim() : null;
            }
            catch
            {
                return null;
            }
        }

        private static void WriteCacheMarker(string cachePath, string logoUrl)
        {
            try
            {
                File.WriteAllText(GetMarkerPath(cachePath), logoUrl ?? string.Empty);
            }
            catch { }
        }

        private static (byte[] Bytes, string Ext, string ContentType) OptimizeLogoIfLarge(byte[] rawBytes, string ext, string contentType)
        {
            try
            {
                using var original = SkiaSharp.SKBitmap.Decode(rawBytes);
                if (original == null)
                    return (rawBytes, ext, contentType);

                const int maxDim = 400;
                bool needsResize = original.Width > maxDim || original.Height > maxDim;
                if (!needsResize && rawBytes.Length <= 150 * 1024)
                    return (rawBytes, ext, contentType);

                float scale = needsResize
                    ? Math.Min((float)maxDim / original.Width, (float)maxDim / original.Height)
                    : 1f;
                int targetW = Math.Max(1, (int)Math.Round(original.Width * scale));
                int targetH = Math.Max(1, (int)Math.Round(original.Height * scale));

                using var resized = needsResize
                    ? original.Resize(new SkiaSharp.SKImageInfo(targetW, targetH), new SkiaSharp.SKSamplingOptions(SkiaSharp.SKFilterMode.Linear, SkiaSharp.SKMipmapMode.Linear))
                    : original;
                if (resized == null)
                    return (rawBytes, ext, contentType);

                using var image = SkiaSharp.SKImage.FromBitmap(resized);
                var format = (ext == ".jpg" || ext == ".jpeg")
                    ? SkiaSharp.SKEncodedImageFormat.Jpeg
                    : SkiaSharp.SKEncodedImageFormat.Png;
                using var encoded = image.Encode(format, 85);
                if (encoded != null && encoded.Size > 0 && encoded.Size < rawBytes.Length)
                {
                    return (encoded.ToArray(), ext, contentType);
                }
            }
            catch
            {
                // Fallback to original bytes if decode/encode is unsupported
            }

            return (rawBytes, ext, contentType);
        }

        private static string GetLocalCacheLogoPath(string fileName)
        {
            var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            return Path.Combine(localAppData, "StoreFlow", "Assets", fileName);
        }
    }
}
