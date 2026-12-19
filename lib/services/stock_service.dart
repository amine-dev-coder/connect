import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'persistent_cache_service.dart';

class StockAdjustmentHistoryItem {
  final String txId;
  final String docRef;
  final String movementType;
  final String direction;
  final int rawQty;
  final double unitPrice;
  final double fifoCost;
  final String operatorName;
  final String notes;
  final bool isCancelled;
  final DateTime? createdAt;

  const StockAdjustmentHistoryItem({
    required this.txId,
    required this.docRef,
    required this.movementType,
    required this.direction,
    required this.rawQty,
    required this.unitPrice,
    required this.fifoCost,
    required this.operatorName,
    required this.notes,
    required this.isCancelled,
    this.createdAt,
  });

  factory StockAdjustmentHistoryItem.fromJson(Map<String, dynamic> json) {
    return StockAdjustmentHistoryItem(
      txId: json['tx_id']?.toString() ?? '',
      docRef: json['doc_ref']?.toString() ?? '',
      movementType: json['movement_type']?.toString() ?? '',
      direction: json['direction']?.toString() ?? 'IN',
      rawQty: (json['raw_qty'] as num?)?.toInt() ?? 0,
      unitPrice: (json['unit_price'] as num?)?.toDouble() ?? 0.0,
      fifoCost: (json['fifo_cost'] as num?)?.toDouble() ?? 0.0,
      operatorName: json['operator_name']?.toString() ?? 'Système',
      notes: json['notes']?.toString() ?? '',
      isCancelled: json['is_cancelled'] == true,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
    );
  }
}

class StockAdjustmentContextResult {
  final double fifoAvgCost;
  final List<StockAdjustmentHistoryItem> recentAdjustments;

  const StockAdjustmentContextResult({
    required this.fifoAvgCost,
    required this.recentAdjustments,
  });
}

class StockWorkspaceResult {
  final List<Product> products;
  final bool isFromCache;
  final DateTime? fetchedAt;

  const StockWorkspaceResult({
    required this.products,
    required this.isFromCache,
    this.fetchedAt,
  });
}

class StockService {
  static final StockService _instance = StockService._internal();
  factory StockService() => _instance;
  StockService._internal();

  static const String _adminColumns =
      'id, name, pieces_per_carton, price_per_unit, price_per_carton, category_id, reference, brand, barcode, buying_price, stock_actuel, stock_minimum, is_active, created_at, updated_at';
  static const String _driverColumns =
      'id, name, pieces_per_carton, price_per_unit, price_per_carton, category_id, reference, brand, barcode, stock_actuel, stock_minimum, is_active, created_at, updated_at';

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final PersistentCacheService _cache = PersistentCacheService();

  static String _syncKey(bool isAdmin) =>
      isAdmin ? 'last_stock_sync_at_admin' : 'last_stock_sync_at_driver';

  Future<List<Product>> getCachedProducts({
    required bool isAdmin,
    bool includeArchived = false,
  }) async {
    try {
      final rows = await _db.query('products', orderBy: 'name ASC');
      return rows
          .map((r) {
            final map = Map<String, dynamic>.from(r);
            if (!isAdmin) {
              map['buying_price'] = 0.0;
            }
            return Product.fromJson(map);
          })
          .where((p) => (includeArchived && isAdmin) || (p.isActive ?? true))
          .toList();
    } catch (e) {
      debugPrint('StockService cache read failed: $e');
      return [];
    }
  }

  /// Fetches projected product columns (`image_url` excluded) using local SQLite
  /// cache + incremental `updated_at > last_sync_at` delta sync.
  Future<StockWorkspaceResult> getStockProducts({
    required bool isAdmin,
    bool includeArchived = false,
    bool forceFull = false,
  }) async {
    final cached = await getCachedProducts(
      isAdmin: isAdmin,
      includeArchived: includeArchived,
    );
    final connected = await _connectivity.isConnected();

    if (!connected) {
      if (cached.isNotEmpty) {
        return StockWorkspaceResult(
          products: cached,
          isFromCache: true,
          fetchedAt: null,
        );
      }
      throw Exception('Mode hors-ligne : aucun stock en cache disponible.');
    }

    try {
      final syncKey = _syncKey(isAdmin);
      final dynamic cachedTs =
          forceFull ? null : await _cache.getCache(syncKey);
      final String? lastSyncIso = cachedTs?.toString();
      final bool useDelta =
          !forceFull && cached.isNotEmpty && lastSyncIso != null;

      final cols = isAdmin ? _adminColumns : _driverColumns;
      final List<Map<String, dynamic>> remoteRows = [];

      if (useDelta) {
        final response = await _supabase
            .from('products')
            .select(cols)
            .gt('updated_at', lastSyncIso)
            .order('name')
            .timeout(const Duration(seconds: 12));
        for (final row in (response as List)) {
          if (row is Map) {
            remoteRows.add(Map<String, dynamic>.from(row));
          }
        }
      } else {
        const int chunkSize = 1000;
        int offset = 0;
        while (true) {
          final response = await _supabase
              .from('products')
              .select(cols)
              .order('name')
              .range(offset, offset + chunkSize - 1)
              .timeout(const Duration(seconds: 12));
          final batch = (response as List)
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList();
          remoteRows.addAll(batch);
          if (batch.length < chunkSize) break;
          offset += chunkSize;
        }
      }

      if (remoteRows.isNotEmpty || !useDelta) {
        final db = await _db.database;
        final batch = db.batch();
        for (final row in remoteRows) {
          final p = Product.fromJson(row);
          final map = p.toJson();
          if (!isAdmin) {
            map['buying_price'] = 0.0;
          }
          map['is_synced'] = 1;
          batch.insert('products', map, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      }

      String maxUpdatedIso = DateTime.now()
          .toUtc()
          .subtract(const Duration(seconds: 2))
          .toIso8601String();
      for (final row in remoteRows) {
        final rawTs = row['updated_at']?.toString();
        if (rawTs != null) {
          final dt = DateTime.tryParse(rawTs);
          if (dt != null) {
            final iso = dt.toUtc().toIso8601String();
            if (iso.compareTo(maxUpdatedIso) > 0 || !useDelta) {
              maxUpdatedIso = iso;
            }
          }
        }
      }
      if (remoteRows.isNotEmpty || !useDelta) {
        await _cache.setCache(syncKey, maxUpdatedIso);
      }

      final freshList = await getCachedProducts(
        isAdmin: isAdmin,
        includeArchived: includeArchived,
      );
      return StockWorkspaceResult(
        products: freshList,
        isFromCache: false,
        fetchedAt: DateTime.now().toUtc(),
      );
    } catch (e) {
      if (cached.isNotEmpty) {
        return StockWorkspaceResult(
          products: cached,
          isFromCache: true,
          fetchedAt: null,
        );
      }
      rethrow;
    }
  }

  Future<StockAdjustmentContextResult> getAdjustmentContext({
    required String productId,
    required double fallbackBuyingPrice,
  }) async {
    if (!await _connectivity.isConnected()) {
      return StockAdjustmentContextResult(
        fifoAvgCost: fallbackBuyingPrice,
        recentAdjustments: const [],
      );
    }
    try {
      final response = await _supabase.rpc('get_product_stock_card', params: {
        'p_product_id': productId,
        'p_movement_type': 'Ajustements',
        'p_include_cancelled': true,
        'p_page': 1,
        'p_page_size': 15,
      }).timeout(const Duration(seconds: 10));

      if (response is Map) {
        final summary = response['summary'] as Map?;
        final double avgCost = (summary?['fifo_avg_cost'] as num?)?.toDouble() ??
            fallbackBuyingPrice;
        final rawMoves = (response['movements'] as List?) ?? const [];
        final items = rawMoves
            .whereType<Map>()
            .map((m) =>
                StockAdjustmentHistoryItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        return StockAdjustmentContextResult(
          fifoAvgCost: avgCost > 0 ? avgCost : fallbackBuyingPrice,
          recentAdjustments: items,
        );
      }
    } catch (e) {
      debugPrint('getAdjustmentContext error: $e');
    }
    return StockAdjustmentContextResult(
      fifoAvgCost: fallbackBuyingPrice,
      recentAdjustments: const [],
    );
  }

  Future<void> cancelStockAdjustment({
    required String transactionId,
    required String userId,
    String reason = 'Annulation manuelle mobile',
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour annuler un ajustement.');
    }
    try {
      final response = await _supabase.rpc('cancel_stock_adjustment_atomic', params: {
        'p_transaction_id': transactionId,
        'p_user_id': userId,
        'p_reason': reason,
      });
      if (response is Map && response['success'] == false) {
        throw Exception(
          response['message']?.toString() ?? 'Annulation refusée par le serveur.',
        );
      }
    } on PostgrestException catch (e) {
      throw Exception(e.message);
    } catch (e) {
      rethrow;
    }
  }

  Future<void> adjustStock({
    required String productId,
    required double adjustmentQty,
    required double unitCost,
    required String reason,
    required String driverId,
    String? registerId,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour ajuster le stock.');
    }
    if (adjustmentQty == 0 || adjustmentQty != adjustmentQty.truncateToDouble()) {
      throw Exception('La quantité d\'ajustement doit être un entier non nul.');
    }
    try {
      await _supabase.rpc('process_stock_adjustment', params: {
        'p_product_id': productId,
        'p_adjustment_qty': adjustmentQty.toInt(),
        'p_unit_cost': unitCost,
        'p_reason': reason,
        'p_driver_id': driverId,
        'p_register_id': registerId,
      });
    } on PostgrestException catch (e) {
      debugPrint('Stock adjustment SQL Error: ${e.message}');
      if (e.message.contains('Insufficient stock in FIFO batches')) {
        throw Exception(
          'Stock FIFO insuffisant dans les lots pour déduire cette quantité.',
        );
      }
      throw Exception(e.message);
    } catch (e) {
      debugPrint('Stock adjustment Error: $e');
      throw Exception('Échec de l\'ajustement du stock : $e');
    }
  }
}
