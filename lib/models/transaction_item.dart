class TransactionItem {
  final String? id;
  final String transactionId;
  final String productId;
  final String name; // maps to product_name
  final int quantity;
  final double unitPrice;
  final double totalPrice;
  final double? discount; // maps to discount_percent
  final String? productBrand;
  final String? productReference;
  final double returnedQuantity;

  TransactionItem({
    this.id,
    required this.transactionId,
    required this.productId,
    required this.name,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
    this.discount = 0.0,
    this.productBrand,
    this.productReference,
    this.returnedQuantity = 0.0,
  });

  Map<String, dynamic> toJson() {
    return {
      'transaction_id': transactionId,
      'product_id': productId,
      'product_name': name,
      'quantity': quantity,
      'unit_price': unitPrice,
      'total_price': totalPrice,
      'discount_percent': discount ?? 0.0,
      'product_brand': productBrand,
      'product_reference': productReference,
      'returned_quantity': returnedQuantity,
    };
  }
}
