using System;
using System.Threading.Tasks;
using StoreFlow.Desktop.Models;
using Supabase;

namespace StoreFlow.Desktop.Services
{
    public class ProductService : IProductService
    {
        private readonly Client _supabase;

        public ProductService(SupabaseService supabaseService)
        {
            _supabase = supabaseService.Client;
        }

        public async Task<bool> ProductExistsAsync(string name)
        {
            try
            {
                var query = _supabase.From<Product>().Where(x => x.Name == name);
                var response = await query.Get();
                return response.Models.Count > 0;
            }
            catch
            {
                return false;
            }
        }

        public async Task<Product> GetProductByIdAsync(string id)
        {
            if (Guid.TryParse(id, out var guid))
            {
                var response = await _supabase.From<Product>().Where(x => x.Id == guid).Get();
                return response.Models.Count > 0 ? response.Models[0] : null;
            }
            return null;
        }

        public async Task<bool> UpdateProductAsync(Product product)
        {
            try
            {
                var response = await _supabase.From<Product>().Update(product);
                return response.Models.Count > 0;
            }
            catch
            {
                return false;
            }
        }

        public async Task<Product> QuickAddProductAsync(string name, string reference, string brand, int piecesPerCarton, decimal buyingPrice, decimal retailPrice, decimal wholesalePrice)
        {
            var product = new Product
            {
                Id = Guid.NewGuid(),
                Name = name,
                Reference = reference,
                Brand = brand,
                PiecesPerCarton = piecesPerCarton,
                BuyingPrice = buyingPrice,
                PricePerUnit = retailPrice,
                PricePerCarton = wholesalePrice,
                StockActuel = 0,
                StockMinimum = 10,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                UpdatedAt = DateTime.UtcNow
            };

            var response = await _supabase.From<Product>().Insert(product);
            if (response.Models == null || response.Models.Count == 0)
            {
                throw new Exception("L'insertion du produit a échoué.");
            }
            return response.Models[0];
        }
    }
}
