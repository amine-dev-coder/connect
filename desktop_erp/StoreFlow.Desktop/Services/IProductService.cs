using System.Threading.Tasks;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Services
{
    public interface IProductService
    {
        Task<Product> GetProductByIdAsync(string id);
        Task<bool> UpdateProductAsync(Product product);
        Task<Product> QuickAddProductAsync(string name, string reference, string brand, int piecesPerCarton, decimal buyingPrice, decimal retailPrice, decimal wholesalePrice);
        Task<bool> ProductExistsAsync(string name);
    }
}
