import 'dart:async';
import 'package:uuid/uuid.dart';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/profile.dart';
import '../models/enums.dart';
import '../utils/constants.dart';
import 'persistent_cache_service.dart';
import 'database_service.dart';
import 'storage_service.dart';

class ProfileService {
  final SupabaseClient _client = Supabase.instance.client;
  final PersistentCacheService _cacheService = PersistentCacheService();

  static const String _customerColumns =
      'id, name, email, phone, address, wilaya_id, commune_id, role, created_at, total_debt, updated_at';
  static const String _lastSyncCacheKey = 'last_customers_sync_at';

  // Static cache to persist across service instantiations
  static List<Profile> _localCache = [];

  static bool _isInitialized = false;
  static Future<void>? _syncInFlight;
  static DateTime? _lastSessionSync;

  ProfileService();

  bool get _isStaffCaller {
    final uid = _client.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return false;
    final role = StorageService().getUserRoleForUser(uid);
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  /// Explicit staff-only initialization (never invoked in Customer Mode).
  Future<void> ensureStaffSync() async {
    if (!_isStaffCaller) return;
    if (!_isInitialized) {
      _isInitialized = true;
      await _loadCacheFromDisk();
      await syncCustomers();
    }
  }

  static void clearMemoryCache() {
    _localCache = [];
    _isInitialized = false;
    _lastSessionSync = null;
    _syncInFlight = null;
  }

  Future<void> _loadCacheFromDisk() async {
    if (!_isStaffCaller) return;
    try {
      final dynamic cachedData = await _cacheService.readFromFile(
        'all_customers',
      );
      if (cachedData != null && cachedData is List) {
        _localCache = cachedData
            .map((e) => Profile.fromJson(e as Map<String, dynamic>))
            .toList();
        debugPrint(
          'Loaded ${_localCache.length} customers from persistent file',
        );
      }
    } catch (e) {
      debugPrint('Error loading customer cache: $e');
    }
  }

  /// Incrementally syncs customer profiles via `updated_at > last_sync_at`
  /// (staff-only; no-op for customer sessions).
  Future<void> syncCustomers({bool forceFull = false}) async {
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

    final completer = Completer<void>();
    _syncInFlight = completer.future;

    try {
      if (_localCache.isEmpty) {
        await _loadCacheFromDisk();
      }

      final dynamic cachedSyncTs = forceFull
          ? null
          : await _cacheService.getCache(_lastSyncCacheKey);
      final String? lastSyncIso = cachedSyncTs?.toString();
      final bool useDelta =
          !forceFull && _localCache.isNotEmpty && lastSyncIso != null;

      var query = _client
          .from('profiles')
          .select(_customerColumns)
          .eq('role', 'customer');

      if (useDelta) {
        query = query.gt('updated_at', lastSyncIso);
      }

      final response = await query;
      final List<dynamic> data = response as List<dynamic>;
      final List<Profile> fetched = data
          .map((e) => Profile.fromJson(e as Map<String, dynamic>))
          .toList();

      if (useDelta) {
        if (fetched.isNotEmpty) {
          final Map<String, Profile> byId = {
            for (final p in _localCache) p.id: p,
          };
          for (final p in fetched) {
            byId[p.id] = p;
          }
          _localCache = byId.values.toList();
          await _cacheService.saveToFile(
            'all_customers',
            _localCache.map((e) => e.toJson()).toList(),
          );
        }
      } else {
        _localCache = fetched;
        await _cacheService.saveToFile(
          'all_customers',
          _localCache.map((e) => e.toJson()).toList(),
        );
      }

      String maxUpdatedIso = DateTime.now()
          .toUtc()
          .subtract(const Duration(seconds: 2))
          .toIso8601String();
      for (final raw in data) {
        if (raw is Map<String, dynamic> && raw['updated_at'] != null) {
          final ts = DateTime.tryParse(raw['updated_at'].toString());
          if (ts != null) {
            final iso = ts
                .toUtc()
                .subtract(const Duration(seconds: 1))
                .toIso8601String();
            if (iso.compareTo(maxUpdatedIso) > 0 || !useDelta) {
              maxUpdatedIso = ts.toUtc().toIso8601String();
            }
          }
        }
      }
      if (data.isNotEmpty || !useDelta) {
        await _cacheService.setCache(_lastSyncCacheKey, maxUpdatedIso);
      }
      _lastSessionSync = DateTime.now();

      debugPrint(
        'Customer ${useDelta ? "delta" : "full"} sync: ${fetched.length} row(s), cache=${_localCache.length}',
      );
    } catch (e) {
      debugPrint('Error syncing customers: $e');
    } finally {
      _syncInFlight = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<Profile?> getProfile(String userId) async {
    try {
      final dynamic data = await _client
          .from('profiles')
          .select(
            'id, name, email, phone, address, wilaya_id, commune_id, role, created_at, total_debt',
          )
          .eq('id', userId)
          .single();
      return Profile.fromJson(data as Map<String, dynamic>);
    } catch (e) {
      return null;
    }
  }

  Future<void> updateProfile(Profile profile) async {
    await _client
        .from('profiles')
        .update({
          'name': profile.name,
          'phone': profile.phone,
          'address': profile.address,
        })
        .eq('id', profile.id);
  }

  Future<Profile?> getOrCreateWalkInCustomer() async {
    try {
      final dynamic data = await _client
          .from('profiles')
          .select()
          .eq('email', 'walkin@storeflow.com')
          .maybeSingle();

      if (data != null) {
        return Profile.fromJson(data as Map<String, dynamic>);
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  Future<Profile?> getProfileOffline(String id) async {
    if (!_isStaffCaller) return null;
    if (_localCache.isEmpty) {
      await _loadCacheFromDisk();
    }
    try {
      return _localCache.firstWhere((p) => p.id == id);
    } catch (_) {
      return null;
    }
  }

  Future<List<Profile>> searchProfiles(String query, {UserRole? role}) async {
    if (!_isStaffCaller) return [];
    // Ensure cache is populated (non-blocking attempt)
    if (_localCache.isEmpty) {
      await _loadCacheFromDisk();
    }

    if (query.isEmpty) return [];

    // Search Local Cache InMemory (Instant)
    final lowerQuery = query.toLowerCase();

    return _localCache
        .where((p) {
          // Role filter
          if (role != null && p.role != role) return false;

          // Name/Phone match
          final nameMatch = p.name.toLowerCase().contains(lowerQuery);
          final phoneMatch = p.phone?.contains(lowerQuery) ?? false;

          return nameMatch || phoneMatch;
        })
        .take(20)
        .toList();
  }

  Future<String> getOrCreateCustomer({
    required String name,
    required String phone,
    required String address,
    int? wilayaId,
    int? communeId,
  }) async {
    debugPrint(
      'getOrCreateCustomer: name="$name", phone="$phone", address="$address", wilayaId=$wilayaId, communeId=$communeId',
    );

    // 1. Check Local Cache Match
    // ⚠️ CRITICAL CHANGE: Only match by NAME (Case-Insensitive).
    // Matching by phone caused data corruption if multiple people shared a phone (or dummy phones).
    // If user wants to associate with existing customer by phone, they must select from Autocomplete.
    final localMatch = _localCache.firstWhere(
      (p) {
        final nameMatch =
            p.name.toLowerCase().trim() == name.toLowerCase().trim();
        if (nameMatch) return true;

        // Previously matched by phone: (phone.isNotEmpty && p.phone == phone)
        // This is now REMOVED to prevent "Ahmed's Debt" appearing on "Karim" if they share a phone.
        return false;
      },
      orElse: () => Profile(
        id: '', // Dummy
        name: '',
        email: '',
        role: UserRole.customer,
        createdAt: DateTime.now(),
      ),
    );

    if (localMatch.id.isNotEmpty) {
      debugPrint(
        '✅ Found match in local cache by NAME: ${localMatch.name} (${localMatch.id})',
      );
      // Update phone/address if new info provided?
      // Safe to ignore for now to preserve source of truth.
      return localMatch.id;
    } else {
      debugPrint(
        'ℹ️ No local match found for "$name". Proceeding to creation.',
      );
    }

    try {
      // 2. Create new remote customer
      debugPrint('Creating new remote customer profile...');
      final generatedId = const Uuid().v4();
      final response = await _client
          .from('profiles')
          .insert({
            'id': generatedId,
            'name': name,
            'phone': phone.isNotEmpty ? phone : null,
            'address': address.isNotEmpty ? address : 'Direct Sale',
            'role': 'customer',
            'email':
                'customer_${DateTime.now().millisecondsSinceEpoch}@storeflow.internal',
            'wilaya_id': wilayaId,
            'commune_id': communeId,
          })
          .select()
          .single()
          .timeout(const Duration(seconds: 4)); // Reduced timeout

      // 3. Update Local Cache Immediately
      final newProfile = Profile.fromJson(response);
      _localCache.add(newProfile);

      // Persist to file in background
      _cacheService.saveToFile(
        'all_customers',
        _localCache.map((e) => e.toJson()).toList(),
      );

      // 4. ALSO Insert into Local SQLite (Crucial for OrderService/Sync)
      try {
        await DatabaseService().insert(DbConstants.profiles, {
          'id': newProfile.id,
          'name': newProfile.name,
          'phone': newProfile.phone,
          'address': newProfile.address,
          'role': 'customer',
          'email': newProfile.email,
          'total_debt': newProfile.totalDebt,
          'is_synced': 1, // It's already on server
          'wilaya_id': newProfile.wilayaId,
          'commune_id': newProfile.communeId,
        });
      } catch (dbErr) {
        debugPrint(
          '⚠️ Warning: Failed to cache new online customer to SQLite: $dbErr',
        );
        // Not fatal, but might affect offline debt updates if we go offline immediately
      }

      final newId = newProfile.id;
      debugPrint('Created new customer: $newId');
      return newId;
    } catch (e) {
      debugPrint('Error in getOrCreateCustomer (Offline fallback): $e');

      // 🚨 FIX: Create Offline Profile & Queue It
      final offlineId = 'off_cust_${DateTime.now().millisecondsSinceEpoch}';

      final offlineProfile = Profile(
        id: offlineId,
        name: name,
        phone: phone,
        address: address,
        role: UserRole.customer,
        email: 'offline_$offlineId@storeflow.local',
        totalDebt: 0.0,
        createdAt: DateTime.now(),
        wilayaId: wilayaId,
        communeId: communeId,
      );

      try {
        // A. Insert into Local SQLite
        await DatabaseService().insert(DbConstants.profiles, {
          'id': offlineProfile.id,
          'name': offlineProfile.name,
          'phone': offlineProfile.phone,
          'address': offlineProfile.address,
          'role': 'customer',
          'email': offlineProfile.email,
          'total_debt': 0.0,
          'is_synced': 0, // Mark as unsynced
          'wilaya_id': offlineProfile.wilayaId,
          'commune_id': offlineProfile.communeId,
        });

        // B. Add to Sync Queue
        await DatabaseService()
            .addToSyncQueue(DbConstants.profiles, offlineId, 'INSERT', {
              'id': offlineProfile.id,
              'name': offlineProfile.name,
              'phone': offlineProfile.phone,
              'address': offlineProfile.address,
              'role': 'customer',
              'email': offlineProfile.email,
              'total_debt': 0.0,
              'created_at': offlineProfile.createdAt.toIso8601String(),
              'wilaya_id': offlineProfile.wilayaId,
              'commune_id': offlineProfile.communeId,
            });

        // C. Update Session Cache
        _localCache.add(offlineProfile);
        _cacheService.saveToFile(
          'all_customers',
          _localCache.map((e) => e.toJson()).toList(),
        );

        debugPrint('Created OFFLINE customer: $offlineId');
      } catch (err) {
        debugPrint('CRITICAL: Failed to save offline customer locally: $err');
      }
      return offlineId;
    }
  }

  Stream<Map<String, dynamic>?> getProfileStream(String userId) {
    return _client
        .from('profiles')
        .stream(primaryKey: ['id'])
        .eq('id', userId)
        .map((list) => list.isNotEmpty ? list.first : null);
  }
}
