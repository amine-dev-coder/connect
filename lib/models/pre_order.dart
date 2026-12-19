import 'pre_order_item.dart';

class PreOrder {
  final String id;
  final String type; // 'devis', 'bon_commande', 'avoir_client', 'avoir_fournisseur'
  final String partyId;
  final String partyType; // 'customer', 'supplier'
  final String status; // 'Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé', 'Converti'
  final double totalAmount;
  final double discount;
  final String? notes;
  final DateTime? validUntil;
  final String? convertedTransactionId;
  final DateTime createdAt;
  final String? createdBy;

  // Hydrated / Workspace & Local Sync fields
  final bool visibleToDrivers;
  final bool isSynced;
  final String? partyName;
  final String? partyPhone;
  final String? partyWilaya;
  final String? createdByName;
  final String? createdByRole;
  final String? convertedDocRef;
  final bool canEdit;
  final bool canDelete;
  final int itemsCount;
  final List<PreOrderItem>? items;
  final bool? _serverIsExpired;

  PreOrder({
    required this.id,
    required this.type,
    required this.partyId,
    required this.partyType,
    required this.status,
    required this.totalAmount,
    this.discount = 0.0,
    this.notes,
    this.validUntil,
    this.convertedTransactionId,
    required this.createdAt,
    this.createdBy,
    this.visibleToDrivers = false,
    this.isSynced = true,
    this.partyName,
    this.partyPhone,
    this.partyWilaya,
    this.createdByName,
    this.createdByRole,
    this.convertedDocRef,
    bool? canEdit,
    bool? canDelete,
    this.itemsCount = 0,
    this.items,
    bool? serverIsExpired,
  })  : canEdit = canEdit ?? (status != 'Converti' && (convertedTransactionId == null || convertedTransactionId.isEmpty)),
        canDelete = canDelete ?? (status != 'Converti' && (convertedTransactionId == null || convertedTransactionId.isEmpty)),
        _serverIsExpired = serverIsExpired;

  bool get isConverted =>
      status == 'Converti' || (convertedTransactionId != null && convertedTransactionId!.isNotEmpty);

  bool get isOfflineUnsynced => !isSynced || id.startsWith('offline_');

  String get docPrefix {
    switch (type) {
      case 'devis':
        return '#PRO-';
      case 'bon_commande':
        return '#BC-';
      case 'avoir_client':
        return '#AVR-';
      case 'avoir_fournisseur':
        return '#AVF-';
      default:
        return '#';
    }
  }

  String get docRef {
    final clean = id.replaceAll('-', '');
    final hex = clean.length > 8 ? clean.substring(0, 8) : clean;
    return '$docPrefix${hex.toUpperCase()}';
  }

  /// Date-only expiry aligned with PostgreSQL `Africa/Algiers` (`UTC+1`).
  bool get isExpired {
    if (_serverIsExpired != null) return _serverIsExpired;
    if (validUntil == null) return false;
    if (status != 'Brouillon' && status != 'Envoyé' && status != 'Confirmé') {
      return false;
    }
    final validDz = validUntil!.toUtc().add(const Duration(hours: 1));
    final nowDz = DateTime.now().toUtc().add(const Duration(hours: 1));
    final validDate = DateTime.utc(validDz.year, validDz.month, validDz.day);
    final todayDate = DateTime.utc(nowDz.year, nowDz.month, nowDz.day);
    return validDate.isBefore(todayDate);
  }

  String get formattedValidUntil {
    if (validUntil == null) return '';
    final dz = validUntil!.toUtc().add(const Duration(hours: 1));
    final y = dz.year.toString().padLeft(4, '0');
    final m = dz.month.toString().padLeft(2, '0');
    final d = dz.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  factory PreOrder.fromJson(Map<String, dynamic> json) {
    final rawSync = json['is_synced'];
    final bool synced = rawSync == null
        ? true
        : (rawSync is bool ? rawSync : (rawSync as num).toInt() != 0);

    final rawItems = json['items'];
    List<PreOrderItem>? parsedItems;
    if (rawItems is List) {
      parsedItems = rawItems
          .whereType<Map<String, dynamic>>()
          .map((e) => PreOrderItem.fromJson(e))
          .toList();
    }

    return PreOrder(
      id: (json['id'] ?? '').toString(),
      type: (json['type'] ?? 'devis').toString(),
      partyId: (json['party_id'] ?? '').toString(),
      partyType: (json['party_type'] ?? 'customer').toString(),
      status: (json['status'] ?? 'Brouillon').toString(),
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      discount: (json['discount'] as num?)?.toDouble() ?? 0.0,
      notes: json['notes'] as String?,
      validUntil: json['valid_until'] != null
          ? DateTime.tryParse(json['valid_until'].toString())
          : null,
      convertedTransactionId: json['converted_transaction_id'] as String?,
      createdAt: json['created_at'] != null
          ? (DateTime.tryParse(json['created_at'].toString()) ?? DateTime.now().toUtc())
          : DateTime.now().toUtc(),
      createdBy: json['created_by'] as String?,
      visibleToDrivers: json['visible_to_drivers'] == true,
      isSynced: synced,
      partyName: json['party_name'] as String?,
      partyPhone: json['party_phone'] as String?,
      partyWilaya: json['party_wilaya'] as String?,
      createdByName: json['created_by_name'] as String?,
      createdByRole: json['created_by_role'] as String?,
      convertedDocRef: json['converted_doc_ref'] as String?,
      canEdit: json['can_edit'] as bool?,
      canDelete: json['can_delete'] as bool?,
      itemsCount: (json['items_count'] as num?)?.toInt() ?? (parsedItems?.length ?? 0),
      items: parsedItems,
      serverIsExpired: json['is_expired'] as bool?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'type': type,
      'party_id': partyId,
      'party_type': partyType,
      'status': status,
      'total_amount': totalAmount,
      'discount': discount,
      'notes': notes,
      'valid_until': validUntil?.toUtc().toIso8601String(),
      'converted_transaction_id': convertedTransactionId,
      'created_at': createdAt.toUtc().toIso8601String(),
      'created_by': createdBy,
    };
  }

  factory PreOrder.fromMap(Map<String, dynamic> map) => PreOrder.fromJson(map);
  Map<String, dynamic> toMap() => toJson();
}
