using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Microsoft.Extensions.Logging;
using Newtonsoft.Json.Linq;
using Supabase;
using System.Linq;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class SupabaseService
    {
        private readonly Client _client;
        private readonly Microsoft.Extensions.Logging.ILogger<SupabaseService> _logger;
        private readonly Dictionary<string, bool> _userPermissions = new(StringComparer.OrdinalIgnoreCase);

        public SupabaseService(Microsoft.Extensions.Logging.ILogger<SupabaseService> logger)
        {
            _logger = logger;
            var options = new SupabaseOptions
            {
                AutoConnectRealtime = false
            };

            _client = new Client(Constants.SupabaseUrl, Constants.SupabaseAnonKey, options);
        }

        public Client Client => _client;

        public Models.Profile? CurrentUserProfile { get; private set; }

        public string CurrentUserRole => CurrentUserProfile?.Role?.Trim().ToLowerInvariant() ?? string.Empty;

        public bool IsAdmin => string.Equals(CurrentUserRole, "admin", StringComparison.OrdinalIgnoreCase);

        public bool IsDriver => string.Equals(CurrentUserRole, "driver", StringComparison.OrdinalIgnoreCase);

        public string CurrentPermissionPreset { get; private set; } = string.Empty;

        public IReadOnlyDictionary<string, bool> UserPermissions => _userPermissions;

        public event EventHandler? UserPermissionsChanged;

        public bool HasPermission(string permissionKey)
        {
            if (string.IsNullOrWhiteSpace(permissionKey))
                return false;

            if (CurrentUserProfile?.IsActive == false)
                return false;

            if (IsAdmin)
                return true;

            if (!IsDriver)
                return false;

            return _userPermissions.TryGetValue(permissionKey.Trim(), out var allowed) && allowed;
        }

        public void SetUserPermissions(IDictionary<string, bool>? permissions, string? preset = null)
        {
            _userPermissions.Clear();
            if (permissions != null)
            {
                foreach (var kv in permissions)
                {
                    _userPermissions[kv.Key] = kv.Value;
                }
            }

            if (!string.IsNullOrWhiteSpace(preset))
            {
                CurrentPermissionPreset = preset.Trim().ToLowerInvariant();
            }

            if (!IsAdmin && !HasPermission(DriverPermissionKeys.ProductsViewBuyingPrice))
            {
                (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.MaskBuyingPrice();
            }

            UserPermissionsChanged?.Invoke(this, EventArgs.Empty);
        }

        public async Task RefreshMyPermissionsAsync()
        {
            var userId = _client.Auth.CurrentUser?.Id;
            if (string.IsNullOrWhiteSpace(userId))
            {
                ClearSessionPermissions();
                return;
            }

            if (IsAdmin)
            {
                SetUserPermissions(DriverPermissionKeys.BuildAdminFullPermissions(), "admin_full");
                return;
            }

            if (!IsDriver)
            {
                ClearSessionPermissions();
                return;
            }

            try
            {
                var resp = await _client.Rpc("get_my_driver_permissions", new Dictionary<string, object?>());
                if (resp != null && !string.IsNullOrWhiteSpace(resp.Content))
                {
                    var root = JObject.Parse(resp.Content);
                    var parsed = DriverPermissionService.ParseMyPermissions(root);
                    SetUserPermissions(parsed.Permissions, parsed.Preset);
                    return;
                }
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Failed to fetch granular permissions for user {UserId}", userId);
            }

            if (_userPermissions.Count == 0)
            {
                SetUserPermissions(DriverPermissionKeys.BuildDefaultDriverPermissions(), "standard_driver");
            }
        }

        private void ClearSessionPermissions()
        {
            _userPermissions.Clear();
            CurrentPermissionPreset = string.Empty;
            (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.MaskBuyingPrice();
            UserPermissionsChanged?.Invoke(this, EventArgs.Empty);
        }

        public async Task InitializeAsync()
        {
            await _client.InitializeAsync();
        }

        public string? LastLoginError { get; private set; }

        public async Task<bool> LoginAsync(string email, string password)
        {
            var (success, error) = await LoginWithDetailsAsync(email, password);
            LastLoginError = error;
            return success;
        }

        public async Task<(bool Success, string? ErrorMessage)> LoginWithDetailsAsync(string email, string password)
        {
            LastLoginError = null;
            CurrentUserProfile = null;
            ClearSessionPermissions();
            string cleanEmail = email?.Trim() ?? string.Empty;
            try
            {
                var session = await _client.Auth.SignIn(cleanEmail, password);
                if (session == null)
                {
                    return (false, "Email ou mot de passe incorrect.");
                }
                return (true, null);
            }
            catch (Supabase.Gotrue.Exceptions.GotrueException gex)
            {
                _logger.LogWarning(gex, "Gotrue authentication failure ({Reason})", gex.Reason);
                string friendly = ExtractGotrueErrorMessage(gex);
                LastLoginError = friendly;
                return (false, friendly);
            }
            catch (TaskCanceledException ex)
            {
                _logger.LogWarning(ex, "Login request timed out");
                LastLoginError = "Délai d'attente dépassé lors de la connexion au serveur.";
                return (false, LastLoginError);
            }
            catch (System.Net.Http.HttpRequestException ex)
            {
                _logger.LogWarning(ex, "Network error during login");
                LastLoginError = $"Erreur réseau : {ex.Message}";
                return (false, LastLoginError);
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Unexpected error during login");
                LastLoginError = string.IsNullOrWhiteSpace(ex.Message)
                    ? "Erreur inattendue lors de la connexion."
                    : ex.Message;
                return (false, LastLoginError);
            }
        }

        private static string ExtractGotrueErrorMessage(Supabase.Gotrue.Exceptions.GotrueException gex)
        {
            if (gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.Offline)
                return "Impossible de joindre le serveur d'authentification (Hors-ligne/Réseau).";

            string raw = gex.Message ?? string.Empty;
            string extracted = raw;

            if (!string.IsNullOrWhiteSpace(raw) && raw.TrimStart().StartsWith("{"))
            {
                try
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(raw);
                    var root = doc.RootElement;
                    if (root.TryGetProperty("msg", out var msg) && !string.IsNullOrWhiteSpace(msg.GetString()))
                        extracted = msg.GetString()!;
                    else if (root.TryGetProperty("error_description", out var desc) && !string.IsNullOrWhiteSpace(desc.GetString()))
                        extracted = desc.GetString()!;
                    else if (root.TryGetProperty("message", out var message) && !string.IsNullOrWhiteSpace(message.GetString()))
                        extracted = message.GetString()!;
                }
                catch { }
            }

            if (extracted.Contains("Invalid login credentials", StringComparison.OrdinalIgnoreCase) ||
                gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.UserBadLogin ||
                gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.UserBadEmailAddress ||
                gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.UserBadPassword)
            {
                return "Email ou mot de passe incorrect.";
            }

            if (extracted.Contains("Email not confirmed", StringComparison.OrdinalIgnoreCase) ||
                gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.UserEmailNotConfirmed)
            {
                return "Email non confirmé. Vérifiez votre boîte mail.";
            }

            if (extracted.Contains("rate limit", StringComparison.OrdinalIgnoreCase) ||
                gex.Reason == Supabase.Gotrue.Exceptions.FailureHint.Reason.AdminTokenRequired)
            {
                return $"Authentification refusée : {extracted}";
            }

            return string.IsNullOrWhiteSpace(extracted)
                ? $"Échec de connexion ({gex.Reason})."
                : extracted;
        }

        public async Task LogoutAsync()
        {
            CurrentUserProfile = null;
            LastLoginError = null;
            ClearSessionPermissions();
            (App.AppHost?.Services.GetService(typeof(ICatalogLookupCache)) as ICatalogLookupCache)?.Clear();
            try
            {
                await _client.Auth.SignOut();
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Error while signing out from Supabase Auth.");
            }
        }

        public void Logout()
        {
            _ = LogoutAsync();
        }

        public async Task<(bool IsAllowed, string? ErrorMessage)> VerifyDesktopAccessAsync()
        {
            var userId = _client.Auth.CurrentUser?.Id;
            if (string.IsNullOrWhiteSpace(userId))
            {
                await LogoutAsync();
                return (false, "Impossible de vérifier les permissions de l'utilisateur.");
            }

            var profile = await GetCurrentUserProfileAsync(forceRefresh: true);
            if (profile == null)
            {
                await LogoutAsync();
                return (false, "Profil utilisateur introuvable ou inaccessible.");
            }

            var role = profile.Role?.Trim().ToLowerInvariant();
            if (role != "admin" && role != "driver")
            {
                await LogoutAsync();
                return (false, "Accès refusé. L'application Desktop est réservée aux administrateurs et vendeurs.");
            }

            if (profile.IsActive == false)
            {
                await LogoutAsync();
                return (false, "Ce compte a été désactivé par l'administrateur.");
            }

            return (true, null);
        }

        public async Task<(bool IsAllowed, string? ErrorMessage)> VerifyAdminAccessAsync()
        {
            var (ok, err) = await VerifyDesktopAccessAsync();
            if (!ok) return (false, err);

            if (!IsAdmin)
            {
                await LogoutAsync();
                return (false, "Accès refusé. Droits administrateur requis.");
            }

            return (true, null);
        }

        public async Task<Models.Profile?> GetCurrentUserProfileAsync(bool forceRefresh = false)
        {
            var userId = _client.Auth.CurrentUser?.Id;
            if (string.IsNullOrWhiteSpace(userId))
            {
                CurrentUserProfile = null;
                return null;
            }

            if (!forceRefresh && CurrentUserProfile != null && CurrentUserProfile.Id == userId)
            {
                if (_userPermissions.Count == 0 && (IsAdmin || IsDriver))
                {
                    await RefreshMyPermissionsAsync();
                }
                return CurrentUserProfile;
            }

            try
            {
                var response = await _client.From<Models.Profile>()
                    .Select("id, name, email, role, is_active")
                    .Where(p => p.Id == userId)
                    .Single();

                CurrentUserProfile = response;
                if (CurrentUserProfile != null)
                {
                    await RefreshMyPermissionsAsync();
                }
                return CurrentUserProfile;
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Failed to fetch profile for current user {UserId}", userId);
                return CurrentUserProfile != null && CurrentUserProfile.Id == userId
                    ? CurrentUserProfile
                    : null;
            }
        }

        public string GetCurrentUserDisplayName(Models.Profile? profile = null)
        {
            var resolvedProfile = profile ?? CurrentUserProfile;
            if (!string.IsNullOrWhiteSpace(resolvedProfile?.Name))
            {
                return resolvedProfile.Name.Trim();
            }

            var email = !string.IsNullOrWhiteSpace(resolvedProfile?.Email)
                ? resolvedProfile.Email
                : _client.Auth.CurrentUser?.Email;

            if (!string.IsNullOrWhiteSpace(email))
            {
                var atIndex = email.IndexOf('@');
                var prefix = atIndex > 0 ? email[..atIndex].Trim() : email.Trim();
                if (!string.IsNullOrWhiteSpace(prefix))
                {
                    return prefix;
                }
            }

            return "Administrateur";
        }

        public async Task<string?> GetUserRoleAsync(string userId)
        {
            try
            {
                if (!string.IsNullOrWhiteSpace(userId) && userId == _client.Auth.CurrentUser?.Id)
                {
                    var currentProfile = await GetCurrentUserProfileAsync(forceRefresh: true);
                    return currentProfile?.Role;
                }

                var response = await _client.From<Models.Profile>()
                    .Select("id, name, email, role, is_active")
                    .Where(p => p.Id == userId)
                    .Single();

                return response?.Role;
            }
            catch (Exception)
            {
                return null;
            }
        }

        public async Task<(System.Collections.Generic.List<Models.Product> Items, int TotalCount)> GetProductsAsync(int page = 1, int pageSize = 10, string searchQuery = "", string stockFilter = "Tous", string statusFilter = "Produits actifs")
        {
            Postgrest.Table<Models.Product> queryCount;
            Postgrest.Table<Models.Product> queryData;

            if (statusFilter == "Produits inactifs")
            {
                queryCount = _client.From<Models.Product>().Where(p => p.IsActive == false);
                queryData = _client.From<Models.Product>().Where(p => p.IsActive == false);
            }
            else if (statusFilter == "Tous les produits")
            {
                queryCount = _client.From<Models.Product>().Where(p => p.Id != Guid.Empty);
                queryData = _client.From<Models.Product>().Where(p => p.Id != Guid.Empty);
            }
            else
            {
                queryCount = _client.From<Models.Product>().Where(p => p.IsActive != false);
                queryData = _client.From<Models.Product>().Where(p => p.IsActive != false);
            }

            if (!string.IsNullOrWhiteSpace(searchQuery))
            {
                var search = $"%{searchQuery}%";
                queryCount = queryCount.Filter("name", Postgrest.Constants.Operator.ILike, search);
                queryData = queryData.Filter("name", Postgrest.Constants.Operator.ILike, search);
            }

            if (stockFilter == "Rupture de stock (0)")
            {
                queryCount = queryCount.Filter("stock_actuel", Postgrest.Constants.Operator.Equals, 0);
                queryData = queryData.Filter("stock_actuel", Postgrest.Constants.Operator.Equals, 0);
            }
            else if (stockFilter == "Stock faible (< 10)")
            {
                queryCount = queryCount.Filter("stock_actuel", Postgrest.Constants.Operator.GreaterThan, 0)
                                       .Filter("stock_actuel", Postgrest.Constants.Operator.LessThan, 10);
                queryData = queryData.Filter("stock_actuel", Postgrest.Constants.Operator.GreaterThan, 0)
                                      .Filter("stock_actuel", Postgrest.Constants.Operator.LessThan, 10);
            }
            else if (stockFilter == "En stock (> 0)")
            {
                queryCount = queryCount.Filter("stock_actuel", Postgrest.Constants.Operator.GreaterThan, 0);
                queryData = queryData.Filter("stock_actuel", Postgrest.Constants.Operator.GreaterThan, 0);
            }

            // Get total count
            int totalCount = await queryCount.Count(Postgrest.Constants.CountType.Exact);

            // Fetch paginated data
            int from = (page - 1) * pageSize;
            int to = from + pageSize - 1;
            var response = await queryData.Range(from, to).Get();

            return (response.Models, totalCount);
        }

        public async Task<System.Collections.Generic.List<Models.Category>> GetCategoriesAsync()
        {
            var response = await _client.From<Models.Category>().Get();
            return response.Models;
        }

        public async Task<Models.Product> CreateProductAsync(Models.Product product)
        {
            var response = await _client.From<Models.Product>().Insert(product);
            return response.Models.FirstOrDefault();
        }

        public async Task<Models.Product> UpdateProductAsync(Models.Product product)
        {
            var response = await _client.From<Models.Product>().Update(product);
            return response.Models.FirstOrDefault();
        }

        public async Task DeleteProductAsync(Guid id)
        {
            await _client.From<Models.Product>()
                         .Where(p => p.Id == id)
                         .Set(p => p.IsActive, false)
                         .Update();
        }
    }
}
