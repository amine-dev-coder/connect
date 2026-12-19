class PreOrderItem {
  final String? id;
  final String preOrderId;
  final String? productId;
  final String name; 
  final String? productBrand;
  final String? productReference;
  final double quantity;
  final double unitPrice;
  final double discountPercent;
  final double totalPrice;

  PreOrderItem({
    this.id,
    required this.preOrderId,
    this.productId,
    required this.name,
    this.productBrand,
    this.productReference,
    required this.quantity,
    required this.unitPrice,
    this.discountPercent = 0.0,
    required this.totalPrice,
  });

  factory PreOrderItem.fromJson(Map<String, dynamic> json) {
    return PreOrderItem(
      id: json['id']?.toString(),
      preOrderId: (json['pre_order_id'] ?? '').toString(),
      productId: json['product_id']?.toString(),
      name: (json['product_name'] ?? '').toString(),
      productBrand: json['product_brand'] as String?,
      productReference: json['product_reference'] as String?,
      quantity: (json['quantity'] as num?)?.toDouble() ?? 0.0,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0.0,
      discountPercent: (json['discount_percent'] as num?)?.toDouble() ?? 0.0,
      totalPrice: (json['total_price'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      'pre_order_id': preOrderId,
      'product_id': productId,
      'product_name': name,
      'product_brand': productBrand,
      'product_reference': productReference,
      'quantity': quantity,
      'unit_price': unitPrice,
      'discount_percent': discountPercent,
      'total_price': totalPrice,
    };
  }
  
  factory PreOrderItem.fromMap(Map<String, dynamic> map) => PreOrderItem.fromJson(map);
  Map<String, dynamic> toMap() => toJson();
}
