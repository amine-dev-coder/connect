import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/constants.dart';

class StorageService {
  static final StorageService _instance = StorageService._internal();
  factory StorageService() => _instance;
  StorageService._internal();

  late SharedPreferences _prefs;
  bool _isInitialized = false;

  Future<void> init() async {
    if (_isInitialized) return;
    _prefs = await SharedPreferences.getInstance();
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

  Future<void> saveUserRole(String role) async {
    await setString(AppConstants.keyUserRole, role);
  }

  String? getUserRole() {
    return getString(AppConstants.keyUserRole);
  }

  Future<void> clearUserRole() async {
    await remove(AppConstants.keyUserRole);
  }
}
