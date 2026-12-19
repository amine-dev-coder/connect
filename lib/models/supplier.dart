class Supplier {
  final String id;
  final String name;
  final String? phone;
  final String? address;
  final double totalDebt;
  final String? contactName;
  final String? rc;
  final String? nif;
  final String role; // Needed since it now shares profiles

  Supplier({
    required this.id,
    required this.name,
    this.phone,
    this.address,
    this.totalDebt = 0.0,
    this.contactName,
    this.rc,
    this.nif,
    this.role = 'supplier',
  });

  factory Supplier.fromJson(Map<String, dynamic> json) {
    return Supplier(
      id: json['id']?.toString() ?? '',
      name: json['name'] ?? '',
      phone: json['phone'],
      address: json['address'],
      totalDebt: (json['total_debt'] as num? ?? 0.0).toDouble(),
      contactName: json['contact_name'],
      rc: json['rc'],
      nif: json['nif'],
      role: json['role'] ?? 'supplier',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'phone': phone,
      'address': address,
      'total_debt': totalDebt,
      'contact_name': contactName,
      'rc': rc,
      'nif': nif,
      'role': role,
    };
  }
}
