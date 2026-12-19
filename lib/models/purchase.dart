class PurchaseItem {
  final String? id;
  final String purchaseId;
  final String productId;
  final String productName;
  final int quantity;
  final double unitPrice; // Gross Price per unit
  final double discount; // Real Price per unit (Net)
  final double totalPrice; // Net Total (quantity * discount)
  final double resalePrice;
  final double discountPercent;
  final double? lastPurchasePrice;
  final String? reference;
  final String? brand;

  PurchaseItem({
    this.id,
    required this.purchaseId,
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.discount,
    required this.totalPrice,
    required this.resalePrice,
    this.discountPercent = 0.0,
    this.lastPurchasePrice,
    this.reference,
    this.brand,
  });

  factory PurchaseItem.fromJson(Map<String, dynamic> json) {
    return PurchaseItem(
      id: json['id'],
      purchaseId: json['purchase_id'] ?? '',
      productId: json['product_id'] ?? '',
      productName: json['products']?['name'] ?? 'Unknown',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0.0,
      discount:
          (json['discount'] as num?)?.toDouble() ??
          (json['unit_price'] as num?)?.toDouble() ??
          0.0,
      totalPrice: (json['total_price'] as num?)?.toDouble() ?? 0.0,
      resalePrice: (json['resale_price'] as num?)?.toDouble() ?? 0.0,
      discountPercent: (json['discount_percent'] as num?)?.toDouble() ?? 0.0,
      lastPurchasePrice: (json['last_purchase_price'] as num?)?.toDouble(),
      reference: json['products']?['reference'],
      brand: json['products']?['brand'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'purchase_id': purchaseId,
      'product_id': productId,
      'quantity': quantity,
      'unit_price': unitPrice,
      'discount': discount, // This is the real price
      'total_price': totalPrice,
      'resale_price': resalePrice,
      'discount_percent': discountPercent,
      'last_purchase_price': lastPurchasePrice,
    };
  }

  PurchaseItem copyWith({
    String? id,
    String? purchaseId,
    String? productId,
    String? productName,
    int? quantity,
    double? unitPrice,
    double? discount,
    double? totalPrice,
    double? resalePrice,
    double? discountPercent,
    double? lastPurchasePrice,
    String? reference,
    String? brand,
  }) {
    return PurchaseItem(
      id: id ?? this.id,
      purchaseId: purchaseId ?? this.purchaseId,
      productId: productId ?? this.productId,
      productName: productName ?? this.productName,
      quantity: quantity ?? this.quantity,
      unitPrice: unitPrice ?? this.unitPrice,
      discount: discount ?? this.discount,
      totalPrice: totalPrice ?? this.totalPrice,
      resalePrice: resalePrice ?? this.resalePrice,
      discountPercent: discountPercent ?? this.discountPercent,
      lastPurchasePrice: lastPurchasePrice ?? this.lastPurchasePrice,
      reference: reference ?? this.reference,
      brand: brand ?? this.brand,
    );
  }
}

class Purchase {
  final String id;
  final String supplierId;
  final String driverId;
  final double totalAmount;
  final double paidAmount;
  final DateTime purchaseDate;
  final List<PurchaseItem> items;

  Purchase({
    required this.id,
    required this.supplierId,
    required this.driverId,
    required this.totalAmount,
    this.paidAmount = 0.0,
    required this.purchaseDate,
    this.items = const [],
  });
}
