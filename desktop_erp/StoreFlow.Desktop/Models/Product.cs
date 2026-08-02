using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("products")]
    public class Product : BaseModel
    {
        [PrimaryKey("id", false)]
        public Guid Id { get; set; }

        [Column("name")]
        public string Name { get; set; }

        [Column("pieces_per_carton")]
        public int? PiecesPerCarton { get; set; }

        [Column("price_per_unit")]
        public decimal? PricePerUnit { get; set; }

        [Column("price_per_carton")]
        public decimal? PricePerCarton { get; set; }

        [Column("category_id")]
        public int? CategoryId { get; set; }

        [Column("image_url")]
        public string ImageUrl { get; set; }

        [Column("reference")]
        public string Reference { get; set; }

        [Column("brand")]
        public string Brand { get; set; }

        [Column("barcode")]
        public string Barcode { get; set; }

        [Column("created_at")]
        public DateTime? CreatedAt { get; set; }

        [Column("buying_price")]
        public decimal? BuyingPrice { get; set; }

        [Column("stock_actuel")]
        public int? StockActuel { get; set; }

        [Column("updated_at")]
        public DateTime? UpdatedAt { get; set; }

        [Column("stock_minimum")]
        public int? StockMinimum { get; set; }

        [Column("is_active")]
        public bool? IsActive { get; set; }

        // UI-Specific Properties (Ignored by Supabase)
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string CategoryName { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal? RetailMarginValue { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal? RetailMarginPercent { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal? WholesaleMarginValue { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal? WholesaleMarginPercent { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal? WholesaleCartonTotalPrice { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockStatusColor { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockStatusText { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusIcon { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusText { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusColor { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string PurchaseDisplayName
        {
            get
            {
                var refPart = string.IsNullOrWhiteSpace(Reference) ? "" : $"[{Reference}] - ";
                var brandPart = string.IsNullOrWhiteSpace(Brand) ? "" : $" ({Brand})";
                return $"{refPart}{Name}{brandPart}";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string SearchString => $"{Name} {Reference} {Brand} {Barcode} {PurchaseDisplayName}".ToLower();

        public new event System.ComponentModel.PropertyChangedEventHandler PropertyChanged;
        protected virtual void OnPropertyChanged(string propertyName)
        {
            PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(propertyName));
        }

        private bool _isSelected;
        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsSelected 
        { 
            get => _isSelected; 
            set 
            {
                if (_isSelected != value)
                {
                    _isSelected = value;
                    OnPropertyChanged(nameof(IsSelected));
                }
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockDisplayString
        {
            get
            {
                int currentStock = StockActuel ?? 0;
                if (PiecesPerCarton.HasValue && PiecesPerCarton.Value > 0)
                {
                    int cartons = currentStock / PiecesPerCarton.Value;
                    int pieces = currentStock % PiecesPerCarton.Value;
                    
                    if (cartons > 0 && pieces > 0)
                        return $"{currentStock} ({cartons} carton(s) + {pieces} p)";
                    else if (cartons > 0)
                        return $"{currentStock} ({cartons} carton(s))";
                }
                return currentStock.ToString();
            }
        }
    }
}
