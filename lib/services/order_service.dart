import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/order.dart';
import '../models/enums.dart';
import 'connectivity_service.dart';
import 'database_service.dart';

class OrderService {
  final SupabaseClient _client = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();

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

        final orders =
            (response as List).map((json) => Order.fromJson(json)).toList();
        // Cache locally
        for (var order in orders) {
          await _db.insert('orders', {
            'id': order.id,
            'customer_id': order.customerId,
            'driver_id': order.driverId,
            'total_amount': order.totalAmount,
            'paid_amount': order.paidAmount,
            'status': order.status.toMap,
            'created_at': order.createdAt?.toIso8601String(),
            'delivered_at': order.deliveredAt?.toIso8601String(),
            'delivered_by': order.deliveredBy,
            'delivery_date': order.deliveryDate,
            'is_synced': 1
          });
        }
        return orders;
      } catch (e) {
        debugPrint('Remote fetch failed, falling back to local: $e');
      }
    }

    final localData = await _db
        .query('orders', where: 'customer_id = ?', whereArgs: [userId]);
    return localData.map((json) => Order.fromJson(json)).toList();
  }

  Future<List<Order>> getAllOrders(String userId) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('orders')
            .select()
            .eq('customer_id', userId)
            .order('created_at', ascending: false);

        final orders =
            (response as List).map((json) => Order.fromJson(json)).toList();
        for (var order in orders) {
          await _db.insert('orders', {
            'id': order.id,
            'customer_id': order.customerId,
            'driver_id': order.driverId,
            'total_amount': order.totalAmount,
            'paid_amount': order.paidAmount,
            'status': order.status.toMap,
            'created_at': order.createdAt?.toIso8601String(),
            'delivered_at': order.deliveredAt?.toIso8601String(),
            'delivered_by': order.deliveredBy,
            'delivery_date': order.deliveryDate,
            'is_synced': 1
          });
        }
        return orders;
      } catch (e) {
        debugPrint('Remote fetch failed, falling back to local: $e');
      }
    }

    final localData = await _db
        .query('orders', where: 'customer_id = ?', whereArgs: [userId]);
    return localData.map((json) => Order.fromJson(json)).toList();
  }

  Future<Map<String, double>> getOrderStats(String userId) async {
    final orders = await getAllOrders(userId);
    double totalSpent = 0;
    double debt = 0;

    for (var order in orders) {
      if (order.status == OrderStatus.delivered) {
        totalSpent += order.totalAmount;
        debt += (order.totalAmount - order.paidAmount);
      }
    }

    return {
      'totalSpent': totalSpent,
      'debt': debt,
    };
  }

  Future<double> getDebt(String userId) async {
    final stats = await getOrderStats(userId);
    return stats['debt'] ?? 0.0;
  }

  Future<int> getPendingOrdersCountForDriver(String driverId) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('orders')
            .select('id')
            .or('driver_id.eq.$driverId,driver_id.is.null')
            .neq('status', OrderStatus.delivered.toMap);

        return (response as List).length;
      } catch (e) {
        debugPrint('Remote count failed, falling back to local: $e');
      }
    }

    final localData = await _db.query('orders',
        where: "(driver_id = ? OR driver_id IS NULL) AND status != ?",
        whereArgs: [driverId, OrderStatus.delivered.toMap]);
    return localData.length;
  }

  Stream<List<Map<String, dynamic>>> getOrderStream(String userId) {
    return _client
        .from('orders')
        .stream(primaryKey: ['id'])
        .eq('customer_id', userId)
        .order('created_at', ascending: false);
  }

  Future<List<Map<String, dynamic>>> getOrderItems(String orderId) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final dynamic response = await _client
            .from('orders')
            .select('items')
            .eq('id', orderId)
            .single();

        return List<Map<String, dynamic>>.from(
            response['items'] as List? ?? []);
      } catch (e) {
        debugPrint('Remote fetch items failed: $e');
      }
    }

    final localData =
        await _db.query('orders', where: 'id = ?', whereArgs: [orderId]);
    if (localData.isNotEmpty && localData.first['items_json'] != null) {
      return List<Map<String, dynamic>>.from(
          json.decode(localData.first['items_json']));
    }
    return [];
  }

  Future<void> updateOrderItems(String orderId,
      List<Map<String, dynamic>> items, double totalAmount) async {
    final data = {
      'items': items,
      'total_amount': totalAmount,
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _client.from('orders').update(data).eq('id', orderId);
        await _db.database.then((db) => db.update(
            'orders',
            {
              'total_amount': totalAmount,
              'items_json': json.encode(items),
              'is_synced': 1
            },
            where: 'id = ?',
            whereArgs: [orderId]));
        return;
      } catch (e) {
        debugPrint('Remote update failed, falling back to offline: $e');
      }
    }

    // Offline / Failed path
    await _db.database.then((db) => db.update(
        'orders',
        {
          'total_amount': totalAmount,
          'items_json': json.encode(items),
          'is_synced': 0
        },
        where: 'id = ?',
        whereArgs: [orderId]));

    await _db.addToSyncQueue('orders', orderId, 'UPDATE', data);
  }

  Future<void> acceptOrder(
      String orderId, String driverId, DateTime deliveryDate) async {
    final data = {
      'driver_id': driverId,
      'status': OrderStatus.shipped.toMap,
      'delivery_date': deliveryDate.toIso8601String(),
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _client.from('orders').update(data).eq('id', orderId);
        await _db.database.then((db) => db.update(
            'orders', {...data, 'is_synced': 1},
            where: 'id = ?', whereArgs: [orderId]));
        return;
      } catch (e) {
        debugPrint('Remote accept failed, falling back to offline: $e');
      }
    }

    await _db.database.then((db) => db.update(
        'orders', {...data, 'is_synced': 0},
        where: 'id = ?', whereArgs: [orderId]));
    await _db.addToSyncQueue('orders', orderId, 'UPDATE', data);
  }

  Future<void> confirmDelivery(
      String orderId, double paidAmount, double totalAmount) async {
    final data = {
      'status': OrderStatus.delivered.toMap,
      'paid_amount': paidAmount,
      'total_amount': totalAmount,
      'delivered_at': DateTime.now().toIso8601String(),
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _client.from('orders').update(data).eq('id', orderId);
        await _db.database.then((db) => db.update(
            'orders', {...data, 'is_synced': 1},
            where: 'id = ?', whereArgs: [orderId]));
        return;
      } catch (e) {
        debugPrint('Remote delivery confirmation failed: $e');
      }
    }

    await _db.database.then((db) => db.update(
        'orders', {...data, 'is_synced': 0},
        where: 'id = ?', whereArgs: [orderId]));
    await _db.addToSyncQueue('orders', orderId, 'UPDATE', data);
  }

  Future<void> createOrder(Map<String, dynamic> orderData) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final response = await _client
            .from('orders')
            .insert(orderData)
            .select('id')
            .single() as Map<String, dynamic>;
        final orderId = response['id'] as String;
        await _db.insert('orders', {
          ...orderData,
          'id': orderId,
          'items_json': json.encode(orderData['items']),
          'is_synced': 1
        });
        return;
      } catch (e) {
        debugPrint('Remote create failed: $e');
      }
    }

    final localId = 'offline_${DateTime.now().millisecondsSinceEpoch}';
    await _db.insert('orders', {
      ...orderData,
      'id': localId,
      'items_json': json.encode(orderData['items']),
      'is_synced': 0
    });
    await _db.addToSyncQueue('orders', localId, 'INSERT', orderData);
  }
}
