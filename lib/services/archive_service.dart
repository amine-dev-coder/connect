import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'persistent_cache_service.dart';

double _toDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0.0;
}

int _toInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

String? _cleanNullable(dynamic value) {
  if (value == null) return null;
  final s = value.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.isEmpty ? null : s;
}

String _toDzDateStr(DateTime dt) {
  final dz = dt.toUtc().add(const Duration(hours: 1));
  final y = dz.year.toString().padLeft(4, '0');
  final m = dz.month.toString().padLeft(2, '0');
  final d = dz.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

class ArchiveSummary {
  final int activeCount;
  final double activeVolume;
  final int cancelledCount;
  final int internalCount;

  const ArchiveSummary({
    this.activeCount = 0,
    this.activeVolume = 0.0,
    this.cancelledCount = 0,
    this.internalCount = 0,
  });

  factory ArchiveSummary.fromJson(Map<String, dynamic> json) {
    return ArchiveSummary(
      activeCount: _toInt(json['active_count']),
      activeVolume: _toDouble(json['active_volume']),
      cancelledCount: _toInt(json['cancelled_count']),
      internalCount: _toInt(json['internal_count']),
    );
  }
}

class ArchiveOperatorItem {
  final String id;
  final String name;
  final String role;

  const ArchiveOperatorItem({
    required this.id,
    required this.name,
    required this.role,
  });

  factory ArchiveOperatorItem.fromJson(Map<String, dynamic> json) {
    return ArchiveOperatorItem(
      id: json['id']?.toString() ?? '',
      name: _cleanNullable(json['name']) ?? 'Opérateur',
      role: json['role']?.toString() ?? 'driver',
    );
  }
}

class ArchiveEntryItem {
  final String id;
  final String entryTable;
  final String docKind;
  final String rawCategory;
  final String? source;
  final String docRef;
  final String partyName;
  final String? partyPhone;
  final String? partyType;
  final String? operatorId;
  final String operatorName;
  final double totalAmount;
  final double amountPaid;
  final double debtBefore;
  final double debtAfter;
  final String paymentMethod;
  final String? parentTransactionId;
  final String? parentDocRef;
  final String? registerLabel;
  final String? notes;
  final bool isCancelled;
  final String? cancellationReason;
  final bool isInternal;
  final bool isPrintable;
  final String? statusLabel;
  final DateTime createdAt;

  const ArchiveEntryItem({
    required this.id,
    required this.entryTable,
    required this.docKind,
    required this.rawCategory,
    this.source,
    required this.docRef,
    required this.partyName,
    this.partyPhone,
    this.partyType,
    this.operatorId,
    required this.operatorName,
    required this.totalAmount,
    required this.amountPaid,
    required this.debtBefore,
    required this.debtAfter,
    required this.paymentMethod,
    this.parentTransactionId,
    this.parentDocRef,
    this.registerLabel,
    this.notes,
    required this.isCancelled,
    this.cancellationReason,
    required this.isInternal,
    required this.isPrintable,
    this.statusLabel,
    required this.createdAt,
  });

  bool get isNegativeAmount =>
      docKind == 'sale_return' ||
      docKind == 'purchase_return' ||
      docKind == 'expense' ||
      (docKind == 'stock_adjustment' && rawCategory == 'expense') ||
      (docKind == 'internal_fifo' && rawCategory == 'expense');

  bool get isDebtPaymentOnly =>
      docKind == 'customer_payment' || docKind == 'supplier_payment';

  bool get isSupplierDoc =>
      partyType == 'supplier' ||
      docKind == 'purchase' ||
      docKind == 'purchase_return' ||
      docKind == 'supplier_payment' ||
      docKind == 'bon_commande';

  bool get isReturnDoc =>
      docKind == 'sale_return' || docKind == 'purchase_return';

  bool get isPreOrderDoc => entryTable == 'pre_order';

  String get frenchTypeLabel {
    switch (docKind) {
      case 'sale':
        if (source == 'direct_sale') return 'Vente Directe';
        if (source == 'devis') return 'Vente (Devis)';
        if (source == 'desktop_sale') return 'Vente Bureau';
        return 'Vente Livraison';
      case 'purchase':
        return 'Achat Fournisseur';
      case 'sale_return':
        return 'Avoir Client';
      case 'purchase_return':
        return 'Avoir Fournisseur';
      case 'customer_payment':
        final isExcl = source == 'exclusive_payment';
        if (isExcl) {
          return parentDocRef != null
              ? 'Encaissement • Exclusif $parentDocRef'
              : 'Encaissement • Exclusif';
        }
        return 'Encaissement • FIFO';
      case 'supplier_payment':
        final isExcl = source == 'exclusive_payment';
        if (isExcl) {
          return parentDocRef != null
              ? 'Règlement Four. • Exclusif $parentDocRef'
              : 'Règlement Four. • Exclusif';
        }
        return 'Règlement Four. • FIFO';
      case 'stock_adjustment':
        return rawCategory == 'income'
            ? 'Ajustement Stock (+)'
            : 'Ajustement Stock (-)';
      case 'expense':
        return 'Dépense Caisse';
      case 'internal_fifo':
        return source == 'return_variance'
            ? 'Écart Avoir FIFO'
            : 'Régularisation FIFO';
      case 'devis':
        return statusLabel != null && statusLabel!.isNotEmpty
            ? 'Devis ($statusLabel)'
            : 'Facture Proforma';
      case 'bon_commande':
        return statusLabel != null && statusLabel!.isNotEmpty
            ? 'Bon de Cmd ($statusLabel)'
            : 'Bon de Commande';
      default:
        return 'Opération';
    }
  }

  String get allocationReceiptLabel {
    if (!isDebtPaymentOnly) return '';
    if (source == 'exclusive_payment') {
      return parentDocRef != null
          ? 'Exclusif ($parentDocRef)'
          : 'Paiement Exclusif (PE)';
    }
    return 'Automatique (FIFO)';
  }

  factory ArchiveEntryItem.fromJson(Map<String, dynamic> json) {
    final parsedDate = DateTime.tryParse(json['created_at']?.toString() ?? '');
    return ArchiveEntryItem(
      id: json['id']?.toString() ?? '',
      entryTable: json['entry_table']?.toString() ?? 'transaction',
      docKind: json['doc_kind']?.toString() ?? 'sale',
      rawCategory: json['raw_category']?.toString() ?? 'sale',
      source: _cleanNullable(json['source']),
      docRef: json['doc_ref']?.toString() ?? '',
      partyName: _cleanNullable(json['party_name']) ?? 'Opération interne',
      partyPhone: _cleanNullable(json['party_phone']),
      partyType: _cleanNullable(json['party_type']),
      operatorId: json['operator_id']?.toString(),
      operatorName: _cleanNullable(json['operator_name']) ?? 'Système',
      totalAmount: _toDouble(json['total_amount']),
      amountPaid: _toDouble(json['amount_paid']),
      debtBefore: _toDouble(json['debt_before']),
      debtAfter: _toDouble(json['debt_after']),
      paymentMethod: _cleanNullable(json['payment_method']) ?? 'Espèces',
      parentTransactionId: json['parent_transaction_id']?.toString(),
      parentDocRef: _cleanNullable(json['parent_doc_ref']),
      registerLabel: _cleanNullable(json['register_label']),
      notes: _cleanNullable(json['notes']),
      isCancelled: json['is_cancelled'] == true,
      cancellationReason: _cleanNullable(json['cancellation_reason']),
      isInternal: json['is_internal'] == true,
      isPrintable: json['is_printable'] == true,
      statusLabel: _cleanNullable(json['status_label']),
      createdAt: (parsedDate ?? DateTime.now()).toLocal(),
    );
  }
}

class ArchiveWorkspaceResult {
  final ArchiveSummary summary;
  final int totalCount;
  final List<ArchiveEntryItem> items;
  final List<ArchiveOperatorItem> operators;
  final bool fromCache;

  const ArchiveWorkspaceResult({
    required this.summary,
    required this.totalCount,
    required this.items,
    required this.operators,
    this.fromCache = false,
  });

  factory ArchiveWorkspaceResult.fromJson(
    Map<String, dynamic> json, {
    bool fromCache = false,
  }) {
    final summaryMap = json['summary'] is Map
        ? Map<String, dynamic>.from(json['summary'] as Map)
        : <String, dynamic>{};
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    final rawOperators = json['operators'] as List<dynamic>? ?? const [];

    return ArchiveWorkspaceResult(
      summary: ArchiveSummary.fromJson(summaryMap),
      totalCount: _toInt(json['total_count']),
      items: rawItems
          .whereType<Map>()
          .map((e) => ArchiveEntryItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      operators: rawOperators
          .whereType<Map>()
          .map(
            (e) => ArchiveOperatorItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      fromCache: fromCache,
    );
  }
}

class ArchiveDetailLineItem {
  final String productName;
  final String? productBrand;
  final String? productReference;
  final double quantity;
  final double returnedQuantity;
  final double unitPrice;
  final double discountPercent;
  final double totalPrice;

  const ArchiveDetailLineItem({
    required this.productName,
    this.productBrand,
    this.productReference,
    required this.quantity,
    required this.returnedQuantity,
    required this.unitPrice,
    required this.discountPercent,
    required this.totalPrice,
  });

  Map<String, dynamic> toReceiptItemMap() {
    final discountAmt = discountPercent > 0
        ? (unitPrice * (discountPercent / 100.0) * quantity)
        : 0.0;
    return {
      'product_name': productName,
      'quantity': quantity,
      'unit_price': unitPrice,
      'discount': discountAmt,
      'total_price': totalPrice,
    };
  }

  factory ArchiveDetailLineItem.fromJson(Map<String, dynamic> json) {
    return ArchiveDetailLineItem(
      productName: _cleanNullable(json['product_name']) ?? 'Article',
      productBrand: _cleanNullable(json['product_brand']),
      productReference: _cleanNullable(json['product_reference']),
      quantity: _toDouble(json['quantity']),
      returnedQuantity: _toDouble(json['returned_quantity']),
      unitPrice: _toDouble(json['unit_price']),
      discountPercent: _toDouble(json['discount_percent']),
      totalPrice: _toDouble(json['total_price']),
    );
  }
}

class ArchiveEntryDetailsResult {
  final double discount;
  final DateTime? validUntil;
  final List<ArchiveDetailLineItem> items;

  const ArchiveEntryDetailsResult({
    required this.discount,
    this.validUntil,
    required this.items,
  });

  factory ArchiveEntryDetailsResult.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return ArchiveEntryDetailsResult(
      discount: _toDouble(json['discount']),
      validUntil: json['valid_until'] != null
          ? DateTime.tryParse(json['valid_until'].toString())?.toLocal()
          : null,
      items: rawItems
          .whereType<Map>()
          .map(
            (e) => ArchiveDetailLineItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
    );
  }
}

class ArchiveService {
  final SupabaseClient _supabase = Supabase.instance.client;
  final PersistentCacheService _persistentCache = PersistentCacheService();

  static final ArchiveService _instance = ArchiveService._internal();
  factory ArchiveService() => _instance;
  ArchiveService._internal();

  static const int defaultPageSize = 40;
  static const String _cacheKey = 'institution_archive_workspace_v1';

  Future<ArchiveWorkspaceResult?> getCachedWorkspace() async {
    try {
      final cached = await _persistentCache.getCache(_cacheKey);
      if (cached is Map) {
        return ArchiveWorkspaceResult.fromJson(
          Map<String, dynamic>.from(cached),
          fromCache: true,
        );
      }
    } catch (e) {
      debugPrint('Error reading cached archive workspace: $e');
    }
    return null;
  }

  Future<ArchiveWorkspaceResult> getArchiveWorkspace({
    String category = 'all',
    String? operatorId,
    DateTime? startDate,
    DateTime? endDate,
    String? search,
    bool includeCancelled = false,
    bool includeInternal = false,
    int page = 1,
    int pageSize = defaultPageSize,
  }) async {
    final trimmedSearch = search?.trim();
    final response = await _supabase
        .rpc(
          'get_institution_archive_workspace',
          params: {
            'p_category': category,
            'p_operator_id': (operatorId == null || operatorId == 'all')
                ? null
                : operatorId,
            'p_start_date': startDate != null ? _toDzDateStr(startDate) : null,
            'p_end_date': endDate != null ? _toDzDateStr(endDate) : null,
            'p_search': (trimmedSearch == null || trimmedSearch.isEmpty)
                ? null
                : trimmedSearch,
            'p_include_cancelled': includeCancelled,
            'p_include_internal': includeInternal,
            'p_page': page,
            'p_page_size': pageSize,
          },
        )
        .timeout(const Duration(seconds: 12));

    if (response is! Map) {
      throw Exception('Réponse archive institutionnelle invalide.');
    }

    final map = Map<String, dynamic>.from(response);
    final result = ArchiveWorkspaceResult.fromJson(map);

    final isDefault =
        page == 1 &&
        category == 'all' &&
        (operatorId == null || operatorId == 'all') &&
        startDate == null &&
        endDate == null &&
        (trimmedSearch == null || trimmedSearch.isEmpty) &&
        !includeCancelled &&
        !includeInternal;
    if (isDefault) {
      await _persistentCache.setCache(_cacheKey, map);
    }

    return result;
  }

  Future<ArchiveEntryDetailsResult> getEntryDetails({
    required String entryId,
    required String entryTable,
  }) async {
    final response = await _supabase
        .rpc(
          'get_archive_entry_details',
          params: {
            'p_entry_id': entryId,
            'p_entry_table': entryTable,
          },
        )
        .timeout(const Duration(seconds: 10));

    if (response is! Map) {
      throw Exception('Impossible de charger le détail de l\'opération.');
    }

    return ArchiveEntryDetailsResult.fromJson(
      Map<String, dynamic>.from(response),
    );
  }
}
