class Product {
  final String id;
  final String name;
  final int piecesPerCarton;
  final double pricePerUnit;
  final double pricePerCarton;
  final int categoryId;
  final String? imageUrl;

  Product({
    required this.id,
    required this.name,
    required this.piecesPerCarton,
    required this.pricePerUnit,
    required this.pricePerCarton,
    required this.categoryId,
    this.imageUrl,
  });

  factory Product.fromJson(Map<String, dynamic> json) {
    return Product(
      id: json['id']?.toString() ?? '',
      name: json['name'] ?? 'Unknown Product',
      piecesPerCarton: (json['pieces_per_carton'] as num?)?.toInt() ?? 0,
      pricePerUnit: (json['price_per_unit'] as num?)?.toDouble() ?? 0.0,
      pricePerCarton: (json['price_per_carton'] as num?)?.toDouble() ?? 0.0,
      categoryId: (json['category_id'] as num?)?.toInt() ?? 0,
      imageUrl: json['image_url'],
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
    };
  }
}
