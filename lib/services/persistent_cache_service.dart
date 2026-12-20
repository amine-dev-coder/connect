import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Service to handle persistent caching.
/// Uses SharedPreferences for small data and File storage with
/// background parsing (isolates) for large datasets (e.g., 10k+ customers).
class PersistentCacheService {
  static const String _prefPrefix = 'persistent_cache_';

  // --- Small Data (SharedPreferences) ---

  Future<void> setCache(String key, dynamic data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefPrefix + key, json.encode(data));
  }

  Future<dynamic> getCache(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final String? data = prefs.getString(_prefPrefix + key);
    if (data == null) return null;
    return json.decode(data);
  }

  // --- Large Data (File Storage + Background Isolate) ---

  Future<void> saveToFile(String key, List<dynamic> data) async {
    try {
      final file = await _getCacheFile(key);
      // Encode in background to avoid UI jank
      final String jsonString = await compute(_encodeJson, data);
      await file.writeAsString(jsonString);
    } catch (e) {
      debugPrint('Error saving cache file $key: $e');
    }
  }

  Future<dynamic> readFromFile(String key) async {
    try {
      final file = await _getCacheFile(key);
      if (!await file.exists()) return null;

      final String jsonString = await file.readAsString();
      if (jsonString.isEmpty) return null;

      // Decode in background to avoid UI jank
      return await compute(_decodeJson, jsonString);
    } catch (e) {
      debugPrint('Error reading cache file $key: $e');
      return null;
    }
  }

  Future<void> clearCache(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefPrefix + key);

    final file = await _getCacheFile(key);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<void> clearAllUserCaches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keysToRemove = prefs
          .getKeys()
          .where((k) => k.startsWith(_prefPrefix))
          .toList();
      for (final k in keysToRemove) {
        await prefs.remove(k);
      }
    } catch (e) {
      debugPrint('Error clearing preference caches: $e');
    }

    try {
      final directory = await getApplicationDocumentsDirectory();
      final entities = await directory.list().toList();
      for (final entity in entities) {
        if (entity is File &&
            entity.path.split(Platform.pathSeparator).last.startsWith('cache_') &&
            entity.path.endsWith('.json')) {
          await entity.delete();
        }
      }
    } catch (e) {
      debugPrint('Error clearing file caches: $e');
    }
  }

  Future<File> _getCacheFile(String key) async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/cache_$key.json');
  }
}

// Top-level functions for compute (must be outside the class or static)
String _encodeJson(dynamic data) => json.encode(data);
dynamic _decodeJson(String jsonString) => json.decode(jsonString);
