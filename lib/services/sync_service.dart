import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'connectivity_service.dart';
import 'database_service.dart';

class SyncService {
  static final SyncService _instance = SyncService._internal();
  factory SyncService() => _instance;

  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final SupabaseClient _supabase = Supabase.instance.client;

  StreamSubscription? _connectivitySubscription;
  bool _isSyncing = false;

  SyncService._internal();

  void init() {
    _connectivitySubscription =
        _connectivity.connectivityStream.listen((results) {
      final isConnected = results.any((res) => res != ConnectivityResult.none);
      if (isConnected) {
        processSyncQueue();
      }
    });
  }

  void dispose() {
    _connectivitySubscription?.cancel();
  }

  Future<void> processSyncQueue() async {
    if (_isSyncing) return;
    _isSyncing = true;

    try {
      final pendingItems = await _db
          .query('sync_queue', where: "status = ?", whereArgs: ['PENDING']);

      for (var item in pendingItems) {
        final success = await _syncItem(item);
        if (success) {
          await _db.database.then((db) => db.update(
              'sync_queue', {'status': 'SYNCED'},
              where: 'id = ?', whereArgs: [item['id']]));

          // Mark the actual record as synced too
          await _db.database.then((db) => db.update(
              item['table_name'], {'is_synced': 1},
              where: 'id = ?', whereArgs: [item['record_id']]));
        }
      }
    } catch (e) {
      debugPrint('Sync Error: $e');
    } finally {
      _isSyncing = false;
    }
  }

  Future<bool> _syncItem(Map<String, dynamic> item) async {
    final tableName = item['table_name'];
    final action = item['action'];
    final data = json.decode(item['data']) as Map<String, dynamic>;
    final recordId = item['record_id'];

    try {
      if (action == 'INSERT') {
        // Remove local-only fields before syncing
        final syncData = Map<String, dynamic>.from(data)
          ..remove('is_synced')
          ..remove('items_json');

        // Handle items if present (flatten or separate calls)
        // Note: For orders/purchases, we store items as JSON in the local table for simplicity,
        // but remote might have a relationship. Assuming schema matches for now.

        await _supabase.from(tableName).upsert(syncData);
      } else if (action == 'UPDATE') {
        final syncData = Map<String, dynamic>.from(data)
          ..remove('is_synced')
          ..remove('items_json');
        await _supabase.from(tableName).update(syncData).eq('id', recordId);
      }
      return true;
    } catch (e) {
      debugPrint('Error syncing record $recordId in $tableName: $e');
      return false;
    }
  }
}
