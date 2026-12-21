import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';
import 'connectivity_service.dart';
import 'storage_service.dart';

/// Canonical permission keys shared across PostgreSQL, Desktop ERP, and Mobile.
abstract final class DriverPermissionKeys {
  static const String salesPos = 'sales.pos';
  static const String salesCustomDiscount = 'sales.custom_discount';
  static const String salesDevis = 'sales.devis';
  static const String salesViewAdminDevis = 'sales.view_admin_devis';
  static const String salesCancelOwn = 'sales.cancel_own';
  static const String ordersManage = 'orders.manage';
  static const String purchasesCreate = 'purchases.create';
  static const String purchasesBonCommande = 'purchases.bon_commande';
  static const String suppliersManage = 'suppliers.manage';
  static const String returnsClientAvoir = 'returns.client_avoir';
  static const String returnsSupplierAvoir = 'returns.supplier_avoir';
  static const String customersManage = 'customers.manage';
  static const String debtsCollectCustomer = 'debts.collect_customer';
  static const String debtsPaySupplier = 'debts.pay_supplier';
  static const String debtsApplyDiscount = 'debts.apply_discount';
  static const String productsViewBuyingPrice = 'products.view_buying_price';
  static const String cashViewBalance = 'cash.view_balance';
  static const String cashTransfer = 'cash.transfer';
  static const String cashManualEntry = 'cash.manual_entry';
}

/// Fail-closed runtime permissions manager for Mobile Driver sessions.
class DriverPermissionService {
  DriverPermissionService._internal();
  static final DriverPermissionService _instance =
      DriverPermissionService._internal();
  factory DriverPermissionService() => _instance;

  final SupabaseClient _supabase = Supabase.instance.client;
  final StorageService _storage = StorageService();
  final ConnectivityService _connectivity = ConnectivityService();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final StreamController<Map<String, bool>> _streamController =
      StreamController<Map<String, bool>>.broadcast();

  Stream<Map<String, bool>> get permissionsStream => _streamController.stream;

  /// Invoked when `products.view_buying_price` transitions to `false`.
  Future<void> Function()? onBuyingPriceRevoked;

  String? _loadedUid;
  bool _isAdmin = false;
  String? _preset;
  Map<String, bool> _permissions = {};
  RealtimeChannel? _channel;
  String? _subscribedUid;
  bool _refreshInFlight = false;

  String? get currentPreset => _preset;
  Map<String, bool> get currentPermissions => Map.unmodifiable(_permissions);
  bool get hasLoadedCache => _permissions.isNotEmpty || _isAdmin;

  /// Fail-closed check: admins always allowed; drivers require explicit `true`
  /// in last-known server-verified cache (never escalate to defaults offline).
  bool hasPermission(String key) {
    final user = _supabase.auth.currentUser;
    if (user == null) return false;
    final cachedRole = _storage.getUserRoleForUser(user.id);
    if (cachedRole == AppConstants.roleAdmin || _isAdmin) return true;
    if (cachedRole != AppConstants.roleDriver) return false;

    if (_loadedUid != user.id) {
      _loadFromStorageSync(user.id);
    }
    return _permissions[key] == true;
  }

  bool get canViewBuyingPrice =>
      hasPermission(DriverPermissionKeys.productsViewBuyingPrice);

  bool get canViewCashBalance =>
      hasPermission(DriverPermissionKeys.cashViewBalance);

  void _loadFromStorageSync(String uid) {
    final raw = _storage.getDriverPermissionsForUser(uid);
    _loadedUid = uid;
    _isAdmin = _storage.getUserRoleForUser(uid) == AppConstants.roleAdmin;
    if (raw == null || raw.isEmpty) {
      _permissions = {};
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _permissions = _normalizeMap(decoded);
      } else {
        _permissions = {};
      }
    } catch (_) {
      _permissions = {};
    }
  }

  Map<String, bool> _normalizeMap(Map<dynamic, dynamic> raw) {
    final result = <String, bool>{};
    raw.forEach((key, value) {
      if (key is String) {
        result[key] = value == true;
      }
    });
    return result;
  }

  /// Ensure cached permissions are loaded and Realtime channel is active for [uid].
  Future<void> ensureInitializedForDriver(String uid) async {
    if (uid.isEmpty) return;
    if (_loadedUid != uid) {
      _loadFromStorageSync(uid);
      _emitChange();
    }
    subscribeForDriver(uid);
    if (await _connectivity.isConnected()) {
      await refreshPermissions();
    }
  }

  /// Refresh effective permissions from `get_my_driver_permissions` RPC.
  Future<bool> refreshPermissions() async {
    final user = _supabase.auth.currentUser;
    if (user == null || _refreshInFlight) return false;
    if (!await _connectivity.isConnected()) return false;
    final role = _storage.getUserRoleForUser(user.id);
    if (role == AppConstants.roleCustomer) return false;

    _refreshInFlight = true;
    try {
      final res = await _supabase.rpc('get_my_driver_permissions');
      if (res is! Map) return false;
      final isAdmin = res['is_admin'] == true ||
          res['role']?.toString().toLowerCase() == AppConstants.roleAdmin;
      final preset = res['preset']?.toString();
      final permsRaw = res['permissions'];
      if (permsRaw is Map) {
        await _commitPermissions(
          uid: user.id,
          perms: _normalizeMap(permsRaw),
          isAdmin: isAdmin,
          preset: preset,
          fetchedAtIso: res['updated_at']?.toString(),
        );
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('DriverPermissionService refresh error: $e');
      return false;
    } finally {
      _refreshInFlight = false;
    }
  }

  /// Apply permissions embedded inside bootstrap RPC payloads.
  Future<void> applyBootstrapPermissions(dynamic rawPayload) async {
    final user = _supabase.auth.currentUser;
    if (user == null || rawPayload is! Map) return;
    final permsRaw = rawPayload['permissions'] ?? rawPayload;
    if (permsRaw is! Map) return;
    // Ignore payloads that are clearly not permission maps.
    if (!permsRaw.containsKey(DriverPermissionKeys.salesPos) &&
        !permsRaw.containsKey(DriverPermissionKeys.productsViewBuyingPrice)) {
      return;
    }
    final isAdmin = _storage.getUserRoleForUser(user.id) == AppConstants.roleAdmin;
    await _commitPermissions(
      uid: user.id,
      perms: _normalizeMap(permsRaw),
      isAdmin: isAdmin,
    );
  }

  Future<void> _commitPermissions({
    required String uid,
    required Map<String, bool> perms,
    required bool isAdmin,
    String? preset,
    String? fetchedAtIso,
  }) async {
    final hadBuyingPrice = _permissions[DriverPermissionKeys.productsViewBuyingPrice];
    final nextBuyingPrice = isAdmin || (perms[DriverPermissionKeys.productsViewBuyingPrice] == true);

    _loadedUid = uid;
    _isAdmin = isAdmin;
    _preset = preset ?? _preset;
    _permissions = perms;

    await _storage.saveDriverPermissions(
      uid,
      jsonEncode(perms),
      fetchedAtIso: fetchedAtIso,
    );

    if (!nextBuyingPrice && hadBuyingPrice != false) {
      await onBuyingPriceRevoked?.call();
    } else if (nextBuyingPrice && hadBuyingPrice == false) {
      await _storage.clearCatalogDeltaTs(uid);
    }
    _emitChange();
  }

  /// Subscribe strictly to the authenticated driver's own `driver_permissions` row.
  void subscribeForDriver(String uid) {
    if (uid.isEmpty || _subscribedUid == uid && _channel != null) return;
    _unsubscribeChannel();
    _subscribedUid = uid;
    _channel = _supabase
        .channel('driver-perms-$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'driver_permissions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'driver_id',
            value: uid,
          ),
          callback: (_) {
            refreshPermissions();
          },
        )
        .subscribe();
  }

  void _unsubscribeChannel() {
    if (_channel != null) {
      try {
        _supabase.removeChannel(_channel!);
      } catch (_) {}
      _channel = null;
    }
    _subscribedUid = null;
  }

  void _emitChange() {
    revision.value = revision.value + 1;
    if (!_streamController.isClosed) {
      _streamController.add(Map.unmodifiable(_permissions));
    }
  }

  Future<void> clearOnSignOut() async {
    _unsubscribeChannel();
    _loadedUid = null;
    _isAdmin = false;
    _preset = null;
    _permissions = {};
    await _storage.clearDriverPermissions();
    await _storage.clearCatalogDeltaTs();
    _emitChange();
  }
}
