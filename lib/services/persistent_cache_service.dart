import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class PersistentCacheService {
  static const String _prefix = 'persistent_cache_';

  Future<void> setCache(String key, dynamic data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefix + key, json.encode(data));
  }

  Future<dynamic> getCache(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final String? data = prefs.getString(_prefix + key);
    if (data == null) return null;
    return json.decode(data);
  }

  Future<void> clearCache(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefix + key);
  }
}
