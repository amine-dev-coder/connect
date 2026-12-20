import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class LocalStorageService {
  static const String _archiveKey = 'cached_orders_archive';

  Future<void> saveOrderToLocalArchive(
      Map<String, dynamic> order, String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final String key = '${_archiveKey}_$userId';
    final String? existingData = prefs.getString(key);

    List<Map<String, dynamic>> archivedOrders = [];
    if (existingData != null) {
      archivedOrders =
          List<Map<String, dynamic>>.from(json.decode(existingData));
    }

    // Check if order already exists in local archive
    final int existingIndex =
        archivedOrders.indexWhere((item) => item['id'] == order['id']);

    if (existingIndex != -1) {
      // Overwrite existing order to reflect updates (e.g. status)
      archivedOrders[existingIndex] = order;
    } else {
      archivedOrders.add(order);
    }
    await prefs.setString(key, json.encode(archivedOrders));
  }

  Future<void> saveOrdersToLocalArchive(
      List<Map<String, dynamic>> orders, String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final String key = '${_archiveKey}_$userId';
    final String? existingData = prefs.getString(key);

    Map<String, Map<String, dynamic>> mergedMap = {};
    if (existingData != null) {
      final List<dynamic> localOrders = json.decode(existingData);
      for (var order in localOrders) {
        mergedMap[order['id'].toString()] = Map<String, dynamic>.from(order);
      }
    }

    for (var order in orders) {
      mergedMap[order['id'].toString()] = order;
    }

    await prefs.setString(key, json.encode(mergedMap.values.toList()));
  }

  Future<void> deleteOrderFromLocalArchive(
      String orderId, String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final String key = '${_archiveKey}_$userId';
    final String? existingData = prefs.getString(key);

    if (existingData != null) {
      List<dynamic> archivedOrders = json.decode(existingData);
      archivedOrders.removeWhere((item) => item['id'].toString() == orderId);
      await prefs.setString(key, json.encode(archivedOrders));
    }
  }

  Future<List<Map<String, dynamic>>> getLocalArchive(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final String key = '${_archiveKey}_$userId';
    final String? existingData = prefs.getString(key);

    if (existingData == null) return [];

    final List<dynamic> decoded = json.decode(existingData);
    return decoded.map((item) => Map<String, dynamic>.from(item)).toList();
  }

  Future<void> clearLocalArchive(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('${_archiveKey}_$userId');
  }

  Future<void> clearAllCachedArchives() async {
    final prefs = await SharedPreferences.getInstance();
    final keysToRemove = prefs
        .getKeys()
        .where((k) => k == _archiveKey || k.startsWith('${_archiveKey}_'))
        .toList();
    for (final k in keysToRemove) {
      await prefs.remove(k);
    }
  }
}
