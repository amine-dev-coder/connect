import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';

class StorageService {
  static final StorageService _instance = StorageService._internal();
  factory StorageService() => _instance;
  StorageService._internal();

  late SharedPreferences _prefs;
  late FlutterSecureStorage _securePrefs;
  bool _isInitialized = false;
  String? _cachedUserRole;
  String? _cachedUserRoleUid;
  String? _cachedUserRoleVerifiedAt;

  static const String _keyUserRoleVerifiedAt = 'user_role_verified_at';
  static const Duration maxOfflineRoleAge = Duration(hours: 24);

  Future<void> init() async {
    if (_isInitialized) return;
    _prefs = await SharedPreferences.getInstance();
    _securePrefs = const FlutterSecureStorage();
    
    // Load secure data into memory for synchronous access
    _cachedUserRole = await _securePrefs.read(key: AppConstants.keyUserRole);
    _cachedUserRoleUid = await _securePrefs.read(key: AppConstants.keyUserRoleUid);
    _cachedUserRoleVerifiedAt = await _securePrefs.read(key: _keyUserRoleVerifiedAt);
    
    _isInitialized = true;
  }

  // --- Generic Methods ---

  Future<bool> setString(String key, String value) async {
    return await _prefs.setString(key, value);
  }

  String? getString(String key) {
    return _prefs.getString(key);
  }

  Future<bool> setMap(String key, Map<String, dynamic> value) async {
    try {
      return await _prefs.setString(key, jsonEncode(value));
    } catch (e) {
      debugPrint('StorageService: Error encoding map for key $key: $e');
      return false;
    }
  }

  Map<String, dynamic>? getMap(String key) {
    final String? raw = _prefs.getString(key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('StorageService: Error decoding map for key $key: $e');
      return null;
    }
  }

  Future<bool> remove(String key) async {
    return await _prefs.remove(key);
  }

  Future<bool> clear() async {
    return await _prefs.clear();
  }

  // --- Typed Helper Getters/Setters (Backward Compatibility) ---

  Future<void> saveThemeMode(String mode) async {
    await setString(AppConstants.keyThemeMode, mode);
  }

  String? getThemeMode() {
    return getString(AppConstants.keyThemeMode);
  }

  Future<void> saveLocale(String languageCode) async {
    await setString(AppConstants.keyLanguageCode, languageCode);
  }

  String? getLocale() {
    return getString(AppConstants.keyLanguageCode);
  }

  Future<void> saveCart(Map<String, dynamic> cartData, String userId) async {
    // Just delegating to generic setString to keep exact logic
    // We explicitly re-implement jsonEncode here to match the old behavior fully if needed,
    // but generic setMap is safer. However, preserving EXACT old behavior:
    await setString(AppConstants.keyCart(userId), jsonEncode(cartData));
  }

  String? getCart(String userId) {
    return getString(AppConstants.keyCart(userId));
  }

  Future<void> saveUserRole(
    String role, {
    String? userId,
    bool verifiedFromServer = true,
  }) async {
    if (userId == null || userId.isEmpty) {
      return;
    }
    _cachedUserRole = role;
    _cachedUserRoleUid = userId;
    await _securePrefs.write(key: AppConstants.keyUserRole, value: role);
    await _securePrefs.write(key: AppConstants.keyUserRoleUid, value: userId);
    if (verifiedFromServer) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      _cachedUserRoleVerifiedAt = nowIso;
      await _securePrefs.write(key: _keyUserRoleVerifiedAt, value: nowIso);
    }
  }

  bool isCachedRoleStale(String userId) {
    if (userId.isEmpty) return true;
    if (_cachedUserRole == null || _cachedUserRoleUid != userId) return true;
    final rawTs = _cachedUserRoleVerifiedAt;
    if (rawTs == null || rawTs.isEmpty) return true;
    final parsed = DateTime.tryParse(rawTs);
    if (parsed == null) return true;
    return DateTime.now().toUtc().difference(parsed.toUtc()).abs() >
        maxOfflineRoleAge;
  }

  /// Strict UID-bound role lookup (never leaks cached role across accounts,
  /// null UIDs, or expired offline role timestamps).
  String? getUserRole() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return null;
    return getUserRoleForUser(uid);
  }

  String? getUserRoleForUser(String userId) {
    if (userId.isEmpty) return null;
    if (_cachedUserRole == null || _cachedUserRoleUid == null) return null;
    if (_cachedUserRoleUid != userId) {
      return null;
    }
    if (isCachedRoleStale(userId)) {
      return null;
    }
    return _cachedUserRole;
  }

  Future<void> clearUserRole() async {
    _cachedUserRole = null;
    _cachedUserRoleUid = null;
    _cachedUserRoleVerifiedAt = null;
    await _securePrefs.delete(key: AppConstants.keyUserRole);
    await _securePrefs.delete(key: AppConstants.keyUserRoleUid);
    await _securePrefs.delete(key: _keyUserRoleVerifiedAt);
  }

  Future<void> clearSavedCarts() async {
    final keys = _prefs.getKeys().where((k) => k.startsWith('cart_')).toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }
}
