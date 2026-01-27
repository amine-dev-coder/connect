class PurchaseItem {
  final String? id;
  final String purchaseId;
  final String productId;
  final String productName; // Denormalized for UI
  final int quantity;
  final double unitPrice;
  final double totalPrice;
  final double? lastPurchasePrice; // For UI alert comparing

  PurchaseItem({
    this.id,
    required this.purchaseId,
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
    this.lastPurchasePrice,
  });

  factory PurchaseItem.fromJson(Map<String, dynamic> json) {
    return PurchaseItem(
      id: json['id'],
      purchaseId: json['purchase_id'] ?? '',
      productId: json['product_id'] ?? '',
      productName: json['products']?['name'] ?? 'Unknown',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0.0,
      totalPrice: (json['total_price'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'purchase_id': purchaseId,
      'product_id': productId,
      'quantity': quantity,
      'unit_price': unitPrice,
      'total_price': totalPrice,
    };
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
