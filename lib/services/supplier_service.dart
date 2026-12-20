import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart'; // Added
import '../models/supplier.dart';
import '../utils/constants.dart';
import '../models/product.dart';

import 'connectivity_service.dart';
import 'database_service.dart';
import 'persistent_cache_service.dart';
import 'product_service.dart';
import 'storage_service.dart';

class SupplierService {
  static final SupplierService _instance = SupplierService._internal();
  factory SupplierService() => _instance;

  static const String _supplierColumns =
      'id, name, phone, address, total_debt, contact_name, rc, nif, role, updated_at';
  static const String _lastSyncCacheKey = 'last_suppliers_sync_at';

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final PersistentCacheService _cacheService = PersistentCacheService();
  final _uuid = const Uuid(); // Added

  // In-memory cache for instant searching
  static List<Supplier> _localCache = [];
  static bool _isInitialized = false;
  static Future<void>? _syncInFlight;
  static DateTime? _lastSessionSync;

  SupplierService._internal();

  bool get _isStaffCaller {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return false;
    final role = StorageService().getUserRoleForUser(uid);
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  /// Explicit staff-only initialization (never runs in Customer Mode).
  Future<void> ensureStaffSync() async {
    if (!_isStaffCaller) return;
    if (!_isInitialized) {
      _isInitialized = true;
      await _loadFromLocal();
      await syncSuppliers();
    }
  }

  static void clearMemoryCache() {
    _localCache = [];
    _isInitialized = false;
    _lastSessionSync = null;
    _syncInFlight = null;
  }

  Future<void> _loadFromLocal() async {
    if (!_isStaffCaller) return;
    try {
      final data = await _db.query(DbConstants.suppliers);
      _localCache = data.map((json) => Supplier.fromJson(json)).toList();
      debugPrint('SupplierService: Loaded ${_localCache.length} from local DB');
    } catch (e) {
      debugPrint('SupplierService: Local load failed: $e');
    }
  }

  /// Incrementally syncs supplier profiles via `updated_at > last_sync_at`
  /// (staff-only; no-op for customer sessions).
  Future<void> syncSuppliers({bool forceFull = false}) async {
    if (!_isStaffCaller) return;
    if (_syncInFlight != null) {
      return _syncInFlight!;
    }
    if (!forceFull &&
        _localCache.isNotEmpty &&
        _lastSessionSync != null &&
        DateTime.now().difference(_lastSessionSync!) <
            const Duration(minutes: 2)) {
      return;
    }

    final connected = await _connectivity.isConnected();
    if (!connected) return;

    final completer = Completer<void>();
    _syncInFlight = completer.future;

    try {
      if (_localCache.isEmpty) {
        await _loadFromLocal();
      }

      final dynamic cachedSyncTs =
          forceFull ? null : await _cacheService.getCache(_lastSyncCacheKey);
      final String? lastSyncIso = cachedSyncTs?.toString();
      final bool useDelta =
          !forceFull && _localCache.isNotEmpty && lastSyncIso != null;

      var query = _supabase
          .from(DbConstants.suppliers)
          .select(_supplierColumns)
          .eq('role', 'supplier');

      if (useDelta) {
        query = query.gt('updated_at', lastSyncIso);
      }

      final response = await query;
      final List<dynamic> data = response as List<dynamic>;
      final fresh = data.map((json) => Supplier.fromJson(json)).toList();

      if (useDelta) {
        if (fresh.isNotEmpty) {
          final Map<String, Supplier> byId = {
            for (final s in _localCache) s.id: s,
          };
          final db = await _db.database;
          final batch = db.batch();
          for (final s in fresh) {
            byId[s.id] = s;
            batch.insert(
              DbConstants.suppliers,
              {...s.toJson(), 'is_synced': 1},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await batch.commit(noResult: true);
          _localCache = byId.values.toList();
        }
      } else {
        _localCache = fresh;
        if (fresh.isNotEmpty) {
          final db = await _db.database;
          final batch = db.batch();
          for (final s in fresh) {
            batch.insert(
              DbConstants.suppliers,
              {...s.toJson(), 'is_synced': 1},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          await batch.commit(noResult: true);
        }
      }

      String maxUpdatedIso = DateTime.now()
          .toUtc()
          .subtract(const Duration(seconds: 2))
          .toIso8601String();
      for (final raw in data) {
        if (raw is Map<String, dynamic> && raw['updated_at'] != null) {
          final ts = DateTime.tryParse(raw['updated_at'].toString());
          if (ts != null) {
            maxUpdatedIso = ts.toUtc().toIso8601String();
          }
        }
      }
      if (data.isNotEmpty || !useDelta) {
        await _cacheService.setCache(_lastSyncCacheKey, maxUpdatedIso);
      }
      _lastSessionSync = DateTime.now();

      debugPrint(
        'SupplierService ${useDelta ? "delta" : "full"} sync: ${fresh.length} row(s), cache=${_localCache.length}',
      );
    } catch (e) {
      debugPrint('SupplierService: Remote sync failed: $e');
    } finally {
      _syncInFlight = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  // Search suppliers (instantly from memory cache, staff-only)
  Future<List<Supplier>> searchSuppliers(String query) async {
    if (!_isStaffCaller) return [];
    if (_localCache.isEmpty) {
      await _loadFromLocal();
    }

    if (query.isEmpty) return [];

    final lowerQuery = query.toLowerCase();
    return _localCache
        .where((s) {
          final nameMatch = s.name.toLowerCase().contains(lowerQuery);
          final phoneMatch = s.phone?.contains(lowerQuery) ?? false;
          return nameMatch || phoneMatch;
        })
        .take(10)
        .toList();
  }

  Future<Supplier?> getSupplierById(String id) async {
    final idx = _localCache.indexWhere((s) => s.id == id);
    if (idx != -1) return _localCache[idx];

    // Fallback to db if not in cache (rare but possible during init)
    final local = await _db.query(
      DbConstants.suppliers,
      where: 'id = ?',
      whereArgs: [id],
    );
    if (local.isNotEmpty) {
      return Supplier.fromJson(local.first);
    }
    return null;
  }

  Future<double> getDebt(String supplierId) async {
    // Try remote first for strict accuracy
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final response = await _supabase
            .from(DbConstants.suppliers)
            .select('total_debt')
            .eq('id', supplierId)
            .maybeSingle();

        if (response != null) {
          final debt = (response['total_debt'] as num?)?.toDouble() ?? 0.0;
          await _db.update(DbConstants.suppliers, {'total_debt': debt}, supplierId);

          // Update memory cache item
          final idx = _localCache.indexWhere((s) => s.id == supplierId);
          if (idx != -1) {
            final old = _localCache[idx];
            _localCache[idx] = Supplier(
              id: old.id,
              name: old.name,
              phone: old.phone,
              address: old.address,
              totalDebt: debt,
            );
          }
          return debt;
        }
      } catch (e) {
        debugPrint('Error fetching supplier debt: $e');
      }
    }

    final local = await _db.query(
      DbConstants.suppliers,
      where: 'id = ?',
      whereArgs: [supplierId],
    );
    if (local.isNotEmpty) {
      return (local.first['total_debt'] as num?)?.toDouble() ?? 0.0;
    }
    return 0.0;
  }

  Future<void> updateSupplierDebt(String supplierId, double delta) async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      throw Exception('Connexion internet requise pour modifier la dette fournisseur.');
    }
    await _supabase.rpc(
      'update_supplier_debt',
      params: {'p_supplier_id': supplierId, 'p_delta': delta},
    );
  }

  Future<Supplier?> getSupplierByName(String name) async {
    if (_localCache.isEmpty) {
      await _loadFromLocal();
    }
    final lowerName = name.toLowerCase();
    try {
      return _localCache.firstWhere((s) => s.name.toLowerCase() == lowerName);
    } catch (e) {
      return null;
    }
  }

  // Create new supplier (Hybrid Offline-First)
  Future<Supplier> createSupplier({
    required String name,
    String? phone,
    String? address,
    int? wilayaId,
    int? communeId,
  }) async {
    final connected = await _connectivity.isConnected();
    final tempId = _uuid.v4();
    final supplierData = {
      'id': tempId,
      'name': name, 
      'total_debt': 0.0, 
      'role': 'supplier',
      'phone': phone,
      'address': address,
      'wilaya_id': wilayaId,
      'commune_id': communeId,
    };

    if (connected) {
      try {
        final response = await _supabase
            .from(DbConstants.suppliers)
            .insert(supplierData)
            .select()
            .single();

        final newSupp = Supplier.fromJson(response);
        _localCache.add(newSupp);
        
        try {
          await _db.insert(DbConstants.suppliers, {
            'id': newSupp.id,
            'name': newSupp.name,
            'phone': newSupp.phone,
            'address': newSupp.address,
            'total_debt': newSupp.totalDebt,
            'role': newSupp.role,
            'wilaya_id': wilayaId,
            'commune_id': communeId,
            'is_synced': 1
          });
        } catch (dbErr) {
          debugPrint('Warning: Failed to cache online supplier to SQLite: $dbErr');
        }
        
        return newSupp;
      } catch (e) {
        debugPrint('Remote supplier creation failed: $e');
        // Fallback to offline creation below
      }
    }

    // Offline Path
    final offlineId = 'off_supp_${DateTime.now().millisecondsSinceEpoch}';
    supplierData['id'] = offlineId; // Update ID for offline tracking
    
    final offlineSupp = Supplier(
      id: offlineId, 
      name: name, 
      totalDebt: 0.0,
      phone: phone,
      address: address,
      role: 'supplier',
    );
    _localCache.add(offlineSupp);
    
    await _db.insert(DbConstants.suppliers, {
      'id': offlineSupp.id,
      'name': offlineSupp.name,
      'phone': offlineSupp.phone,
      'address': offlineSupp.address,
      'total_debt': offlineSupp.totalDebt,
      'role': offlineSupp.role,
      'wilaya_id': wilayaId,
      'commune_id': communeId,
      'is_synced': 0
    });
    
    await _db.addToSyncQueue(DbConstants.suppliers, offlineId, 'INSERT', supplierData);

    return offlineSupp;
  }

  // Realtime Stream for all suppliers
  Stream<List<Supplier>> getSuppliersStream() {
    return _supabase.from(DbConstants.suppliers).stream(primaryKey: ['id']).eq('role', 'supplier').map((data) {
      final list = data.map((json) => Supplier.fromJson(json)).toList();
      _localCache = list; // Update cache
      return list;
    });
  }

  // Realtime Stream for single supplier (e.g. for debt update)
  Stream<Supplier> getSupplierStream(String id) {
    return _supabase
        .from(DbConstants.suppliers)
        .stream(primaryKey: ['id'])
        .eq('id', id)
        .where((data) => data.isNotEmpty)
        .map((data) => Supplier.fromJson(data.first));
  }




  Future<List<Product>> getAllProducts() async {
    final response = await _supabase
        .from('products')
        .select(ProductService.publicColumns)
        .eq('is_active', true)
        .order('name');
    return (response as List).map((json) => Product.fromJson(json)).toList();
  }
}

