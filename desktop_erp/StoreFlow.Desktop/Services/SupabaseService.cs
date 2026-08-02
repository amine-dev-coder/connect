using System;
using System.Threading.Tasks;
using Supabase;
using System.Linq;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.Services
{
    public class SupabaseService
    {
        private readonly Client _client;
        private readonly Microsoft.Extensions.Logging.ILogger<SupabaseService> _logger;

        public SupabaseService(Microsoft.Extensions.Logging.ILogger<SupabaseService> logger)
        {
            _logger = logger;
            var options = new SupabaseOptions
            {
                AutoConnectRealtime = true
            };

            _client = new Client(Constants.SupabaseUrl, Constants.SupabaseAnonKey, options);
        }

        public Client Client => _client;

        public async Task InitializeAsync()
        {
            await _client.InitializeAsync();
        }

        public async Task<bool> LoginAsync(string email, string password)
        {
            try
            {
                var session = await _client.Auth.SignIn(email, password);
                return session != null;
            }
            catch (Exception)
            {
                return false;
            }
        }

        public void Logout()
        {
            _client.Auth.SignOut();
        }

        public async Task<string?> GetUserRoleAsync(string userId)
        {
            try
            {
                var response = await _client.From<Models.Profile>()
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
                queryCount = _client.From<Models.Product>().Where(p => p.IsActive == true);
                queryData = _client.From<Models.Product>().Where(p => p.IsActive == true);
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
