import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../models/product.dart';
import 'database_service.dart';
import 'connectivity_service.dart';
import 'driver_permission_service.dart';
import 'product_service.dart';
import 'rpc_retry_helper.dart';
import 'storage_service.dart';
import 'sync_service.dart';

class PreOrderService {
  static final PreOrderService _instance = PreOrderService._internal();
  factory PreOrderService() => _instance;
  PreOrderService._internal();

  final _supabase = Supabase.instance.client;
  final _db = DatabaseService();
  final _connectivity = ConnectivityService();

  static double _round2(double v) => (v * 100).roundToDouble() / 100.0;

  static String? _toDzDateString(DateTime? dt) {
    if (dt == null) return null;
    final dz = dt.toUtc().add(const Duration(hours: 1));
    final y = dz.year.toString().padLeft(4, '0');
    final m = dz.month.toString().padLeft(2, '0');
    final d = dz.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static bool _isNetworkError(Object e) {
    final msg = e.toString();
    return e is SocketException ||
        e is TimeoutException ||
        msg.contains('SocketException') ||
        msg.contains('ClientException') ||
        msg.contains('Failed host lookup') ||
        msg.contains('Connection refused') ||
        msg.contains('Network is unreachable');
  }

  Future<String> createPreOrder(PreOrder order, List<PreOrderItem> items) async {
    return savePreOrderAtomic(order, items, isEdit: false);
  }

  Future<void> updatePreOrder(PreOrder order, List<PreOrderItem> items) async {
    await savePreOrderAtomic(order, items, isEdit: true);
  }

  /// Saves (create or update) via PostgreSQL `save_pre_order_atomic` when online,
  /// or safely queues a local draft (`is_synced = 0`) when offline.
  Future<String> savePreOrderAtomic(
    PreOrder order,
    List<PreOrderItem> items, {
    bool isEdit = false,
  }) async {
    final isConnected = await _connectivity.isConnected();
    final String? actorId = (order.createdBy != null && order.createdBy!.isNotEmpty)
        ? order.createdBy
        : _supabase.auth.currentUser?.id;

    final String preOrderId = (isEdit && order.id.isNotEmpty)
        ? order.id
        : (order.id.isNotEmpty ? order.id : const Uuid().v4());

    final double cleanDiscount = _round2(order.discount < 0 ? 0.0 : order.discount);
    final double cleanTotal = _round2(order.totalAmount < 0 ? 0.0 : order.totalAmount);

    final orderWithActor = PreOrder(
      id: preOrderId,
      type: order.type,
      partyId: order.partyId,
      partyType: order.type == 'bon_commande' ? 'supplier' : 'customer',
      status: order.status.isEmpty ? 'Brouillon' : order.status,
      totalAmount: cleanTotal,
      discount: cleanDiscount,
      notes: order.notes,
      validUntil: order.validUntil,
      convertedTransactionId: order.convertedTransactionId,
      createdAt: order.createdAt,
      createdBy: actorId,
    );

    if (isConnected) {
      // Check if existing local record hasn't synced yet — if so, keep local queue path
      bool isLocalUnsyncedEdit = false;
      if (isEdit) {
        try {
          final db = await _db.database;
          final rows = await db.query(
            'pre_orders',
            columns: ['is_synced'],
            where: 'id = ?',
            whereArgs: [preOrderId],
          );
          if (rows.isNotEmpty && (rows.first['is_synced'] as num?)?.toInt() == 0) {
            isLocalUnsyncedEdit = true;
          }
        } catch (_) {}
      }

      if (!isLocalUnsyncedEdit) {
        try {
          final itemsPayload = items
              .where((i) => i.productId != null && i.productId!.isNotEmpty)
              .map((i) => {
                    'product_id': i.productId,
                    'quantity': i.quantity.round().clamp(1, 999999),
                    'unit_price': _round2(i.unitPrice),
                    'discount_percent': _round2(i.discountPercent.clamp(0.0, 100.0)),
                  })
              .toList();

          final dynamic res = await _supabase.rpc('save_pre_order_atomic', params: {
            'p_pre_order_id': isEdit ? preOrderId : null,
            'p_type': orderWithActor.type,
            'p_party_id': orderWithActor.partyId,
            'p_discount': cleanDiscount,
            'p_valid_until': _toDzDateString(orderWithActor.validUntil),
            'p_notes': orderWithActor.notes,
            'p_items': itemsPayload,
            'p_status': orderWithActor.status,
            'p_visible_to_drivers': null,
          }).timeout(const Duration(seconds: 12));

          final String realId = (res is Map && res['id'] != null)
              ? res['id'].toString()
              : preOrderId;

          await _cachePreOrderLocally(
            PreOrder(
              id: realId,
              type: orderWithActor.type,
              partyId: orderWithActor.partyId,
              partyType: orderWithActor.partyType,
              status: (res is Map && res['status'] != null)
                  ? res['status'].toString()
                  : orderWithActor.status,
              totalAmount: (res is Map && res['total_amount'] != null)
                  ? (res['total_amount'] as num).toDouble()
                  : cleanTotal,
              discount: (res is Map && res['discount'] != null)
                  ? (res['discount'] as num).toDouble()
                  : cleanDiscount,
              notes: orderWithActor.notes,
              validUntil: orderWithActor.validUntil,
              createdAt: orderWithActor.createdAt,
              createdBy: actorId,
            ),
            items,
            isSynced: 1,
          );

          return realId;
        } catch (e) {
          if (!_isNetworkError(e)) {
            debugPrint('❌ save_pre_order_atomic business/SQL error: $e');
            rethrow;
          }
          debugPrint('⚠️ save_pre_order_atomic network fallback: $e');
        }
      }
    }

    // --- OFFLINE / SYNC QUEUE PATH ---
    final preOrderData = orderWithActor.toJson();

    if (!isEdit) {
      await _db.addToSyncQueue('pre_orders', preOrderId, 'INSERT', preOrderData);
      for (var item in items) {
        final itemId = const Uuid().v4();
        final itemData = item.toJson();
        itemData['pre_order_id'] = preOrderId;
        itemData['id'] = itemId;
        await _db.addToSyncQueue('pre_order_items', itemId, 'INSERT', itemData);
      }
    } else {
      await _db.addToSyncQueue('pre_orders', preOrderId, 'UPDATE', preOrderData);
      try {
        final db = await _db.database;
        final oldItems = await db.query(
          'pre_order_items',
          where: 'pre_order_id = ?',
          whereArgs: [preOrderId],
        );
        for (var oldItem in oldItems) {
          await _db.addToSyncQueue(
            'pre_order_items',
            oldItem['id'].toString(),
            'DELETE',
            {'id': oldItem['id']},
          );
        }
        for (var item in items) {
          final itemData = item.toJson();
          itemData['pre_order_id'] = preOrderId;
          itemData['id'] = const Uuid().v4();
          await _db.addToSyncQueue('pre_order_items', itemData['id'].toString(), 'INSERT', itemData);
        }
      } catch (e) {
        debugPrint('⚠️ Erreur queue items offline updatePreOrder: $e');
      }
    }

    await _cachePreOrderLocally(orderWithActor, items, isSynced: 0);
    return preOrderId;
  }

  Future<void> _cachePreOrderLocally(
    PreOrder order,
    List<PreOrderItem> items, {
    required int isSynced,
  }) async {
    try {
      final db = await _db.database;
      final localHeader = Map<String, dynamic>.from(order.toJson());
      localHeader['is_synced'] = isSynced;
      await db.insert(
        'pre_orders',
        localHeader,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await db.delete('pre_order_items', where: 'pre_order_id = ?', whereArgs: [order.id]);
      for (var item in items) {
        final itemData = Map<String, dynamic>.from(item.toJson());
        itemData['pre_order_id'] = order.id;
        if (itemData['id'] == null || itemData['id'].toString().isEmpty) {
          itemData['id'] = const Uuid().v4();
        }
        await db.insert(
          'pre_order_items',
          itemData,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    } catch (e) {
      debugPrint('⚠️ Erreur cache SQLite PreOrder: $e');
    }
  }

  /// Atomic server-side conversion via `convert_pre_order_atomic`.
  /// Strictly requires connectivity so stock, FIFO, debt, and cashbox lock atomically.
  Future<Map<String, dynamic>> convertPreOrderAtomic({
    required String preOrderId,
    double amountPaid = 0.0,
    String paymentMethod = 'Espèces',
    String? registerId,
    String? notes,
    bool allowRefusedOrCancelled = false,
  }) async {
    final isConnected = await _connectivity.isConnected();
    if (!isConnected) {
      throw Exception(
        'Connexion Internet requise pour convertir un document atomiquement.',
      );
    }

    final clientRequestId = const Uuid().v4();
    final dynamic res = await RpcRetryHelper.executeIdempotentRpc(
      _supabase,
      'convert_pre_order_atomic',
      params: {
        'p_pre_order_id': preOrderId,
        'p_amount_paid': _round2(amountPaid < 0 ? 0.0 : amountPaid),
        'p_payment_method': paymentMethod,
        'p_register_id': registerId,
        'p_notes': notes,
        'p_allow_refused_or_cancelled': allowRefusedOrCancelled,
        'p_client_request_id': clientRequestId,
      },
      timeout: const Duration(seconds: 15),
    );

    if (res is! Map) {
      throw Exception('Réponse invalide lors de la conversion serveur.');
    }
    final resultMap = Map<String, dynamic>.from(res);

    try {
      final db = await _db.database;
      await db.update(
        'pre_orders',
        {
          'status': 'Converti',
          'converted_transaction_id': resultMap['transaction_id']?.toString(),
          'is_synced': 1,
        },
        where: 'id = ?',
        whereArgs: [preOrderId],
      );
    } catch (e) {
      debugPrint('⚠️ Cache local post-conversion: $e');
    }

    return resultMap;
  }

  Future<void> updatePreOrderStatus(
    String preOrderId,
    String status, {
    String? reason,
    String? convertedTransactionId,
  }) async {
    final isConnected = await _connectivity.isConnected();
    final updateData = {
      'status': status,
      if (convertedTransactionId != null)
        'converted_transaction_id': convertedTransactionId,
    };

    if (isConnected) {
      try {
        if (convertedTransactionId == null) {
          await _supabase.rpc('update_pre_order_status_atomic', params: {
            'p_pre_order_id': preOrderId,
            'p_new_status': status,
            'p_reason': reason,
          }).timeout(const Duration(seconds: 10));
        } else {
          await _supabase.from('pre_orders').update(updateData).eq('id', preOrderId);
        }

        try {
          final db = await _db.database;
          await db.update('pre_orders', updateData, where: 'id = ?', whereArgs: [preOrderId]);
        } catch (_) {}
        return;
      } catch (e) {
        if (!_isNetworkError(e)) {
          rethrow;
        }
        debugPrint('⚠️ updatePreOrderStatus network fallback: $e');
      }
    }

    await _db.addToSyncQueue('pre_orders', preOrderId, 'UPDATE', updateData);
    try {
      final db = await _db.database;
      await db.update('pre_orders', updateData, where: 'id = ?', whereArgs: [preOrderId]);
    } catch (e) {
      debugPrint('⚠️ Erreur offline updatePreOrderStatus: $e');
    }
  }

  Future<void> deletePreOrder(String preOrderId) async {
    bool isLocalOnlyUnsynced = false;
    try {
      final db = await _db.database;
      final rows = await db.query(
        'pre_orders',
        columns: ['is_synced'],
        where: 'id = ?',
        whereArgs: [preOrderId],
      );
      if (rows.isNotEmpty && (rows.first['is_synced'] as num?)?.toInt() == 0) {
        isLocalOnlyUnsynced = true;
      }
    } catch (_) {}

    if (isLocalOnlyUnsynced || preOrderId.startsWith('offline_')) {
      try {
        final db = await _db.database;
        final localItems = await db.query(
          'pre_order_items',
          columns: ['id'],
          where: 'pre_order_id = ?',
          whereArgs: [preOrderId],
        );
        for (final it in localItems) {
          await _db.removeFromSyncQueue('pre_order_items', it['id'].toString());
        }
        await _db.removeFromSyncQueue('pre_orders', preOrderId);
        await db.delete('pre_orders', where: 'id = ?', whereArgs: [preOrderId]);
        await db.delete('pre_order_items', where: 'pre_order_id = ?', whereArgs: [preOrderId]);
      } catch (e) {
        debugPrint('⚠️ Erreur suppression brouillon local: $e');
      }
      return;
    }

    final isConnected = await _connectivity.isConnected();
    if (isConnected) {
      try {
        await _supabase.from('pre_orders').delete().eq('id', preOrderId);
        try {
          final db = await _db.database;
          await db.delete('pre_orders', where: 'id = ?', whereArgs: [preOrderId]);
          await db.delete('pre_order_items', where: 'pre_order_id = ?', whereArgs: [preOrderId]);
        } catch (_) {}
        return;
      } catch (e) {
        if (!_isNetworkError(e)) rethrow;
      }
    }

    await _db.addToSyncQueue('pre_orders', preOrderId, 'DELETE', {'id': preOrderId});
    try {
      final db = await _db.database;
      await db.delete('pre_orders', where: 'id = ?', whereArgs: [preOrderId]);
      await db.delete('pre_order_items', where: 'pre_order_id = ?', whereArgs: [preOrderId]);
    } catch (e) {
      debugPrint('⚠️ Erreur offline deletePreOrder: $e');
    }
  }

  /// Fetches Pre-Orders using `get_pre_orders_workspace` (single round-trip,
  /// zero N+1 queries, Africa/Algiers expiry & RLS visibility enforced),
  /// plus merges any local unsynced (`is_synced = 0`) drafts cleanly.
  Future<List<PreOrder>> getPreOrders({
    String? type,
    String? status,
    int page = 1,
    int pageSize = 150,
  }) async {
    final isConnected = await _connectivity.isConnected();
    final List<PreOrder> onlineResults = [];
    bool fetchedOnline = false;

    if (isConnected) {
      try {
        if (type != null) {
          final dynamic ws = await _supabase.rpc('get_pre_orders_workspace', params: {
            'p_type': type,
            'p_status': status ?? 'Tous',
            'p_page': page,
            'p_page_size': pageSize,
            'p_include_lookups': false,
          }).timeout(const Duration(seconds: 10));

          if (ws is Map && ws['items'] is List) {
            for (final row in ws['items'] as List) {
              if (row is Map<String, dynamic>) {
                onlineResults.add(PreOrder.fromJson(row));
              }
            }
            fetchedOnline = true;
          }
        } else {
          final responses = await Future.wait([
            _supabase.rpc('get_pre_orders_workspace', params: {
              'p_type': 'devis',
              'p_status': status ?? 'Tous',
              'p_page': page,
              'p_page_size': pageSize,
              'p_include_lookups': false,
            }).timeout(const Duration(seconds: 10)),
            _supabase.rpc('get_pre_orders_workspace', params: {
              'p_type': 'bon_commande',
              'p_status': status ?? 'Tous',
              'p_page': page,
              'p_page_size': pageSize,
              'p_include_lookups': false,
            }).timeout(const Duration(seconds: 10)),
          ]);
          for (final ws in responses) {
            if (ws is Map && ws['items'] is List) {
              for (final row in ws['items'] as List) {
                if (row is Map<String, dynamic>) {
                  onlineResults.add(PreOrder.fromJson(row));
                }
              }
            }
          }
          onlineResults.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          fetchedOnline = true;
        }
      } catch (e) {
        debugPrint('⚠️ Erreur RPC workspace preOrders: $e');
      }
    }

    // Merge local unsynced records (`is_synced = 0`) or serve full SQLite fallback
    final List<PreOrder> localResults = [];
    try {
      final db = await _db.database;
      final List<String> clauses = [];
      final List<dynamic> whereArgs = [];
      final uid = _supabase.auth.currentUser?.id;
      final role = uid != null
          ? StorageService().getUserRoleForUser(uid)
          : StorageService().getUserRole();
      if (uid != null && uid.isNotEmpty && role != 'admin') {
        clauses.add('created_by = ?');
        whereArgs.add(uid);
      }

      if (fetchedOnline) {
        clauses.add('is_synced = 0');
      }
      if (type != null) {
        clauses.add('type = ?');
        whereArgs.add(type);
      }
      if (status != null && status != 'Tous') {
        clauses.add('status = ?');
        whereArgs.add(status);
      }

      final localData = await db.query(
        'pre_orders',
        where: clauses.isEmpty ? null : clauses.join(' AND '),
        whereArgs: whereArgs.isEmpty ? null : whereArgs,
        orderBy: 'created_at DESC',
      );

      for (final row in localData) {
        localResults.add(PreOrder.fromJson(row));
      }
    } catch (e) {
      debugPrint('⚠️ Erreur fetch local preOrders: $e');
    }

    if (!fetchedOnline) {
      return localResults;
    }

    final seenIds = <String>{};
    final merged = <PreOrder>[];
    for (final po in localResults) {
      if (seenIds.add(po.id)) merged.add(po);
    }
    for (final po in onlineResults) {
      if (seenIds.add(po.id)) merged.add(po);
    }
    return merged;
  }

  Future<Map<String, dynamic>?> getPreOrderById(String id) async {
    final isConnected = await _connectivity.isConnected();

    // Check if unsynced locally first so offline edits take priority until synced
    try {
      final db = await _db.database;
      final localOrder = await db.query('pre_orders', where: 'id = ?', whereArgs: [id]);
      if (localOrder.isNotEmpty && (localOrder.first['is_synced'] as num?)?.toInt() == 0) {
        final localItems = await db.query('pre_order_items', where: 'pre_order_id = ?', whereArgs: [id]);
        return {
          'order': PreOrder.fromJson(localOrder.first),
          'items': localItems.map((e) => PreOrderItem.fromJson(e)).toList(),
        };
      }
    } catch (_) {}

    if (isConnected) {
      try {
        final orderResponse = await _supabase
            .from('pre_orders')
            .select()
            .eq('id', id)
            .maybeSingle();

        if (orderResponse != null) {
          final itemsResponse = await _supabase
              .from('pre_order_items')
              .select()
              .eq('pre_order_id', id)
              .order('id', ascending: true);

          final itemsList = (itemsResponse as List)
              .map((e) => PreOrderItem.fromJson(Map<String, dynamic>.from(e)))
              .toList();

          // Batch-hydrate live catalog Product info so Cart/Conversion preserves
          // brand, piecesPerCarton, stockActuel, and buyingPrice.
          final prodIds = itemsList
              .map((i) => i.productId)
              .whereType<String>()
              .where((s) => s.isNotEmpty)
              .toSet()
              .toList();

          final Map<String, Product> catalogMap = {};
          if (prodIds.isNotEmpty) {
            try {
              await ProductService().syncCatalogDelta();
              final db = await _db.database;
              final placeholders = List.filled(prodIds.length, '?').join(',');
              final prodRows = await db.query(
                'products',
                where: 'id IN ($placeholders)',
                whereArgs: prodIds,
              );
              final allowCost = DriverPermissionService().canViewBuyingPrice;
              for (final r in prodRows) {
                final map = Map<String, dynamic>.from(r);
                if (!allowCost) {
                  map['buying_price'] = null;
                }
                final p = Product.fromJson(map);
                catalogMap[p.id] = p;
              }
            } catch (_) {}
          }

          return {
            'order': PreOrder.fromJson(orderResponse),
            'items': itemsList,
            'catalogProducts': catalogMap,
          };
        }
      } catch (e) {
        debugPrint('⚠️ Erreur fetch distant PreOrderById: $e');
      }
    }

    try {
      final db = await _db.database;
      final orderData = await db.query(
        'pre_orders',
        where: 'id = ?',
        whereArgs: [id],
      );

      if (orderData.isNotEmpty) {
        final itemsData = await db.query(
          'pre_order_items',
          where: 'pre_order_id = ?',
          whereArgs: [id],
        );

        return {
          'order': PreOrder.fromJson(orderData.first),
          'items': itemsData.map((e) => PreOrderItem.fromJson(e)).toList(),
        };
      }
    } catch (e) {
      debugPrint('⚠️ Erreur fetch local PreOrderById: $e');
    }

    return null;
  }

  /// Legacy compatibility helper: kept only if an external widget calls it directly.
  Future<void> convertPreOrderToSale(String preOrderId, String transactionId) async {
    await updatePreOrderStatus(
      preOrderId,
      'Converti',
      convertedTransactionId: transactionId,
    );
  }

  Future<Map<String, dynamic>?> getOpenDriverRegister() async {
    final userId = _supabase.auth.currentUser?.id;
    if (userId == null) return null;
    try {
      final row = await _supabase
          .from('cash_registers')
          .select('id, current_balance, status, is_closed')
          .eq('driver_id', userId)
          .eq('is_closed', false)
          .order('date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      return row;
    } catch (_) {
      return null;
    }
  }

  Future<void> syncPendingPreOrders() async {
    await SyncService().processSyncQueue();
  }
}
