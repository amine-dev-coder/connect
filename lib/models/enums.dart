enum UserRole { customer, driver, admin, supplier }

enum OrderStatus { pending, confirmed, delivering, delivered, cancelled }

extension UserRoleExtension on UserRole {
  String get toMap {
    return toString().split('.').last;
  }

  static UserRole fromMap(String role) {
    return UserRole.values.firstWhere(
      (e) => e.toString().split('.').last == role,
      orElse: () => UserRole.customer,
    );
  }
}

extension OrderStatusExtension on OrderStatus {
  String get toMap {
    return toString().split('.').last;
  }

  static OrderStatus fromMap(String status) {
    return OrderStatus.values.firstWhere(
      (e) => e.toString().split('.').last == status,
      orElse: () => OrderStatus.pending,
    );
  }
}
