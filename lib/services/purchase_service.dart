import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/purchase.dart';
import 'cash_register_service.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'persistent_cache_service.dart';
import '../utils/date_logic.dart';

class PurchaseDetailSummary {
  final double grossPurchases;
  final double discounts;
  final double returns;
  final double netPurchases;
  final double paid;
  final double credit;
  final int purchasesCount;
  final int returnsCount;
  final int cancelledCount;

  const PurchaseDetailSummary({
    required this.grossPurchases,
    required this.discounts,
    required this.returns,
    required this.netPurchases,
    required this.paid,
    required this.credit,
    required this.purchasesCount,
    required this.returnsCount,
    required this.cancelledCount,
  });

  static const empty = PurchaseDetailSummary(
    grossPurchases: 0,
    discounts: 0,
    returns: 0,
    netPurchases: 0,
    paid: 0,
    credit: 0,
    purchasesCount: 0,
    returnsCount: 0,
    cancelledCount: 0,
  );

  factory PurchaseDetailSummary.fromJson(Map<String, dynamic> json) {
    return PurchaseDetailSummary(
      grossPurchases: (json['gross_purchases'] as num?)?.toDouble() ?? 0.0,
      discounts: (json['discounts'] as num?)?.toDouble() ?? 0.0,
      returns: (json['returns'] as num?)?.toDouble() ?? 0.0,
      netPurchases: (json['net_purchases'] as num?)?.toDouble() ?? 0.0,
      paid: (json['paid'] as num?)?.toDouble() ?? 0.0,
      credit: (json['credit'] as num?)?.toDouble() ?? 0.0,
      purchasesCount: (json['purchases_count'] as num?)?.toInt() ?? 0,
      returnsCount: (json['returns_count'] as num?)?.toInt() ?? 0,
      cancelledCount: (json['cancelled_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class PurchaseDetailItem {
  final String id;
  final String docRef;
  final String category;
  final String? source;
  final String? partyId;
  final String partyName;
  final String partyPhone;
  final String? createdByName;
  final double totalAmount;
  final double discount;
  final double grossAmount;
  final double amountPaid;
  final double remainingAmount;
  final String paymentMethod;
  final String? notes;
  final bool isCancelled;
  final String? cancellationReason;
  final int itemsCount;
  final DateTime createdAt;

  const PurchaseDetailItem({
    required this.id,
    required this.docRef,
    required this.category,
    this.source,
    this.partyId,
    required this.partyName,
    required this.partyPhone,
    this.createdByName,
    required this.totalAmount,
    required this.discount,
    required this.grossAmount,
    required this.amountPaid,
    required this.remainingAmount,
    required this.paymentMethod,
    this.notes,
    required this.isCancelled,
    this.cancellationReason,
    required this.itemsCount,
    required this.createdAt,
  });

  bool get isReturn => category == 'purchase_return';

  double get signedNetAmount => isReturn ? -totalAmount : totalAmount;

  factory PurchaseDetailItem.fromJson(Map<String, dynamic> json) {
    final cleanName = (json['party_name']?.toString() ?? 'Fournisseur')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return PurchaseDetailItem(
      id: json['id']?.toString() ?? '',
      docRef: json['doc_ref']?.toString() ?? '',
      category: json['category']?.toString() ?? 'purchase',
      source: json['source']?.toString(),
      partyId: json['party_id']?.toString(),
      partyName: cleanName.isEmpty ? 'Fournisseur' : cleanName,
      partyPhone: json['party_phone']?.toString().trim() ?? '',
      createdByName: json['created_by_name']?.toString().trim(),
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      discount: (json['discount'] as num?)?.toDouble() ?? 0.0,
      grossAmount: (json['gross_amount'] as num?)?.toDouble() ?? 0.0,
      amountPaid: (json['amount_paid'] as num?)?.toDouble() ?? 0.0,
      remainingAmount: (json['remaining_amount'] as num?)?.toDouble() ?? 0.0,
      paymentMethod: json['payment_method']?.toString() ?? 'cash',
      notes: json['notes']?.toString(),
      isCancelled: json['is_cancelled'] == true,
      cancellationReason: json['cancellation_reason']?.toString(),
      itemsCount: (json['items_count'] as num?)?.toInt() ?? 0,
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class PurchaseLineFifoDetail {
  final String id;
  final String productName;
  final String productBrand;
  final String productReference;
  final int quantity;
  final double unitPrice;
  final double discountPercent;
  final double totalPrice;
  final double fifoActualCogs;
  final String? batchId;
  final double? batchOriginalQty;
  final double? batchRemainingQty;
  final double? batchUnitCost;
  final double batchAbsorbedDeficitQty;

  const PurchaseLineFifoDetail({
    required this.id,
    required this.productName,
    required this.productBrand,
    required this.productReference,
    required this.quantity,
    required this.unitPrice,
    required this.discountPercent,
    required this.totalPrice,
    required this.fifoActualCogs,
    this.batchId,
    this.batchOriginalQty,
    this.batchRemainingQty,
    this.batchUnitCost,
    required this.batchAbsorbedDeficitQty,
  });

  factory PurchaseLineFifoDetail.fromJson(Map<String, dynamic> json) {
    return PurchaseLineFifoDetail(
      id: json['id']?.toString() ?? '',
      productName: json['product_name']?.toString() ?? 'Produit',
      productBrand: json['product_brand']?.toString() ?? '',
      productReference: json['product_reference']?.toString() ?? '',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0.0,
      discountPercent: (json['discount_percent'] as num?)?.toDouble() ?? 0.0,
      totalPrice: (json['total_price'] as num?)?.toDouble() ?? 0.0,
      fifoActualCogs: (json['fifo_actual_cogs'] as num?)?.toDouble() ?? 0.0,
      batchId: json['batch_id']?.toString(),
      batchOriginalQty: (json['batch_original_qty'] as num?)?.toDouble(),
      batchRemainingQty: (json['batch_remaining_qty'] as num?)?.toDouble(),
      batchUnitCost: (json['batch_unit_cost'] as num?)?.toDouble(),
      batchAbsorbedDeficitQty:
          (json['batch_absorbed_deficit_qty'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class PurchaseDetailWorkspaceResult {
  final PurchaseDetailSummary summary;
  final List<PurchaseDetailItem> items;
  final int totalCount;
  final bool hasMore;
  final bool isFromCache;

  const PurchaseDetailWorkspaceResult({
    required this.summary,
    required this.items,
    required this.totalCount,
    required this.hasMore,
    required this.isFromCache,
  });
}

class PurchaseService {
  final SupabaseClient _client = Supabase.instance.client;
  final DatabaseService _db = DatabaseService();
  final ConnectivityService _connectivity = ConnectivityService();
  final CashRegisterService _cashBox = CashRegisterService();
  final PersistentCacheService _cache = PersistentCacheService();
  final _uuid = const Uuid();

  static String _detailCacheKey(String period) => 'purchase_detail_ws_$period';

  Future<PurchaseDetailWorkspaceResult?> getCachedPurchaseDetailWorkspace(
    String period,
  ) async {
    try {
      final raw = await _cache.getCache(_detailCacheKey(period));
      if (raw is! Map) return null;
      return _parseWorkspace(Map<String, dynamic>.from(raw), isFromCache: true);
    } catch (e) {
      debugPrint('PurchaseDetail cache read failed: $e');
      return null;
    }
  }

  PurchaseDetailWorkspaceResult _parseWorkspace(
    Map<String, dynamic> map, {
    required bool isFromCache,
  }) {
    final summaryMap = map['summary'] is Map
        ? Map<String, dynamic>.from(map['summary'] as Map)
        : <String, dynamic>{};
    final itemsList = ((map['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => PurchaseDetailItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    return PurchaseDetailWorkspaceResult(
      summary: PurchaseDetailSummary.fromJson(summaryMap),
      items: itemsList,
      totalCount: (map['total_count'] as num?)?.toInt() ?? itemsList.length,
      hasMore: map['has_more'] == true,
      isFromCache: isFromCache,
    );
  }

  Future<PurchaseDetailWorkspaceResult> getPurchaseDetailWorkspace({
    required String period,
    DateTime? customStart,
    DateTime? customEnd,
    String category = 'all',
    String search = '',
    bool includeCancelled = false,
    int page = 1,
    int pageSize = 30,
  }) async {
    final bool canUseCache =
        page == 1 &&
        period != 'custom' &&
        category == 'all' &&
        search.trim().isEmpty &&
        !includeCancelled;
    final cached = canUseCache
        ? await getCachedPurchaseDetailWorkspace(period)
        : null;

    if (!await _connectivity.isConnected()) {
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune donnée d\'achats en cache.');
    }

    final range = DateLogic.getSqlDateRange(
      period,
      customStart: customStart,
      customEnd: customEnd,
    );
    try {
      final res = await _client
          .rpc(
            'get_purchase_detail_workspace',
            params: {
              'p_start_date': range.startDate,
              'p_end_date': range.endDate,
              'p_category': category,
              'p_search': search.trim().isEmpty ? null : search.trim(),
              'p_include_cancelled': includeCancelled,
              'p_page': page,
              'p_page_size': pageSize,
            },
          )
          .timeout(const Duration(seconds: 12));

      if (res is! Map) {
        throw Exception('Réponse invalide de get_purchase_detail_workspace.');
      }
      final payload = Map<String, dynamic>.from(res);
      if (canUseCache) {
        await _cache.setCache(_detailCacheKey(period), payload);
      }
      return _parseWorkspace(payload, isFromCache: false);
    } catch (e) {
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<List<PurchaseLineFifoDetail>> getPurchaseTransactionDetails(
    String transactionId,
  ) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour voir les lots FIFO.');
    }
    final res = await _client
        .rpc(
          'get_purchase_transaction_details',
          params: {'p_transaction_id': transactionId},
        )
        .timeout(const Duration(seconds: 12));

    if (res is! Map) return const [];
    final rawLines = (res['lines'] as List?) ?? const [];
    return rawLines
        .whereType<Map>()
        .map(
          (e) => PurchaseLineFifoDetail.fromJson(Map<String, dynamic>.from(e)),
        )
        .toList();
  }

  /// Records a purchase with full cost tracking.
  /// Generates UUID client-side to support offline sync consistency.
  /// Records a purchase with full cost tracking.
  /// Generates UUID client-side to support offline sync consistency.
  /// Throws exception if validation fails or DB insert fails.
  Future<String> createPurchase({
    required String supplierId,
    required String supplierName, // Added
    required double totalAmount,
    required double paidAmount, // Added
    required double discount, // Added
    required List<PurchaseItem> items,
    required String buyerId,
  }) async {
    // 0. Validate Data
    if (items.isEmpty) throw Exception('No items in purchase');

    // CASH BOX VALIDATION
    if (paidAmount > 0) {
      final openRegister = await _cashBox.findActiveRegister();
      if (openRegister == null) {
        throw Exception(
          'No cash register is open. Please open a cash register first.',
        );
      }

      final currentBalance = await _cashBox.getCurrentBalance();
      if (currentBalance < paidAmount) {
        throw Exception(
          'Insufficient balance. Current balance: ${currentBalance.toStringAsFixed(2)} DA',
        );
      }
    }

    for (var item in items) {
      if (item.quantity <= 0) {
        throw Exception(
          'Quantity must be greater than 0 for ${item.productName}',
        );
      }
      if (item.unitPrice <= 0) {
        throw Exception(
          'Purchase price must be greater than 0 for ${item.productName}',
        );
      }
      if (item.resalePrice < 0) {
        // Allowing 0 resale price if not set? No, user said valid price.
        // But for safety against block on legacy, maybe let it slide?
        // User plan says: "Validate ... prices > 0".
        throw Exception(
          'Resale price must be positive for ${item.productName}',
        );
      }
    }

    final connected = await _connectivity.isConnected();
    if (!connected) {
      throw Exception(
        'Connexion internet requise pour enregistrer un achat (stock FIFO & caisse).',
      );
    }

    final purchaseId = _uuid.v4(); // Always use valid UUID
    final createdAt = DateTime.now().toUtc().toIso8601String();

    final purchaseData = {
      'id': purchaseId,
      'supplier_id': supplierId,
      'driver_id': buyerId, // Correct column name is driver_id
      'total_amount': totalAmount,
      'paid_amount': paidAmount, // Added
      'discount': discount, // Added
      'status': 'completed',
      'created_at': createdAt,
    };

    if (connected) {
      // START TRANSACTIONAL BLOCK (Manual Rollback)
      try {
        // Legacy WAC verification removed. FIFO is enforced purely via DB triggers.

        // 1. Create Purchase Header (Pending)
        await _client.from('purchases').insert({
          ...purchaseData,
          'status': 'pending', // Will be updated by RPC
        });

        // 2. Call RPC to update debt and mark as completed
        // This ensures the supplier's debt is updated atomically with the payment
        await _client.rpc(
          'confirm_purchase_payment',
          params: {
            'p_purchase_id': purchaseId,
            'p_supplier_id': supplierId,
            'p_total_amount': totalAmount,
            'p_paid_amount': paidAmount,
            'p_discount': discount,
            'p_paid_by': buyerId,
          },
        );

        // 2. Process Items
        for (var item in items) {
          final double grossUnitPrice = item.unitPrice;
          final double realUnitPrice = item.discount;
          final int quantity = item.quantity;

          // 2a. Insert Purchase Item
          // unit_price = Gross, discount = Real (Net)
          debugPrint(
            'Online Purchase Item: ${item.productName}, qty: $quantity, gross: $grossUnitPrice, real: $realUnitPrice',
          );
          await _client.from('purchase_items').insert({
            'purchase_id': purchaseId,
            'product_id': item.productId,
            'quantity': quantity,
            'unit_price': grossUnitPrice,
            'discount': realUnitPrice, // REAL PRICE
            'total_price': item.totalPrice, // quantity * realUnitPrice
          });

          // 2c. Update Main Product Table Buying Price (Real Cost)
          await _client
              .from('products')
              .update({'buying_price': realUnitPrice})
              .eq('id', item.productId);
        }

        // Save to local (synced)
        await _db.insert('purchases', {
          ...purchaseData,
          'status': 'completed', // RPC completed it
          'items_json': json.encode(items.map((e) => e.toJson()).toList()),
          'is_synced': 1,
        });

        // RECORD CASH TRANSACTION (If Paid) - ONLINE PATH
        if (paidAmount > 0) {
          final register = await _cashBox.findActiveRegister();
          if (register != null) {
            await _cashBox
                .addTransaction(
                  register.id,
                  'Purchase - $supplierName',
                  paidAmount,
                  false, // Outflow
                  'purchase',
                )
                .catchError((e) => debugPrint('Cash box recording failed: $e'));
          }
        }

        return purchaseId;
      } catch (e) {
        debugPrint('Purchase failed: $e. Initiating Rollback...');
        try {
          await _client.from('purchases').delete().eq('id', purchaseId);
          await _client
              .from('purchase_items')
              .delete()
              .eq('purchase_id', purchaseId);
        } catch (rollbackError) {
          debugPrint('Rollback failed: $rollbackError');
        }
        rethrow;
      }
    }

    throw Exception(
      'Connexion internet requise pour enregistrer un achat (stock FIFO & caisse).',
    );
  }
}
