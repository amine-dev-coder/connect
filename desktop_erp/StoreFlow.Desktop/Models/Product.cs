using System;
using Postgrest.Attributes;
using Postgrest.Models;

namespace StoreFlow.Desktop.Models
{
    [Table("products")]
    public class Product : BaseModel, System.ComponentModel.INotifyPropertyChanged
    {
        [PrimaryKey("id", false)]
        public Guid Id { get; set; }

        [Column("name")]
        public string Name { get; set; } = string.Empty;

        [Column("pieces_per_carton")]
        public int? PiecesPerCarton { get; set; }

        [Column("price_per_unit")]
        public decimal? PricePerUnit { get; set; }

        [Column("price_per_carton")]
        public decimal? PricePerCarton { get; set; }

        [Column("category_id")]
        public int? CategoryId { get; set; }

        [Column("image_url")]
        public string? ImageUrl { get; set; }

        [Column("reference")]
        public string? Reference { get; set; }

        [Column("brand")]
        public string? Brand { get; set; }

        [Column("barcode")]
        public string? Barcode { get; set; }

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
        public string CategoryName { get; set; } = "-";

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
        public string StockStatusColor { get; set; } = string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockStatusText { get; set; } = string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusIcon { get; set; } = string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusText { get; set; } = string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string IsActiveStatusColor { get; set; } = string.Empty;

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

        public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;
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
        public string DisplayDisplay => Name ?? string.Empty;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal FifoQty { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal FifoValue { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public decimal FifoAvgCost { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public int TxItemsCount { get; set; }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool IsActiveFlag => IsActive ?? true;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public bool CanHardDelete => TxItemsCount == 0;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayCategory => string.IsNullOrWhiteSpace(CategoryName) || CategoryName == "-" ? "Sans catégorie" : CategoryName;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayBrand => string.IsNullOrWhiteSpace(Brand) ? "Sans marque" : Brand;

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayMetaLine
        {
            get
            {
                var parts = new System.Collections.Generic.List<string>();
                if (!string.IsNullOrWhiteSpace(Brand)) parts.Add(Brand.Trim());
                if (!string.IsNullOrWhiteSpace(CategoryName) && CategoryName != "-") parts.Add(CategoryName.Trim());
                return parts.Count > 0 ? string.Join("  •  ", parts) : "Non classé";
            }
        }

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayRef => string.IsNullOrWhiteSpace(Reference) ? "—" : Reference.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayBarcode => string.IsNullOrWhiteSpace(Barcode) ? "—" : Barcode.Trim();

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayBuyingPrice => BuyingPrice.HasValue ? $"{BuyingPrice.Value:N2} DA" : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayRetailPrice => PricePerUnit.HasValue ? $"{PricePerUnit.Value:N2} DA" : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayWholesalePrice => PricePerCarton.HasValue ? $"{PricePerCarton.Value:N2} DA" : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayRetailMargin => RetailMarginValue.HasValue
            ? (RetailMarginPercent.HasValue
                ? $"{RetailMarginValue.Value:N2} DA ({RetailMarginPercent.Value:N0}%)"
                : $"{RetailMarginValue.Value:N2} DA")
            : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string DisplayWholesaleMargin => WholesaleMarginValue.HasValue
            ? (WholesaleMarginPercent.HasValue
                ? $"{WholesaleMarginValue.Value:N2} DA ({WholesaleMarginPercent.Value:N0}%)"
                : $"{WholesaleMarginValue.Value:N2} DA")
            : "—";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string RetailMarginColor => RetailMarginValue switch
        {
            > 0 => "#059669",
            < 0 => "#DC2626",
            _ => "#64748B"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string WholesaleMarginColor => WholesaleMarginValue switch
        {
            > 0 => "#059669",
            < 0 => "#DC2626",
            _ => "#64748B"
        };

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockBadgeBackground => (StockActuel ?? 0) <= 0
            ? "#FEE2E2"
            : ((StockActuel ?? 0) <= (StockMinimum ?? 10) ? "#FEF3C7" : "#DCFCE7");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockBadgeBorder => (StockActuel ?? 0) <= 0
            ? "#FECACA"
            : ((StockActuel ?? 0) <= (StockMinimum ?? 10) ? "#FDE68A" : "#BBF7D0");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StockBadgeForeground => (StockActuel ?? 0) <= 0
            ? "#B91C1C"
            : ((StockActuel ?? 0) <= (StockMinimum ?? 10) ? "#B45309" : "#166534");

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeBackground => IsActiveFlag ? "#DCFCE7" : "#F1F5F9";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeBorder => IsActiveFlag ? "#BBF7D0" : "#CBD5E1";

        [Newtonsoft.Json.JsonIgnore]
        [System.Text.Json.Serialization.JsonIgnore]
        public string StatusBadgeForeground => IsActiveFlag ? "#166534" : "#475569";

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
