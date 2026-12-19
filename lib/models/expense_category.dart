class ExpenseCategory {
  final String id;
  final String name;
  final bool isActive;
  final DateTime? createdAt;

  ExpenseCategory({
    required this.id,
    required this.name,
    this.isActive = true,
    this.createdAt,
  });

  factory ExpenseCategory.fromJson(dynamic jsonMap) {
    try {
      if (jsonMap == null) {
        return ExpenseCategory(id: 'unknown_null', name: 'Erreur (Données nulles)');
      }
      final Map<String, dynamic> json = Map<String, dynamic>.from(jsonMap);
      return ExpenseCategory(
        id: json['id']?.toString() ?? 'fallback-id-${DateTime.now().millisecondsSinceEpoch}',
        name: json['name']?.toString() ?? 'Catégorie sans nom',
        isActive: json['is_active'] == 1 || json['is_active'] == true || json['is_active'] == 'true',
        createdAt: json['created_at'] != null ? DateTime.tryParse(json['created_at'].toString()) : null,
      );
    } catch (e) {
      // Fallback object to prevent UI crash due to malformed data
      return ExpenseCategory(
        id: 'parse_err_${DateTime.now().millisecondsSinceEpoch}',
        name: 'Erreur de lecture',
        isActive: true,
      );
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'is_active': isActive ? 1 : 0, // SQLite boolean format
      'created_at': createdAt?.toIso8601String(),
    };
  }
}
