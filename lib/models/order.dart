import 'enums.dart';

class Order {
  final String id;
  final String customerId;
  final String? driverId;
  final String? sellerId;
  final double totalAmount;
  final double paidAmount;
  final OrderStatus status;
  final DateTime createdAt;
  final DateTime? deliveredAt;
  final String? deliveredBy;
  final DateTime? deliveryDate;

  Order({
    required this.id,
    required this.customerId,
    this.driverId,
    this.sellerId,
    required this.totalAmount,
    required this.paidAmount,
    required this.status,
    required this.createdAt,
    this.deliveredAt,
    this.deliveredBy,
    this.deliveryDate,
  });

  factory Order.fromJson(Map<String, dynamic> json) {
    return Order(
      id: json['id'],
      customerId: json['customer_id'],
      driverId: json['driver_id'],
      sellerId: json['seller_id'],
      totalAmount: (json['total_amount'] as num).toDouble(),
      paidAmount: (json['paid_amount'] as num).toDouble(),
      status: OrderStatusExtension.fromMap(json['status']),
      createdAt: DateTime.parse(json['created_at']),
      deliveredAt: json['delivered_at'] != null
          ? DateTime.parse(json['delivered_at'])
          : null,
      deliveredBy: json['delivered_by'],
      deliveryDate: json['delivery_date'] != null
          ? DateTime.parse(json['delivery_date'])
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'customer_id': customerId,
      'driver_id': driverId,
      'seller_id': sellerId,
      'total_amount': totalAmount,
      'paid_amount': paidAmount,
      'status': status.toMap,
      'created_at': createdAt.toUtc().toIso8601String(),
      'delivered_at': deliveredAt?.toUtc().toIso8601String(),
      'delivered_by': deliveredBy,
      'delivery_date': deliveryDate?.toIso8601String(),
    };
  }
}
