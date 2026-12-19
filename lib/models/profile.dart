import 'enums.dart';

class Profile {
  final String id;
  final String name;
  final String email;
  final String? phone;
  final String? address;
  final int? wilayaId;
  final int? communeId;
  final UserRole role;
  final DateTime createdAt;
  final double totalDebt;

  Profile({
    required this.id,
    required this.name,
    required this.email,
    this.phone,
    this.address,
    this.wilayaId,
    this.communeId,
    required this.role,
    required this.createdAt,
    this.totalDebt = 0.0,
  });

  factory Profile.fromJson(Map<String, dynamic> json) {
    return Profile(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Unknown',
      email: json['email']?.toString() ?? '',
      phone: json['phone']?.toString(),
      address: json['address']?.toString(),
      wilayaId: json['wilaya_id'] != null ? int.tryParse(json['wilaya_id'].toString()) : null,
      communeId: json['commune_id'] != null ? int.tryParse(json['commune_id'].toString()) : null,
      role: UserRoleExtension.fromMap(json['role']?.toString() ?? 'customer'),
      createdAt: json['created_at'] != null 
          ? DateTime.tryParse(json['created_at'].toString()) ?? DateTime.now()
          : DateTime.now(),
      totalDebt: (json['total_debt'] as num? ?? 0.0).toDouble(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'email': email,
      'phone': phone,
      'address': address,
      'wilaya_id': wilayaId,
      'commune_id': communeId,
      'role': role.toMap,
      'created_at': createdAt.toUtc().toIso8601String(),
      'total_debt': totalDebt,
    };
  }
}
