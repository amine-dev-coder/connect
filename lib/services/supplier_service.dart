import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/supplier.dart';
import '../models/purchase.dart';
import '../models/product.dart';
import 'cash_register_service.dart';
import 'connectivity_service.dart';
import 'database_service.dart';

class SupplierService {
  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();

  // Search suppliers (for autocomplete)
  Future<List<Supplier>> searchSuppliers(String query) async {
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final response = await _supabase
            .from('suppliers')
            .select()
            .ilike('name', '%$query%')
            .limit(10);

        final suppliers =
            (response as List).map((json) => Supplier.fromJson(json)).toList();
        // Option to cache suppliers locally for faster offline search
        return suppliers;
      } catch (e) {
        debugPrint('Remote supplier search failed: $e');
      }
    }
    return []; // For now, offline supplier search is limited if not cached
  }

  // Find exact supplier by name (to avoid duplicates)
  Future<Supplier?> getSupplierByName(String name) async {
    final response = await _supabase
        .from('suppliers')
        .select()
        .eq('name', name)
        .maybeSingle();

    if (response == null) return null;
    return Supplier.fromJson(response);
  }

  // Create new supplier
  Future<Supplier> createSupplier(String name) async {
    final response = await _supabase
        .from('suppliers')
        .insert({'name': name})
        .select()
        .single();
    return Supplier.fromJson(response);
  }

  // Get Products with Last Purchase Price for a specific Supplier
  Future<List<Map<String, dynamic>>> getSupplierProductsHistory(
      String supplierId) async {
    final response = await _supabase
        .from('supplier_products')
        .select(
            'product_id, last_purchase_price, products(name, id, pieces_per_carton)')
        .eq('supplier_id', supplierId);

    return List<Map<String, dynamic>>.from(response as List);
  }

  // Record a complete purchase with payment
  Future<void> recordPurchase({
    required String supplierId,
    required double totalAmount,
    required double paidAmount,
    required String? supplierName,
    required List<PurchaseItem> items,
  }) async {
    final user = _supabase.auth.currentUser;
    if (user == null) throw Exception('User not logged in');

    final purchaseData = {
      'supplier_id': supplierId,
      'driver_id': user.id,
      'total_amount': totalAmount,
      'paid_amount': paidAmount,
      'purchase_date': DateTime.now().toIso8601String(),
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        // 1. Create Purchase Header
        final Map<String, dynamic> purchaseResponse = await _supabase
            .from('purchases')
            .insert(purchaseData)
            .select()
            .single() as Map<String, dynamic>;

        final String purchaseId = purchaseResponse['id'] as String;

        // 2. Prepare Items & Update Last Prices
        for (var item in items) {
          await _supabase.from('purchase_items').insert({
            'purchase_id': purchaseId,
            'product_id': item.productId,
            'quantity': item.quantity,
            'unit_price': item.unitPrice,
            'total_price': item.totalPrice,
          });

          await _supabase.from('supplier_products').upsert({
            'supplier_id': supplierId,
            'product_id': item.productId,
            'last_purchase_price': item.unitPrice,
            'last_purchase_date': DateTime.now().toIso8601String(),
          }, onConflict: 'supplier_id, product_id');
        }

        // 3. Update local for history
        await _db.insert('purchases', {
          ...purchaseData,
          'id': purchaseId,
          'items_json': json.encode(items.map((e) => e.toJson()).toList()),
          'is_synced': 1
        });

        await _updateCashRegister(paidAmount, supplierName);
        return;
      } catch (e) {
        debugPrint('Remote purchase recording failed: $e');
      }
    }

    // Offline Path
    final localId = 'offline_p_${DateTime.now().millisecondsSinceEpoch}';
    await _db.insert('purchases', {
      ...purchaseData,
      'id': localId,
      'items_json': json.encode(items.map((e) => e.toJson()).toList()),
      'is_synced': 0
    });
    await _db.addToSyncQueue('purchases', localId, 'INSERT', purchaseData);

    // items sync queue would be needed if purchase_items is a separate table remote
    // but here we are simplifying to header sync and assuming backend handles items if nested or separate queue
    // For robust sync, we'd add purchase_items to queue too.
    for (var item in items) {
      await _db.addToSyncQueue(
          'purchase_items', '${localId}_${item.productId}', 'INSERT', {
        'purchase_id':
            localId, // Will be mapped to real ID during sync in SyncService
        ...item.toJson()
      });
    }

    await _updateCashRegister(paidAmount, supplierName);
  }

  Future<void> _updateCashRegister(
      double paidAmount, String? supplierName) async {
    if (paidAmount > 0) {
      final cashService = CashRegisterService();
      try {
        await cashService.addTransactionByDate(
          DateTime.now(),
          'Payment: ${supplierName ?? 'Supplier'}',
          paidAmount,
          false,
          'expense',
        );
      } catch (e) {
        print('Error updating cash register: $e');
      }
    }
  }

  Future<List<Product>> getAllProducts() async {
    final response = await _supabase.from('products').select().order('name');
    return (response as List).map((json) => Product.fromJson(json)).toList();
  }
}
