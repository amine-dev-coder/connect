class Product {
  final String id;
  final String name;
  final int piecesPerCarton;
  final double pricePerUnit;
  final double pricePerCarton;
  final int? categoryId;
  final String? imageUrl;
  final String? reference;
  final String? brand;
  final String? barcode;
  final double? buyingPrice;
  final double? stockActuel;
  final int? stockMinimum;
  final bool? isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Product({
    required this.id,
    required this.name,
    required this.piecesPerCarton,
    required this.pricePerUnit,
    required this.pricePerCarton,
    this.categoryId,
    this.imageUrl,
    this.reference,
    this.brand,
    this.barcode,
    this.buyingPrice,
    this.stockActuel,
    this.stockMinimum,
    this.isActive,
    this.createdAt,
    this.updatedAt,
  });

  double get effectiveStock => stockActuel ?? 0.0;
  int get effectiveMinStock => stockMinimum ?? 10;
  bool get isOutOfStock => effectiveStock <= 0;
  bool get isLowStock => !isOutOfStock && effectiveStock <= effectiveMinStock;

  factory Product.fromJson(Map<String, dynamic> json) {
    final rawActive = json['is_active'];
    final bool parsedActive = rawActive == null
        ? true
        : (rawActive == true || rawActive == 1 || rawActive == 'true');
    return Product(
      id: json['id']?.toString() ?? '',
      name: json['name'] ?? 'Unknown Product',
      piecesPerCarton: (json['pieces_per_carton'] as num?)?.toInt() ?? 0,
      pricePerUnit: (json['price_per_unit'] as num?)?.toDouble() ?? 0.0,
      pricePerCarton: (json['price_per_carton'] as num?)?.toDouble() ?? 0.0,
      categoryId: (json['category_id'] as num?)?.toInt(),
      imageUrl: json['image_url'],
      reference: json['reference'],
      brand: json['brand'],
      barcode: json['barcode'],
      buyingPrice: (json['buying_price'] as num?)?.toDouble() ?? 0.0,
      stockActuel: (json['stock_actuel'] as num?)?.toDouble() ?? 0.0,
      stockMinimum: (json['stock_minimum'] as num?)?.toInt() ?? 10,
      isActive: parsedActive,
      createdAt: json['created_at'] != null ? DateTime.tryParse(json['created_at']) : null,
      updatedAt: json['updated_at'] != null ? DateTime.tryParse(json['updated_at']) : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'pieces_per_carton': piecesPerCarton,
      'price_per_unit': pricePerUnit,
      'price_per_carton': pricePerCarton,
      'category_id': categoryId,
      'image_url': imageUrl,
      'reference': reference,
      'brand': brand,
      'barcode': barcode,
      'buying_price': buyingPrice,
      'stock_actuel': stockActuel?.toInt(),
      'stock_minimum': stockMinimum ?? 10,
      'is_active': (isActive ?? true) ? 1 : 0,
      'created_at': createdAt?.toUtc().toIso8601String(),
      'updated_at': updatedAt?.toUtc().toIso8601String(),
    };
  }

  /// Supabase PostgreSQL payload: native bool `is_active` and never overwrites
  /// `stock_actuel` on updates (all stock mutations must flow through FIFO).
  Map<String, dynamic> toSupabaseMap({bool includeInitialZeroStock = false}) {
    final map = <String, dynamic>{
      'id': id,
      'name': name,
      'pieces_per_carton': piecesPerCarton,
      'price_per_unit': pricePerUnit,
      'price_per_carton': pricePerCarton,
      'category_id': categoryId,
      'image_url': imageUrl,
      'reference': reference,
      'brand': brand,
      'barcode': barcode,
      'buying_price': buyingPrice,
      'stock_minimum': stockMinimum ?? 10,
      'is_active': isActive ?? true,
      'updated_at': (updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
    };
    if (includeInitialZeroStock) {
      map['stock_actuel'] = 0;
      map['created_at'] =
          (createdAt ?? DateTime.now()).toUtc().toIso8601String();
    }
    return map;
  }
}
