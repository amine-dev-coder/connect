import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/order.dart';
import '../models/enums.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'notification_service.dart';
import 'sync_service.dart';
import 'local_storage_service.dart';
import 'cash_register_service.dart';
import '../utils/constants.dart';

List<Order> _parseOrders(List<dynamic> list) {
  return list.map((json) => Order.fromJson(json)).toList();
}

class OrderService {
  static final OrderService _instance = OrderService._internal();
  factory OrderService() => _instance;
  OrderService._internal();

  final SupabaseClient _client = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final SyncService _sync = SyncService();
  final LocalStorageService _localStorage = LocalStorageService();

  // ... (existing methods)

  Future<String> waitForSync(String localId, {int timeoutSeconds = 30}) async {
    if (!localId.startsWith('offline_') && !localId.startsWith('temp_')) {
      return localId;
    }

    final completer = Completer<String>();
    StreamSubscription? subscription;

    subscription = _sync.syncStream.listen((mapping) {
      if (mapping.oldId == localId) {
        completer.complete(mapping.newId);
        subscription?.cancel();
      }
    });

    // Also check if it's already synced but we missed the event
    final queueItem = await _db.query(
      'sync_queue',
      where: 'record_id = ? AND status = ?',
      whereArgs: [localId, 'SYNCED'],
    );
    if (queueItem.isNotEmpty) {
      // It's already synced, find the new ID in the actual table
      await _db.query('orders', where: 'id = ?', whereArgs: [localId]);
      // If it's still localId in the table, it means it's synced but ID didn't change (unlikely for offline_)
      // or the update failed.
      // But we can check if a new record appeared via reconciliation or if we can find it.
      // For now, let's trust the mapping logic in SyncService.
      // If it's already marked SYNCED in the queue, we can't easily get the newId without the event.
      // But we can try to find a match in the table that IS synced.
    }

    // Force a sync run
    _sync.processSyncQueue();

    return completer.future.timeout(
      Duration(seconds: timeoutSeconds),
      onTimeout: () {
        subscription?.cancel();
        return localId; // Fallback to localId if timeout
      },
    );
  }

  Future<List<Order>> getRecentOrders(String userId, {int limit = 5}) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('orders')
            .select()
            .eq('customer_id', userId)
            .order('created_at', ascending: false)
            .limit(limit);

        final orders = (response as List)
            .map((json) => Order.fromJson(json))
            .toList();
        // Cache locally using SQLite batch
        if (orders.isNotEmpty) {
          final db = await _db.database;
          final batch = db.batch();
          for (final order in orders) {
            batch.insert('orders', {
              'id': order.id,
              'customer_id': order.customerId,
              'driver_id': order.driverId,
              'total_amount': order.totalAmount,
              'paid_amount': order.paidAmount,
              'status': order.status.toMap,
              'created_at': order.createdAt.toIso8601String(),
              'delivered_at': order.deliveredAt?.toIso8601String(),
              'delivered_by': order.deliveredBy,
              'delivery_date': order.deliveryDate,
              'is_synced': 1,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
          await batch.commit(noResult: true);
        }

        // RECONCILE DUPLICATES
        await _reconcileLocalDuplicates(orders);

        return orders;
      } catch (e) {
        debugPrint('Remote fetch failed, falling back to local: $e');
      }
    }

    final localData = await _db.query(
      'orders',
      where: 'customer_id = ?',
      whereArgs: [userId],
    );
    return localData.map((json) => Order.fromJson(json)).toList();
  }

  Future<List<Order>> getAllOrders(
    String userId, {
    int? limit,
    int? offset,
  }) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        var query = _client
            .from('orders')
            .select(
              'id, customer_id, driver_id, total_amount, paid_amount, status, created_at, delivered_at, delivered_by, delivery_date',
            )
            .eq('customer_id', userId)
            .order('created_at', ascending: false);

        if (limit != null) {
          query = query.limit(limit);
        }
        if (offset != null && limit != null) {
          query = query.range(offset, offset + limit - 1);
        }

        final dynamic response = await query;

        final rawOrders = await compute(_parseOrders, response as List);

        // Deduplicate strictly by primary UUID (preserving distinct same-day orders with identical totals)
        final List<Order> orders = [];
        final Set<String> seenIds = {};
        for (final remote in rawOrders) {
          if (seenIds.add(remote.id)) {
            orders.add(remote);
          }
        }

        if (orders.isNotEmpty) {
          final db = await _db.database;
          final batch = db.batch();
          for (final order in orders) {
            batch.insert('orders', {
              'id': order.id,
              'customer_id': order.customerId,
              'driver_id': order.driverId,
              'total_amount': order.totalAmount,
              'paid_amount': order.paidAmount,
              'status': order.status.toMap,
              'created_at': order.createdAt.toIso8601String(),
              'delivered_at': order.deliveredAt?.toIso8601String(),
              'delivered_by': order.deliveredBy,
              'delivery_date': order.deliveryDate,
              'is_synced': 1,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
            batch.update(
              'orders',
              {
                'driver_id': order.driverId,
                'total_amount': order.totalAmount,
                'paid_amount': order.paidAmount,
                'status': order.status.toMap,
                'delivered_at': order.deliveredAt?.toIso8601String(),
                'delivered_by': order.deliveredBy,
                'delivery_date': order.deliveryDate,
                'is_synced': 1,
              },
              where: 'id = ?',
              whereArgs: [order.id],
            );
          }
          await batch.commit(noResult: true);
        }

        // RECONCILE DUPLICATES (Clean offline_ placeholders)
        await _reconcileLocalDuplicates(orders);

        return orders;
      } catch (e) {
        debugPrint('Remote fetch failed, falling back to local: $e');
      }
    }

    String orderBy = 'created_at DESC';
    final localData = await _db.query(
      'orders',
      where: 'customer_id = ?',
      whereArgs: [userId],
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
    return await compute(_parseOrders, localData);
  }

  Future<Map<String, double>> getOrderStats(
    String userId, {
    double? prefetchedDebt,
    List<Order>? prefetchedOrders,
    int prefetchedLimit = 50,
  }) async {
    final debt = prefetchedDebt ?? await getDebt(userId);
    double totalSpent = 0;

    if (prefetchedOrders != null && prefetchedOrders.length < prefetchedLimit) {
      for (final order in prefetchedOrders) {
        if (order.status == OrderStatus.delivered) {
          totalSpent += order.totalAmount;
        }
      }
      return {'totalSpent': totalSpent, 'debt': debt};
    }

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .rpc('get_customer_order_stats')
            .timeout(const Duration(seconds: 10));
        if (response is Map) {
          totalSpent = (response['total_spent'] as num?)?.toDouble() ?? 0.0;
          final serverDebt =
              (response['total_debt'] as num?)?.toDouble() ?? debt;
          return {'totalSpent': totalSpent, 'debt': serverDebt};
        }
      } catch (e) {
        debugPrint('Lightweight get_customer_order_stats RPC failed: $e');
      }
    }

    final orders = prefetchedOrders ?? await getAllOrders(userId);
    for (final order in orders) {
      if (order.status == OrderStatus.delivered) {
        totalSpent += order.totalAmount;
      }
    }

    return {'totalSpent': totalSpent, 'debt': debt};
  }

  Future<double> getDebt(String userId) async {
    debugPrint('OrderService.getDebt for $userId (DB-FIRST)');

    // 1. Try Remote First (Profiles table is the ONLY source of truth)
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('profiles')
            .select('total_debt')
            .eq('id', userId)
            .maybeSingle()
            .timeout(const Duration(seconds: 10));

        if (response != null) {
          final debt = (response['total_debt'] as num?)?.toDouble() ?? 0.0;

          // Cache locally to ensure offline consistency
          await _db.update('profiles', {'total_debt': debt}, userId);
          return debt;
        }
      } catch (e) {
        debugPrint('Error fetching debt remotely: $e');
      }
    }

    // 2. Fallback to Local Profiles (Cache)
    try {
      final localProfile = await _db.query(
        'profiles',
        where: 'id = ?',
        whereArgs: [userId],
      );
      if (localProfile.isNotEmpty) {
        return (localProfile.first['total_debt'] as num?)?.toDouble() ?? 0.0;
      }
    } catch (e) {
      debugPrint('Error fetching debt locally: $e');
    }

    return 0.0; // Return 0 if not found, NO local calculation allowed
  }

  /// Fetches customer's own invoices, returns, and payment transactions safely
  /// (scoped by `party_id = customerId` via RLS).
  Future<List<Map<String, dynamic>>> getCustomerLedger(
    String customerId, {
    int limit = 30,
  }) async {
    final connected = await _connectivity.isConnected();
    if (!connected) return [];

    try {
      final response = await _client
          .from('transactions')
          .select(
            'id, category, total_amount, amount_paid, debt_before, debt_after, discount, payment_method, notes, source, order_id, is_cancelled, created_at',
          )
          .eq('party_id', customerId)
          .inFilter('category', const [
            'sale',
            'sale_return',
            'customer_payment',
          ])
          .eq('is_cancelled', false)
          .order('created_at', ascending: false)
          .limit(limit)
          .timeout(const Duration(seconds: 10));

      return List<Map<String, dynamic>>.from(response as List);
    } catch (e) {
      debugPrint('Error fetching customer ledger: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getCustomerTransactionItems(
    String transactionId,
  ) async {
    if (!await _connectivity.isConnected()) return [];
    try {
      final response = await _client
          .from('transaction_items')
          .select(
            'id, product_name, quantity, unit_price, total_price, discount_percent, product_brand, product_reference',
          )
          .eq('transaction_id', transactionId)
          .timeout(const Duration(seconds: 10));
      return List<Map<String, dynamic>>.from(response as List);
    } catch (e) {
      debugPrint('Error fetching customer transaction items: $e');
      return [];
    }
  }

  Future<int> getPendingOrdersCountForDriver(String driverId) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('orders')
            .select('id')
            .or('driver_id.eq.$driverId,driver_id.is.null')
            .inFilter('status', ['pending', 'confirmed', 'delivering']);

        return (response as List).length;
      } catch (e) {
        debugPrint('Remote count failed, falling back to local: $e');
      }
    }

    final localData = await _db.query(
      'orders',
      where:
          "(driver_id = ? OR driver_id IS NULL) AND status IN ('pending', 'confirmed', 'delivering')",
      whereArgs: [driverId],
    );
    return localData.length;
  }

  /// Scoped realtime channel replacing unbounded `.stream()` snapshots for Customer Dashboard.
  RealtimeChannel subscribeToCustomerDashboard(
    String userId, {
    required VoidCallback onOrdersChanged,
    required void Function(Map<String, dynamic> newRecord) onProfileChanged,
  }) {
    final channel = _client.channel('customer_dashboard_$userId');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'orders',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'customer_id',
            value: userId,
          ),
          callback: (_) => onOrdersChanged(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'profiles',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: userId,
          ),
          callback: (payload) {
            if (payload.newRecord.isNotEmpty) {
              onProfileChanged(Map<String, dynamic>.from(payload.newRecord));
            }
          },
        )
        .subscribe();
    return channel;
  }

  Stream<List<Map<String, dynamic>>> getOrderStream(String userId) {
    return _client
        .from('orders')
        .stream(primaryKey: ['id'])
        .eq('customer_id', userId)
        .order('created_at', ascending: false);
  }

  Stream<List<Map<String, dynamic>>> getSellerOrdersStream(String sellerId) {
    return _client
        .from('orders')
        .stream(primaryKey: ['id'])
        .eq('status', OrderStatus.pending.toMap)
        .order('created_at', ascending: false);
  }

  /// Subscribes to lightweight Postgres change events on `public.orders`
  /// without pulling an initial full-table snapshot of historical orders.
  RealtimeChannel subscribeToSellerOrders(
    String sellerId, {
    required void Function(bool isNewPending) onRelevantEvent,
  }) {
    final channel = _client.channel('driver_orders_$sellerId');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'orders',
          callback: (payload) {
            final record = payload.newRecord.isNotEmpty
                ? payload.newRecord
                : payload.oldRecord;
            final drv = record['driver_id']?.toString();
            final prevDrv = payload.oldRecord['driver_id']?.toString();
            if (drv != null && drv != sellerId && prevDrv != sellerId) {
              return;
            }
            final isNewPending =
                payload.eventType == PostgresChangeEvent.insert &&
                record['status']?.toString() == 'pending' &&
                (drv == null || drv == sellerId);
            onRelevantEvent(isNewPending);
          },
        )
        .subscribe();
    return channel;
  }

  // ✅✅✅ FIXED METHOD - Correctly handles JSONB 'items' column in orders table ✅✅✅
  Future<List<Map<String, dynamic>>> getOrderItems(String orderId) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        // ✅ CORRECT QUERY: Fetch 'items' JSONB column from orders table
        final dynamic response = await _client
            .from('orders')
            .select('items')
            .eq('id', orderId)
            .single();

        // ✅ Safely extract and parse items (handles both List and String types)
        dynamic itemsRaw = response['items'];

        // If itemsRaw is a String (JSON-encoded), decode it
        if (itemsRaw is String) {
          try {
            itemsRaw = json.decode(itemsRaw);
          } catch (e) {
            debugPrint('Error decoding items JSON string: $e');
            itemsRaw = [];
          }
        }

        // Ensure we have a List
        if (itemsRaw is! List) {
          debugPrint('Unexpected items type: ${itemsRaw.runtimeType}');
          return [];
        }

        // ✅ Transform items to consistent format expected by UI
        return (itemsRaw).map((item) {
          final Map<String, dynamic> itemMap = item is Map
              ? Map<String, dynamic>.from(item)
              : {};

          // Handle different possible item structures (flexible parsing)
          final String productName =
              itemMap['product_name']?.toString() ??
              itemMap['name']?.toString() ??
              'Unknown Product';

          final int quantity =
              (itemMap['quantity'] as num?)?.toInt() ??
              (itemMap['qty'] as num?)?.toInt() ??
              1;

          final double price =
              (itemMap['price'] as num?)?.toDouble() ??
              (itemMap['unit_price'] as num?)?.toDouble() ??
              0.0;

          final double totalPrice =
              (itemMap['total_price'] as num?)?.toDouble() ??
              (price * quantity);

          return {
            'product_name': productName,
            'quantity': quantity,
            'price': price,
            'unit_price': price,
            'discount_percent':
                (itemMap['discount_percent'] as num?)?.toDouble() ?? 0.0,
            'brand':
                itemMap['brand']?.toString() ??
                itemMap['product_brand']?.toString() ??
                '',
            'reference':
                itemMap['reference']?.toString() ??
                itemMap['product_reference']?.toString() ??
                '',
            'total_price': totalPrice,
          };
        }).toList();
      } catch (e) {
        debugPrint('Remote fetch items failed: $e');
      }
    }

    // ✅ Local fallback (for offline mode)
    final localData = await _db.query(
      'orders',
      where: 'id = ?',
      whereArgs: [orderId],
    );
    if (localData.isNotEmpty) {
      dynamic itemsJson =
          localData.first['items_json'] ?? localData.first['items'];
      if (itemsJson != null) {
        try {
          if (itemsJson is String) {
            itemsJson = json.decode(itemsJson);
          }
          if (itemsJson is List) {
            return (itemsJson).map((item) {
              final Map<String, dynamic> itemMap = item is Map
                  ? Map<String, dynamic>.from(item)
                  : {};
              final double unitPrice =
                  (itemMap['price'] as num?)?.toDouble() ??
                  (itemMap['unit_price'] as num?)?.toDouble() ??
                  0.0;
              final int qty = (itemMap['quantity'] as num?)?.toInt() ?? 1;
              return {
                'product_name':
                    itemMap['product_name']?.toString() ??
                    itemMap['name']?.toString() ??
                    'Unknown',
                'quantity': qty,
                'price': unitPrice,
                'unit_price': unitPrice,
                'discount_percent':
                    (itemMap['discount_percent'] as num?)?.toDouble() ?? 0.0,
                'brand':
                    itemMap['brand']?.toString() ??
                    itemMap['product_brand']?.toString() ??
                    '',
                'reference':
                    itemMap['reference']?.toString() ??
                    itemMap['product_reference']?.toString() ??
                    '',
                'total_price':
                    (itemMap['total_price'] as num?)?.toDouble() ??
                    (unitPrice * qty),
              };
            }).toList();
          }
        } catch (e) {
          debugPrint('Error parsing local items: $e');
        }
      }
    }
    return [];
  }

  Future<void> updateOrderItems(
    String orderId,
    List<Map<String, dynamic>> items,
    double totalAmount,
  ) async {
    if (items.isEmpty) {
      throw Exception('La commande doit contenir au moins un article.');
    }
    for (final it in items) {
      final q = (it['quantity'] as num?)?.toInt() ?? 0;
      if (q < 1) {
        throw Exception(
          'Quantité invalide : chaque article doit avoir qty >= 1.',
        );
      }
    }

    final localRows = await _db.query(
      'orders',
      where: 'id = ?',
      whereArgs: [orderId],
    );
    if (localRows.isNotEmpty) {
      final localStatus =
          localRows.first['status']?.toString().toLowerCase() ?? 'pending';
      if (localStatus == 'delivered' || localStatus == 'cancelled') {
        throw Exception(
          'Impossible de modifier une commande déjà livrée ou annulée.',
        );
      }
    }

    final normalizedItems = items.map((it) {
      final copy = Map<String, dynamic>.from(it);
      final qty = (copy['quantity'] as num?)?.toInt() ?? 1;
      final disc = ((copy['discount_percent'] as num?)?.toDouble() ?? 0.0)
          .clamp(0.0, 100.0);
      final unit =
          (copy['unit_price'] as num?)?.toDouble() ??
          (qty > 0
              ? (((copy['total_price'] as num?)?.toDouble() ?? 0.0) / qty)
              : 0.0);
      final lineTotal =
          ((unit * qty * (1.0 - disc / 100.0)) * 100).roundToDouble() / 100.0;
      copy['quantity'] = qty;
      copy['unit_price'] = unit;
      copy['discount_percent'] = disc;
      copy['total_price'] = lineTotal;
      return copy;
    }).toList();

    final safeTotal = normalizedItems.fold<double>(
      0.0,
      (sum, it) => sum + ((it['total_price'] as num?)?.toDouble() ?? 0.0),
    );
    final roundedTotal = (safeTotal * 100).roundToDouble() / 100.0;
    final data = {'items': normalizedItems, 'total_amount': roundedTotal};

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final remoteCheck = await _client
            .from('orders')
            .select('status')
            .eq('id', orderId)
            .maybeSingle();
        final remoteStatus =
            remoteCheck?['status']?.toString().toLowerCase() ?? '';
        if (remoteStatus == 'delivered' || remoteStatus == 'cancelled') {
          throw Exception(
            'Impossible de modifier une commande déjà livrée ou annulée.',
          );
        }

        await _client.from('orders').update(data).eq('id', orderId);
        await _db.database.then(
          (db) => db.update(
            'orders',
            {
              'total_amount': roundedTotal,
              'items_json': json.encode(normalizedItems),
              'is_synced': 1,
            },
            where: 'id = ?',
            whereArgs: [orderId],
          ),
        );
        return;
      } catch (e) {
        if (e.toString().contains('livrée') ||
            e.toString().contains('annulée')) {
          rethrow;
        }
        debugPrint('Remote update failed, falling back to offline: $e');
      }
    }

    // Offline / Failed path
    await _db.database.then(
      (db) => db.update(
        'orders',
        {
          'total_amount': roundedTotal,
          'items_json': json.encode(normalizedItems),
          'is_synced': 0,
        },
        where: 'id = ?',
        whereArgs: [orderId],
      ),
    );

    await _db.addToSyncQueue('orders', orderId, 'UPDATE', data);
  }

  Future<void> acceptOrder({
    required String orderId,
    required String driverId,
    required DateTime deliveryDate,
  }) async {
    debugPrint('🚨 [DIAGNOSTIC] acceptOrder called for ID: $orderId');

    final data = {
      'driver_id': driverId,
      'status': OrderStatus.confirmed.toMap,
      'delivery_date': deliveryDate.toIso8601String(),
    };

    final connected = await _connectivity.isConnected();
    if (!connected) {
      throw Exception(
        'Connexion internet requise pour accepter une commande client.',
      );
    }

    final rpcRes = await _client.rpc(
      'accept_order_atomic',
      params: {
        'p_order_id': orderId,
        'p_delivery_date': deliveryDate.toIso8601String(),
      },
    );

    final customerId =
        (rpcRes is Map ? rpcRes['customer_id'] : null) as String?;

    // STEP 2: Notification on Acceptance
    if (customerId != null && customerId.isNotEmpty) {
      await NotificationService.sendOrderAcceptedNotification(
        customerId: customerId,
        orderId: orderId,
        deliveryDate: deliveryDate,
      );
    }

    await _db.database.then(
      (db) => db.update(
        'orders',
        {...data, 'is_synced': 1},
        where: 'id = ?',
        whereArgs: [orderId],
      ),
    );
  }

  Future<void> startDelivery({required String orderId}) async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      throw Exception('Connexion internet requise pour démarrer la livraison.');
    }

    final rpcRes = await _client.rpc(
      'start_order_delivery_atomic',
      params: {'p_order_id': orderId},
    );

    final customerId = (rpcRes is Map ? rpcRes['customer_id'] : null)
        ?.toString();

    final shortOrderRef = orderId.length > 8
        ? orderId.substring(0, 8)
        : orderId;
    if (customerId != null && customerId.isNotEmpty) {
      try {
        await _client.rpc(
          'send_notification',
          params: {
            'user_id': customerId,
            'title': 'Livraison en cours 🚚',
            'body': 'Votre commande #$shortOrderRef est en cours de livraison.',
            'data': {'order_id': orderId, 'type': 'order_delivering'},
          },
        );
      } catch (e) {
        debugPrint('Delivering notification skipped (safe): $e');
      }
    }

    await _db.database.then(
      (db) => db.update(
        'orders',
        {'status': OrderStatus.delivering.toMap, 'is_synced': 1},
        where: 'id = ?',
        whereArgs: [orderId],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> getInProgressOrdersOffline(
    String driverId,
  ) async {
    try {
      final rows = await _db.query(
        'orders',
        where:
            "(driver_id = ? OR driver_id IS NULL) AND status IN ('pending', 'confirmed', 'delivering')",
        whereArgs: [driverId],
        orderBy: 'created_at DESC',
      );
      return rows.map((row) {
        final copy = Map<String, dynamic>.from(row);
        final rawItems = row['items_json'];
        if (rawItems is String && rawItems.isNotEmpty) {
          try {
            copy['items'] = json.decode(rawItems);
          } catch (_) {
            copy['items'] = const [];
          }
        }
        return copy;
      }).toList();
    } catch (e) {
      debugPrint('Error fetching offline in-progress orders: $e');
      return [];
    }
  }

  Future<void> updateCustomerDebtOptimistic(
    String customerId,
    double delta,
  ) async {
    // ONLY update local cache for Optimistic UI feedback.
    // DO NOT call RPC or add to SyncQueue. The Supabase Database Trigger
    // will calculate the definitive debt when the transaction is synced.
    try {
      final localProfile = await _db.query(
        DbConstants.profiles,
        where: 'id = ?',
        whereArgs: [customerId],
      );

      if (localProfile.isNotEmpty) {
        final currentDebt =
            (localProfile.first['total_debt'] as num?)?.toDouble() ?? 0.0;
        final newDebt = currentDebt + delta;

        // Update local SQLite cache ONLY. Do not mark as unsynced to avoid
        // overwriting the server's authoritative trigger calculation.
        await _db.update(DbConstants.profiles, {
          'total_debt': newDebt,
        }, customerId);
      }
    } catch (e) {
      debugPrint('Error updating local debt: $e');
    }
  }

  Future<bool> confirmDelivery({
    required String orderId,
    required double paidAmount,
    required double totalAmount,
    required double discount,
    String? customerId,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) throw Exception('User not authenticated');

    // 1. SAFETY CHECK: Prevent double-delivery (Local check)
    final localOrder = await _db.query(
      'orders',
      where: 'id = ?',
      whereArgs: [orderId],
    );

    if (localOrder.isNotEmpty &&
        localOrder.first['status'] == OrderStatus.delivered.toMap) {
      throw Exception('Order already delivered — debt already calculated');
    }

    String? targetCustomerId =
        customerId ??
        (localOrder.isNotEmpty
            ? localOrder.first['customer_id'] as String?
            : null);
    if (targetCustomerId == null) {
      throw Exception('Customer ID is required');
    }

    final double cleanTotal = (totalAmount * 100).roundToDouble() / 100;
    final double cleanDiscount =
        ((discount < 0
                    ? 0.0
                    : (discount > cleanTotal ? cleanTotal : discount)) *
                100)
            .roundToDouble() /
        100;
    final double cleanPaid =
        (paidAmount < 0 ? 0.0 : paidAmount * 100).roundToDouble() / 100;

    final connected = await _connectivity.isConnected();

    if (connected) {
      try {
        if (cleanPaid > 0) {
          await CashRegisterService().ensureOpenRegister();
        }

        // Atomic Server RPC handles:
        // 1. Order locking & delivered guard
        // 2. Transaction header + items insert (triggering FIFO + debt + cashbox)
        // 3. Updating orders.status = 'delivered'
        await _client.rpc(
          'confirm_order_delivery',
          params: {
            'p_order_id': orderId,
            'p_paid_amount': cleanPaid,
            'p_total_amount': cleanTotal,
            'p_discount': cleanDiscount,
            'p_driver_id': user.id,
            'p_customer_id': targetCustomerId,
            'p_payment_method': 'cash',
          },
        );

        // Update local database on success
        await _db.update('orders', {
          'status': OrderStatus.delivered.toMap,
          'paid_amount': cleanPaid,
          'total_amount': cleanTotal,
          'delivered_at': DateTime.now().toUtc().toIso8601String(),
          'delivered_by': user.id,
          'is_synced': 1,
        }, orderId);

        // Send delivery notification (Safe failure)
        _sendDeliveryNotification(orderId, deliveryDate: DateTime.now());

        return true;
      } on TimeoutException {
        // 🛡️ IDEMPOTENT RETRY: Check actual status before failing
        try {
          final remoteOrder = await _client
              .from('orders')
              .select('status')
              .eq('id', orderId)
              .single();

          if (remoteOrder['status'] == OrderStatus.delivered.toMap) {
            // Success despite timeout
            await _db.update('orders', {
              'status': OrderStatus.delivered.toMap,
              'is_synced': 1,
            }, orderId);
            return true;
          }
        } catch (e) {
          debugPrint('Status check after timeout failed: $e');
        }
        rethrow;
      } catch (e) {
        debugPrint('Error in confirmDelivery: $e');
        if (e.toString().contains('already delivered')) {
          // Sync local status if server says it's delivered
          await _db.update('orders', {
            'status': OrderStatus.delivered.toMap,
            'is_synced': 1,
          }, orderId);
        }
        rethrow;
      }
    }

    // ⚡ OFFLINE MODE: Queue atomic RPC invocation instead of raw orders update
    final rpcParams = {
      'p_order_id': orderId,
      'p_paid_amount': cleanPaid,
      'p_total_amount': cleanTotal,
      'p_discount': cleanDiscount,
      'p_driver_id': user.id,
      'p_customer_id': targetCustomerId,
      'p_payment_method': 'cash',
    };

    final localOrderUpdate = {
      'status': OrderStatus.delivered.toMap,
      'paid_amount': cleanPaid,
      'total_amount': cleanTotal,
      'delivered_at': DateTime.now().toUtc().toIso8601String(),
      'delivered_by': user.id,
      'is_synced': 0,
    };

    await _db.update('orders', localOrderUpdate, orderId);
    await _db.addToSyncQueue(
      'rpc:confirm_order_delivery',
      orderId,
      'RPC',
      rpcParams,
    );

    return true;
  }

  // Helper method for notification (safe failure)
  Future<void> _sendDeliveryNotification(
    String orderId, {
    required DateTime deliveryDate,
  }) async {
    try {
      final orderData = await _client
          .from('orders')
          .select('customer_id')
          .eq('id', orderId)
          .single();

      final customerId = orderData['customer_id'];
      if (customerId == null) return;

      await _client.rpc(
        'send_notification',
        params: {
          'user_id': customerId,
          'title': 'Order Delivered 🚚',
          'body': 'Your order has been delivered successfully! Thank you.',
          'data': {'order_id': orderId, 'type': 'delivery_completed'},
        },
      );
    } catch (e) {
      debugPrint('Notification failed (safe): $e');
    }
  }

  /// Creates a customer order strictly priced server-side via `create_customer_order`
  /// (ignoring any client-supplied prices or discounts). Falls back to offline queue.
  Future<Map<String, dynamic>> createCustomerOrder(
    List<Map<String, dynamic>> items, {
    required String customerId,
    double fallbackTotal = 0.0,
  }) async {
    final connected = await _connectivity.isConnected();
    final clientRequestId = const Uuid().v4();

    final rpcItems = items
        .map(
          (item) => {
            'product_id': item['product_id']?.toString(),
            'quantity': item['quantity'],
          },
        )
        .toList();

    if (connected) {
      try {
        final dynamic response = await _client
            .rpc(
              'create_customer_order',
              params: {
                'p_items': rpcItems,
                'p_client_request_id': clientRequestId,
              },
            )
            .timeout(const Duration(seconds: 15));

        if (response is Map) {
          final orderMap = Map<String, dynamic>.from(response);
          final orderId = orderMap['id']?.toString() ?? clientRequestId;
          final localMap = {
            'id': orderId,
            'customer_id': orderMap['customer_id']?.toString() ?? customerId,
            'driver_id': null,
            'total_amount':
                (orderMap['total_amount'] as num?)?.toDouble() ?? fallbackTotal,
            'paid_amount': 0.0,
            'status': orderMap['status']?.toString() ?? 'pending',
            'created_at':
                orderMap['created_at']?.toString() ??
                DateTime.now().toUtc().toIso8601String(),
            'items_json': json.encode(orderMap['items'] ?? items),
            'is_synced': 1,
          };
          await _db.insert('orders', localMap);
          return {
            'id': orderId,
            'total_amount': localMap['total_amount'],
            'items': orderMap['items'] ?? items,
            'created_at': localMap['created_at'],
          };
        }
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        // Do not mask real server validation/auth blocks as offline errors
        if (errStr.contains('désactivé') ||
            errStr.contains('authentification') ||
            errStr.contains('invalide') ||
            errStr.contains('introuvable') ||
            errStr.contains('au moins un article')) {
          rethrow;
        }
        debugPrint(
          'Remote createCustomerOrder failed, falling back to local: $e',
        );
      }
    }

    final localId = 'offline_$clientRequestId';
    final createdAt = DateTime.now().toUtc().toIso8601String();
    final localMap = {
      'id': localId,
      'customer_id': customerId,
      'driver_id': null,
      'total_amount': fallbackTotal,
      'paid_amount': 0.0,
      'status': 'pending',
      'created_at': createdAt,
      'items_json': json.encode(items),
      'is_synced': 0,
    };

    await _db.insert('orders', localMap);
    await _db.addToSyncQueue('rpc:create_customer_order', localId, 'RPC', {
      'p_items': rpcItems,
      'p_client_request_id': clientRequestId,
    }, ownerUserId: customerId);

    return {
      'id': localId,
      'total_amount': fallbackTotal,
      'items': items,
      'created_at': createdAt,
    };
  }

  Future<String> createOrder(Map<String, dynamic> orderData) async {
    final customerId =
        orderData['customer_id']?.toString() ??
        _client.auth.currentUser?.id ??
        '';
    final rawItems = List<Map<String, dynamic>>.from(
      (orderData['items'] as List? ?? const []).whereType<Map>(),
    );
    final res = await createCustomerOrder(
      rawItems,
      customerId: customerId,
      fallbackTotal: (orderData['total_amount'] as num?)?.toDouble() ?? 0.0,
    );
    return res['id'].toString();
  }

  // 🛠️ SELF-HEALING: Reconcile local 'offline_' orders with fetched remote orders
  // This fixes the duplication bug where the app shows both pending (offline) and confirmed (synced) orders.
  Future<void> _reconcileLocalDuplicates(List<Order> remoteOrders) async {
    try {
      final localOfflineOrders = await _db.query(
        'orders',
        where: "id LIKE 'offline_%'",
      );

      if (localOfflineOrders.isEmpty) return;

      int reconciledCount = 0;

      for (var local in localOfflineOrders) {
        final localId = local['id'] as String;
        final localAmount = (local['total_amount'] as num).toDouble();
        final localCustomerId = local['customer_id'] as String;
        final localDateStr = local['created_at'] as String;
        final localDate = DateTime.parse(localDateStr);

        // Find a matching remote order
        // Criteria: Same customer, Same amount, Created within 10 minutes of each other
        final match = remoteOrders.where((remote) {
          if (remote.customerId != localCustomerId) return false;
          if ((remote.totalAmount - localAmount).abs() > 0.01) return false;

          final timeDifference = remote.createdAt
              .difference(localDate)
              .inMinutes
              .abs();
          // Relaxed window to 24 hours to catch "yesterday's" duplicates
          return timeDifference < 1440;
        }).firstOrNull;

        if (match != null) {
          debugPrint(
            'RECONCILE: Found match for $localId -> ${match.id}. Deleting local duplicate.',
          );

          // 1. Delete from Orders table
          await _db.delete('orders', localId);

          // 2. Remove from Sync Queue (prevent re-sync attempts)
          await _db.removeFromSyncQueue('orders', localId);

          // 3. NEW: Also purge from local archive (SharedPreferences)
          await _localStorage.deleteOrderFromLocalArchive(
            localId,
            localCustomerId,
          );

          reconciledCount++;
        }
      }

      if (reconciledCount > 0) {
        debugPrint(
          'RECONCILE: Successfully cleaned up $reconciledCount duplicate orders.',
        );
      }
    } catch (e) {
      debugPrint('RECONCILE ERROR: $e');
    }
  }
}
