import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:uuid/uuid.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'driver_permission_service.dart';
import 'local_storage_service.dart';
import 'product_service.dart';
import 'rpc_retry_helper.dart';
import 'storage_service.dart';
import '../utils/constants.dart';

class SyncMapping {
  final String oldId;
  final String newId;
  final String tableName;
  SyncMapping(this.oldId, this.newId, this.tableName);
}

class SyncService {
  static final SyncService _instance = SyncService._internal();
  factory SyncService() => _instance;

  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final SupabaseClient _supabase = Supabase.instance.client;
  final LocalStorageService _localStorage = LocalStorageService();

  final _syncController = StreamController<SyncMapping>.broadcast();
  Stream<SyncMapping> get syncStream => _syncController.stream;

  final _blockedPermissionController = StreamController<String>.broadcast();
  Stream<String> get blockedPermissionStream =>
      _blockedPermissionController.stream;

  bool _isPermissionDeniedError(Object e) {
    if (e is PostgrestException && e.code == '42501') return true;
    final msg = e.toString();
    return msg.contains('42501') ||
        msg.contains('Permission requise') ||
        msg.contains('Accès refusé');
  }

  StreamSubscription? _connectivitySubscription;
  bool _isSyncing = false;
  bool _isInitialized = false;

  SyncService._internal();

  bool get _isStaffCaller {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return false;
    final role = StorageService().getUserRoleForUser(uid);
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  /// Initializes offline queue sync listener strictly for authenticated staff.
  Future<void> init() async {
    await _db.ensureSchema();
    if (!_isStaffCaller) return;
    if (_isInitialized) return;
    _isInitialized = true;

    await _connectivitySubscription?.cancel();
    _connectivitySubscription = _connectivity.connectivityStream.listen((
      results,
    ) {
      final isConnected = results.any((res) => res != ConnectivityResult.none);
      if (isConnected) {
        processSyncQueue();
      }
    });

    // Trigger initial sync on staff session start
    processSyncQueue();
  }

  void resetOnSignOut() {
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _isInitialized = false;
    _isSyncing = false;
  }

  void dispose() {
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _isInitialized = false;
  }

  static int _tablePriority(String tableName) {
    if (tableName == DbConstants.profiles) return 0;
    if (tableName == DbConstants.orders ||
        tableName == 'transactions' ||
        tableName == 'pre_orders' ||
        tableName == 'cash_registers') {
      return 1;
    }
    if (tableName == DbConstants.transactionItems ||
        tableName == 'pre_order_items' ||
        tableName == DbConstants.cashTransactions) {
      return 2;
    }
    if (tableName.startsWith('rpc:')) return 3;
    return 2;
  }

  static bool _isTempId(String? id) {
    if (id == null) return false;
    return id.startsWith('temp_') ||
        id.startsWith('offline_') ||
        id.startsWith('off_supp_') ||
        id.startsWith('off_cust_') ||
        id.startsWith('reg_');
  }

  static String _resolveOfflineUuid(String id) {
    if (_isTempId(id)) {
      return const Uuid().v5(Namespace.url.value, id);
    }
    return id;
  }

  Future<void> _remapQueuedFk(
    String targetTable,
    String jsonKey,
    String oldId,
    String newId,
  ) async {
    final pendingRows = await _db.query(
      DbConstants.syncQueue,
      where: 'table_name = ? AND status = ?',
      whereArgs: [targetTable, 'PENDING'],
    );
    for (var row in pendingRows) {
      final rowData = json.decode(row['data']) as Map<String, dynamic>;
      if (rowData[jsonKey]?.toString() == oldId) {
        rowData[jsonKey] = newId;
        await _db.database.then(
          (db) => db.update(
            DbConstants.syncQueue,
            {'data': json.encode(rowData)},
            where: 'id = ?',
            whereArgs: [row['id']],
          ),
        );
      }
    }
  }

  Future<void> processSyncQueue() async {
    if (_isSyncing) {
      debugPrint('SYNC: Already in progress, skipping.');
      return;
    }
    final currentUid = _supabase.auth.currentUser?.id;
    if (currentUid == null || currentUid.isEmpty) {
      return;
    }
    _isSyncing = true;
    debugPrint('SYNC: Starting processSyncQueue...');

    try {
      await _db.ensureSchema();
      final rawPendingItems = await _db
          .query(
            DbConstants.syncQueue,
            where: 'status = ? AND owner_user_id = ?',
            whereArgs: ['PENDING', currentUid],
            orderBy: 'id ASC',
          )
          .timeout(const Duration(seconds: 10));

      // Sort parent tables before child tables & RPCs while preserving FIFO order within each rank
      final pendingItems = List<Map<String, dynamic>>.from(rawPendingItems)
        ..sort((a, b) {
          final pa = _tablePriority(a['table_name'].toString());
          final pb = _tablePriority(b['table_name'].toString());
          if (pa != pb) return pa.compareTo(pb);
          return (a['id'] as int).compareTo(b['id'] as int);
        });

      debugPrint('SYNC: Found ${pendingItems.length} pending items.');

      for (var initialItem in pendingItems) {
        final itemId = initialItem['id'];
        try {
          debugPrint(
            'SYNC: Processing item $itemId (${initialItem['table_name']})...',
          );

          // 🔄 REFETCH item
          final items = await _db
              .query(
                DbConstants.syncQueue,
                where: 'id = ?',
                whereArgs: [itemId],
              )
              .timeout(const Duration(seconds: 5));

          if (items.isEmpty) continue;
          final item = items.first;

          final result = await _syncItemDetails(item).timeout(
            const Duration(seconds: 30),
            onTimeout: () => throw TimeoutException('Sync timed out after 30s'),
          );
          if (result != null) {
            final newId = result['id']?.toString();
            final oldId = item['record_id'].toString();
            final tableName = item['table_name'].toString();

            await _db.database.then(
              (db) => db.update(
                DbConstants.syncQueue,
                {'status': 'SYNCED'},
                where: 'id = ?',
                whereArgs: [item['id']],
              ),
            );

            if (tableName == 'rpc:create_customer_order') {
              if (newId != null && _isTempId(oldId)) {
                try {
                  final db = await _db.database;
                  final updateFields = <String, dynamic>{
                    'id': newId,
                    'is_synced': 1,
                  };
                  if (result['total_amount'] != null) {
                    updateFields['total_amount'] =
                        (result['total_amount'] as num).toDouble();
                  }
                  if (result['items'] != null) {
                    updateFields['items_json'] = json.encode(result['items']);
                  }
                  await db.update(
                    DbConstants.orders,
                    updateFields,
                    where: 'id = ?',
                    whereArgs: [oldId],
                  );
                } catch (_) {}
                final customerId = result['customer_id']?.toString();
                if (customerId != null && customerId.isNotEmpty) {
                  await _localStorage.deleteOrderFromLocalArchive(
                    oldId,
                    customerId,
                  );
                }
              }
              _syncController.add(
                SyncMapping(oldId, newId ?? oldId, DbConstants.orders),
              );
              continue;
            }

            if (tableName.startsWith('rpc:')) {
              _syncController.add(
                SyncMapping(oldId, newId ?? oldId, tableName),
              );
              continue;
            }

            // If the remote gave us a new real ID (replacing a temp one)
            if (newId != null && _isTempId(oldId)) {
              try {
                await _db.database.then(
                  (db) => db.update(
                    tableName,
                    {'id': newId, 'is_synced': 1},
                    where: 'id = ?',
                    whereArgs: [oldId],
                  ),
                );

                // 📦 Cleanup from local archive
                if (tableName == DbConstants.orders) {
                  final data =
                      json.decode(item['data']) as Map<String, dynamic>;
                  final customerId = data['customer_id'];
                  if (customerId != null) {
                    await _localStorage.deleteOrderFromLocalArchive(
                      oldId,
                      customerId,
                    );
                  }
                }

                // Remap dependent foreign keys across pending queue rows & local SQLite cache
                if (tableName == DbConstants.orders) {
                  await _remapQueuedFk(
                    DbConstants.cashTransactions,
                    'order_id',
                    oldId,
                    newId,
                  );
                  await _remapQueuedFk(
                    'rpc:confirm_order_delivery',
                    'p_order_id',
                    oldId,
                    newId,
                  );
                  await _db.database
                      .then(
                        (db) => db.update(
                          'rpc:confirm_order_delivery',
                          {'record_id': newId},
                          where: 'record_id = ?',
                          whereArgs: [oldId],
                        ),
                      )
                      .catchError((_) => 0);
                  await _db.database.then(
                    (db) => db.update(
                      DbConstants.syncQueue,
                      {'record_id': newId},
                      where: 'table_name = ? AND record_id = ? AND status = ?',
                      whereArgs: [
                        'rpc:confirm_order_delivery',
                        oldId,
                        'PENDING',
                      ],
                    ),
                  );
                } else if (tableName == 'transactions') {
                  await _remapQueuedFk(
                    DbConstants.transactionItems,
                    'transaction_id',
                    oldId,
                    newId,
                  );
                  await _remapQueuedFk(
                    'pre_orders',
                    'converted_transaction_id',
                    oldId,
                    newId,
                  );
                  await _db.database
                      .then(
                        (db) => db.update(
                          'transaction_items',
                          {'transaction_id': newId},
                          where: 'transaction_id = ?',
                          whereArgs: [oldId],
                        ),
                      )
                      .catchError((_) => 0);
                } else if (tableName == 'pre_orders') {
                  await _remapQueuedFk(
                    'pre_order_items',
                    'pre_order_id',
                    oldId,
                    newId,
                  );
                  await _db.database
                      .then(
                        (db) => db.update(
                          'pre_order_items',
                          {'pre_order_id': newId},
                          where: 'pre_order_id = ?',
                          whereArgs: [oldId],
                        ),
                      )
                      .catchError((_) => 0);
                } else if (tableName == DbConstants.profiles) {
                  // Remap temporary customer/supplier IDs in local SQLite tables
                  await _db.database
                      .then((db) async {
                        await db.update(
                          DbConstants.orders,
                          {'customer_id': newId},
                          where: 'customer_id = ?',
                          whereArgs: [oldId],
                        );
                        await db.update(
                          'transactions',
                          {'party_id': newId},
                          where: 'party_id = ?',
                          whereArgs: [oldId],
                        );
                        await db.update(
                          'pre_orders',
                          {'party_id': newId},
                          where: 'party_id = ?',
                          whereArgs: [oldId],
                        );
                      })
                      .catchError((_) {});

                  // Remap temporary profile IDs in all dependent PENDING queue items
                  const profileFkMappings = <MapEntry<String, String>>[
                    MapEntry(DbConstants.orders, 'customer_id'),
                    MapEntry('transactions', 'party_id'),
                    MapEntry('pre_orders', 'party_id'),
                    MapEntry('rpc:confirm_order_delivery', 'p_customer_id'),
                    MapEntry('rpc:process_sale_transaction', 'p_customer_id'),
                    MapEntry(
                      'rpc:process_purchase_transaction',
                      'p_supplier_id',
                    ),
                    MapEntry('rpc:process_payment_allocation', 'p_party_id'),
                    MapEntry('rpc:execute_exclusive_payment', 'p_party_id'),
                  ];
                  for (final mapping in profileFkMappings) {
                    await _remapQueuedFk(
                      mapping.key,
                      mapping.value,
                      oldId,
                      newId,
                    );
                  }
                }

                // 🔄 GENERIC: Update all other PENDING items in the queue for the SAME table
                await _db.database.then(
                  (db) => db.update(
                    DbConstants.syncQueue,
                    {'record_id': newId},
                    where: 'table_name = ? AND record_id = ? AND status = ?',
                    whereArgs: [tableName, oldId, 'PENDING'],
                  ),
                );
              } catch (e) {
                if (e.toString().contains('UNIQUE constraint failed') ||
                    e.toString().contains('PRIMARY KEY')) {
                  // Idempotency: If it already exists on the server, just mark local as synced!
                  // Do NOT delete the local record as that causes data loss.
                  debugPrint(
                    'SYNC: Deterministic insert hit Unique Constraint. Assuming already synced.',
                  );
                  await _db.database.then(
                    (db) => db.update(
                      tableName,
                      {'is_synced': 1},
                      where: 'id = ?',
                      whereArgs: [oldId],
                    ),
                  );
                } else {
                  rethrow;
                }
              }
            } else {
              // Normal mark as synced if no ID change (skip tables without is_synced column like item lines)
              if (tableName != DbConstants.transactionItems &&
                  tableName != 'pre_order_items') {
                await _db.database
                    .then(
                      (db) => db.update(
                        tableName,
                        {'is_synced': 1},
                        where: 'id = ?',
                        whereArgs: [oldId],
                      ),
                    )
                    .catchError((_) => 0);
              }
            }

            _syncController.add(SyncMapping(oldId, newId ?? oldId, tableName));
          }
        } catch (e) {
          debugPrint(
            'Sync Item Failed (${initialItem['table_name']} ${initialItem['record_id']}): $e',
          );
          final isPermDenied = _isPermissionDeniedError(e);
          final errorMessage = e is PostgrestException
              ? e.message
              : e.toString();

          try {
            await _db.database.then(
              (db) => db.update(
                DbConstants.syncQueue,
                isPermDenied
                    ? {
                        'status': 'BLOCKED_PERMISSION',
                        'last_error': errorMessage,
                      }
                    : {'last_error': errorMessage},
                where: 'id = ?',
                whereArgs: [itemId],
              ),
            );
          } catch (sqliteError) {
            debugPrint('Failed to record sync error in SQLite: $sqliteError');
          }

          if (isPermDenied) {
            if (!_blockedPermissionController.isClosed) {
              _blockedPermissionController.add(errorMessage);
            }
            DriverPermissionService().refreshPermissions().then((_) {
              if (!DriverPermissionService().canViewBuyingPrice) {
                ProductService().purgeLocalBuyingPrices();
              }
            });
            continue;
          }

          // CIRCUIT BREAKER: Abort queue processing if network dropped
          final errorStr = e.toString();
          if (e is TimeoutException ||
              errorStr.contains('SocketException') ||
              errorStr.contains('ClientException')) {
            debugPrint(
              'SYNC: Network error detected. Aborting queue processing to prevent cascade failures and battery drain.',
            );
            break; // Exit the loop
          }
        }
      }
    } catch (e) {
      debugPrint('Sync Error: $e');
    } finally {
      debugPrint('SYNC: Finished processSyncQueue.');
      _isSyncing = false;
    }
  }

  void resetSyncState() {
    _isSyncing = false;
    debugPrint('SYNC: State manually reset.');
  }

  Future<Map<String, dynamic>?> _syncItemDetails(
    Map<String, dynamic> item,
  ) async {
    final tableName = item['table_name'];
    final action = item['action'];
    final data = json.decode(item['data']) as Map<String, dynamic>;
    final recordId = item['record_id'];
    final ownerUid = item['owner_user_id']?.toString();
    final activeUid = _supabase.auth.currentUser?.id;

    if (activeUid == null || ownerUid != activeUid) {
      throw Exception(
        'Synchronisation bloquée : session utilisateur différente.',
      );
    }

    final isCustomerOnlyAllowed =
        tableName == 'rpc:create_customer_order' ||
        (tableName == DbConstants.orders && action == 'INSERT');
    if (!_isStaffCaller && !isCustomerOnlyAllowed) {
      throw Exception(
        'Synchronisation refusée : rôle staff requis pour $tableName.',
      );
    }

    try {
      if (tableName == 'transactions') {
        _migrateTransactionsSchema(data);
      } else if (tableName == DbConstants.transactionItems) {
        _migrateTransactionItemsSchema(data);
      } else if (tableName == DbConstants.profiles) {
        _migrateProfilesSchema(data);
      }

      if (tableName == DbConstants.orders &&
          action == 'INSERT' &&
          !_isStaffCaller) {
        // Legacy or customer offline order -> route strictly through server-priced RPC
        final rawItems = (data['items'] as List?) ?? const [];
        final rpcItems = rawItems
            .whereType<Map>()
            .map(
              (e) => {
                'product_id': e['product_id']?.toString(),
                'quantity': e['quantity'],
              },
            )
            .toList();
        final reqId =
            data['id']?.toString() ?? _resolveOfflineUuid(recordId.toString());
        final rpcRes = await RpcRetryHelper.executeIdempotentRpc(
          _supabase,
          'create_customer_order',
          params: {'p_items': rpcItems, 'p_client_request_id': reqId},
        );
        if (rpcRes is Map<String, dynamic>) {
          return rpcRes;
        }
        return {'id': reqId};
      }

      if (action == 'RPC' && tableName.toString().startsWith('rpc:')) {
        final rpcName = tableName.toString().substring(4);
        final rpcParams = Map<String, dynamic>.from(data)
          ..removeWhere((k, _) => k.startsWith('_'));
        for (final key in const [
          'p_order_id',
          'p_customer_id',
          'p_supplier_id',
          'p_party_id',
        ]) {
          final val = rpcParams[key];
          if (val is String && _isTempId(val)) {
            rpcParams[key] = _resolveOfflineUuid(val);
          }
        }
        final rpcRes = await RpcRetryHelper.executeIdempotentRpc(
          _supabase,
          rpcName,
          params: rpcParams,
        );
        if (rpcRes is Map<String, dynamic>) {
          return rpcRes;
        }
        return {'id': recordId};
      } else if (action == 'INSERT') {
        // Normal INSERT handling

        // Remove local-only fields before syncing
        final syncData = Map<String, dynamic>.from(data)
          ..remove('is_synced')
          ..remove('items_json');

        // Resolve legacy temp_/offline_/reg_ PK and FKs deterministically to UUIDv5
        if (_isTempId(recordId?.toString())) {
          syncData['id'] = _resolveOfflineUuid(recordId.toString());
        }
        for (final fkKey in const [
          'transaction_id',
          'pre_order_id',
          'order_id',
          'converted_transaction_id',
          'register_id',
          'party_id',
          'customer_id',
          'supplier_id',
        ]) {
          if (syncData[fkKey] is String &&
              _isTempId(syncData[fkKey] as String)) {
            syncData[fkKey] = _resolveOfflineUuid(syncData[fkKey] as String);
          }
        }

        final response = await _supabase
            .from(tableName)
            .upsert(syncData)
            .select('id')
            .single();
        return response;
      } else if (action == 'UPDATE') {
        // Skip updates on offline IDs to avoid UUID parsing errors in Supabase.
        // The app will wait for the INSERT to complete and map the real UUID.
        if (_isTempId(recordId?.toString())) {
          debugPrint(
            'SYNC: Skipping UPDATE for offline record $recordId. Waiting for mapping...',
          );
          return null; // Return null to keep it in queue (PENDING)
        }

        final syncData = Map<String, dynamic>.from(data)
          ..remove('is_synced')
          ..remove('items_json');

        final response = await _supabase
            .from(tableName)
            .update(syncData)
            .eq('id', recordId)
            .select('id')
            .maybeSingle();
        return response ?? {};
      } else if (action == 'DELETE') {
        // Handle DELETE action
        // For offline records, there's nothing to delete on the server if it never synced.
        // Wait, if it's in the sync queue as an offline record, it should have been deleted locally and never reach here if we clean up the queue,
        // but just in case, we check if it's an offline ID.
        if (recordId.toString().startsWith('temp_') ||
            recordId.toString().startsWith('offline_') ||
            recordId.toString().startsWith('reg_')) {
          debugPrint(
            'SYNC: Skipping DELETE for offline record $recordId (never synced).',
          );
          return {};
        }

        await _supabase.from(tableName).delete().eq('id', recordId);
        return {};
      }
      return {};
    } catch (e) {
      debugPrint('Error syncing record $recordId in $tableName: $e');
      rethrow; // Rethrow so processSyncQueue can record the error and continue
    }
  }

  /// 🛡️ Schema Migration Layer: Automatically maps old column names to new ones
  /// This prevents PostgrestException if the sync queue has stale items.
  void _migrateTransactionsSchema(Map<String, dynamic> data) {
    // 1. transactions table renames
    if (data.containsKey('type')) {
      data['category'] = data.remove('type');
    }
    if (data.containsKey('amount')) {
      data['total_amount'] = data.remove('amount');
    }
    if (data.containsKey('seller_id')) {
      data['created_by'] = data.remove('seller_id');
    }
    if (data.containsKey('note')) {
      data['notes'] = data.remove('note');
    }

    // 2. transaction_items table renames
    // (If the tableName was somehow transaction_items, but usually it's passed as is)
  }

  void _migrateTransactionItemsSchema(Map<String, dynamic> data) {
    if (data.containsKey('price')) {
      data['unit_price'] = data.remove('price');
    }
    if (data.containsKey('total')) {
      data['total_price'] = data.remove('total');
    }
  }

  void _migrateProfilesSchema(Map<String, dynamic> data) {
    // Typically no migration needed for profiles, but good hook to have.
    // E.g. locally we might call it 'total_debt' and remote 'debt'.
    // Currently they match.
    if (data.containsKey('is_synced')) data.remove('is_synced');
  }
}
