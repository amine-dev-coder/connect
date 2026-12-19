import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/transaction_item.dart';
import 'cash_register_service.dart';
import 'database_service.dart';
import 'connectivity_service.dart';
import 'debt_service.dart';
import 'profile_service.dart';

class ReturnItemRequest {
  final String originalItemId;
  final String productName;
  final String? productBrand;
  final String? productReference;
  final double returnQty;
  final double unitPrice;

  ReturnItemRequest({
    required this.originalItemId,
    required this.productName,
    this.productBrand,
    this.productReference,
    required this.returnQty,
    required this.unitPrice,
  });

  Map<String, dynamic> toJson() => {
        'id': originalItemId,
        'product_name': productName,
        'product_brand': productBrand,
        'product_reference': productReference,
        'return_qty': returnQty,
        'unit_price': unitPrice,
      };
}

class TransactionService {
  static final TransactionService _instance = TransactionService._internal();
  factory TransactionService() => _instance;
  TransactionService._internal();

  final _supabase = Supabase.instance.client;
  final _db = DatabaseService();
  final _connectivity = ConnectivityService();

  static double _round2(num value) => (value * 100).roundToDouble() / 100;

  Future<String?> recordTransaction({
    required String type,
    required String partyId,
    required String partyType,
    required double amount,
    required double amountPaid,
    required double debtBefore,
    required double debtAfter,
    required String? sellerId,
    required List<TransactionItem> items,
    double discount = 0.0, // Added discount parameter
    String? orderId, // Added orderId parameter
    String? notes,
    String? status, // Renamed from orderStatus to match user preference
    String paymentMethod = 'cash', // Default to cash
  }) async {
    // 🚨 SAFETY GUARD: Block debt creation for non-delivered sales
    if (type == 'sale' && status != 'delivered') {
      throw Exception(
        'CRITICAL: Attempted to create debt for non-delivered order! '
        'Transaction rejected to protect data integrity.',
      );
    }

    final cleanAmount = _round2(amount < 0 ? 0 : amount);
    final cleanPaid = _round2(amountPaid < 0 ? 0 : amountPaid);
    final cleanDiscount = _round2(discount < 0 ? 0 : discount);
    final cleanDebtBefore = _round2(debtBefore);

    final bool isInvoiceWithExcess = (type == 'sale' || type == 'purchase') &&
        partyId.isNotEmpty &&
        cleanPaid > cleanAmount;
    final double invoicePaid = isInvoiceWithExcess ? cleanAmount : cleanPaid;
    final double excessPaid = isInvoiceWithExcess ? _round2(cleanPaid - cleanAmount) : 0.0;
    final cleanDebtAfter = isInvoiceWithExcess
        ? cleanDebtBefore
        : _round2(debtAfter);

    final String defaultSource = orderId != null
        ? 'order_delivery'
        : (type == 'purchase'
            ? 'driver_purchase'
            : (type == 'customer_payment' || type == 'supplier_payment'
                ? 'manual_payment'
                : 'direct_sale'));

    debugPrint('🚀 [TX_DEBUG] recordTransaction START');
    debugPrint('🚀 [TX_DEBUG] Type: $type, Party: $partyId ($partyType)');

    final transactionData = {
      'category': type, // type -> category
      'party_id': partyId,
      'party_type': partyType,
      'total_amount': cleanAmount, // amount -> total_amount
      'amount_paid': invoicePaid,
      'debt_before': cleanDebtBefore,
      'debt_after': cleanDebtAfter,
      'created_by': sellerId, // seller_id -> created_by
      'driver_id': sellerId, // Add driver_id
      'source': defaultSource, // Add source
      'notes': notes, // note -> notes
      'discount': cleanDiscount, // Persist discount
      'order_id': orderId, // Link to order
      'payment_method': paymentMethod, // Store payment method
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };

    final isConnected = await _connectivity.isConnected();
    debugPrint('🚀 [TX_DEBUG] isConnected: $isConnected');

    if (!isConnected &&
        (type == 'purchase' ||
            type == 'customer_payment' ||
            type == 'supplier_payment' ||
            type == 'sale_return' ||
            type == 'purchase_return')) {
      throw Exception(
        'Connexion internet requise pour cette opération ($type) afin de garantir l\'intégrité FIFO et caisse.',
      );
    }

    if (isConnected) {
      try {
        // Ensure today's register exists before atomic cash triggers run
        if (cleanPaid > 0 && (paymentMethod == 'cash' || paymentMethod == 'Espèces')) {
          await CashRegisterService().ensureOpenRegister();
        }

        debugPrint('🚀 [TX_DEBUG] Attempting Supabase Insert...');
        // 1. Insert Transaction Header
        final response = await _supabase
            .from('transactions')
            .insert(transactionData)
            .select('id')
            .single();

        debugPrint('🚀 [TX_DEBUG] Raw response: $response');

        if (response['id'] == null) {
          debugPrint(
            '❌ [TX_DEBUG] ERROR: Insertion returned null or missing ID',
          );
          return null;
        }

        final transactionId = response['id'].toString();
        debugPrint('✅ [TX_DEBUG] Transaction created ID: $transactionId');

        if (transactionId.isEmpty) {
          debugPrint('❌ [TX_DEBUG] ERROR: Empty transaction ID string!');
          return null;
        }

        // 2. Insert items ONLY IF transaction succeeded
        if (items.isNotEmpty) {
          final itemsPayload = items
              .map(
                (item) => {
                  'transaction_id': transactionId,
                  'product_id': item.productId,
                  'product_name': item.name,
                  'quantity': item.quantity,
                  'unit_price': _round2(item.unitPrice),
                  'discount_percent': _round2(item.discount ?? 0),
                  'total_price': _round2(item.totalPrice),
                  'product_reference': item.productReference,
                  'product_brand': item.productBrand,
                },
              )
              .toList();

          await _supabase.from('transaction_items').insert(itemsPayload);
          debugPrint('✅ Items saved: ${items.length}');
        }

        // 3. Receipt record removed (table deleted)
        debugPrint('✅ Receipt record skipped (table deleted)');

        await _routeExcessPaymentFifo(
          txId: transactionId,
          type: type,
          partyId: partyId,
          partyType: partyType,
          excessPaid: excessPaid,
          paymentMethod: paymentMethod,
          sellerId: sellerId,
        );

        return transactionId;
      } catch (e) {
        debugPrint('Remote transaction record failed: $e');
        rethrow;
      }
    }

    // Offline / Sync Queue Path (valid UUIDv4 preserves FK integrity across queues)
    final localHeaderId = const Uuid().v4();
    final queuedTxData = Map<String, dynamic>.from(transactionData)
      ..['id'] = localHeaderId;

    // 1. Queue for Supabase Sync
    await _db.addToSyncQueue(
      'transactions',
      localHeaderId,
      'INSERT',
      queuedTxData,
    );

    if (items.isNotEmpty) {
      for (var item in items) {
        final localItemId = const Uuid().v4();
        await _db.addToSyncQueue(
          'transaction_items',
          localItemId,
          'INSERT',
          {
            'id': localItemId,
            'transaction_id': localHeaderId,
            'product_id': item.productId,
            'product_name': item.name,
            'quantity': item.quantity,
            'unit_price': _round2(item.unitPrice),
            'total_price': _round2(item.totalPrice),
            'discount_percent': _round2(item.discount ?? 0),
            'product_reference': item.productReference,
            'product_brand': item.productBrand,
          },
        );
      }
    }

    // 2. Save to Local Cache (for immediate local reporting)
    try {
      final db = await _db.database;
      await db.insert('transactions', {
        'id': localHeaderId,
        'category': transactionData['category'],
        'party_id': transactionData['party_id'],
        'party_type': transactionData['party_type'],
        'total_amount': transactionData['total_amount'],
        'amount_paid': transactionData['amount_paid'],
        'debt_before': transactionData['debt_before'],
        'debt_after': transactionData['debt_after'],
        'created_by': transactionData['created_by'],
        'created_at': transactionData['created_at'],
        'notes': transactionData['notes'],
        'discount': transactionData['discount'],
        'order_id': transactionData['order_id'],
        'source': transactionData['source'],
        'driver_id': transactionData['driver_id'],
        'payment_method': transactionData['payment_method'],
        'is_synced': 0,
      });

      for (var item in items) {
        await db.insert('transaction_items', {
          'id': const Uuid().v4(),
          'transaction_id': localHeaderId,
          'product_id': item.productId,
          'product_name': item.name,
          'quantity': item.quantity,
          'unit_price': _round2(item.unitPrice),
          'total_price': _round2(item.totalPrice),
          'discount_percent': _round2(item.discount ?? 0),
          'product_reference': item.productReference,
          'product_brand': item.productBrand,
        });
      }
      debugPrint('✅ Local cache saved for offline transaction');
    } catch (e) {
      debugPrint('⚠️ Local cache save failed: $e');
    }

    await _routeExcessPaymentFifo(
      txId: localHeaderId,
      type: type,
      partyId: partyId,
      partyType: partyType,
      excessPaid: excessPaid,
      paymentMethod: paymentMethod,
      sellerId: sellerId,
    );

    return localHeaderId;
  }

  Future<void> _routeExcessPaymentFifo({
    required String txId,
    required String type,
    required String partyId,
    required String partyType,
    required double excessPaid,
    required String paymentMethod,
    required String? sellerId,
  }) async {
    if (excessPaid <= 0 || partyId.isEmpty) return;
    final prefix = type == 'sale' ? '#FAC-' : '#ACH-';
    final cleanId = txId.replaceAll('-', '').toUpperCase();
    final shortRef = cleanId.length > 8 ? cleanId.substring(0, 8) : cleanId;
    await DebtService().recordPayment(
      partyId: partyId,
      partyType: partyType,
      paymentAmount: excessPaid,
      paymentMethod: paymentMethod,
      notes: 'Règlement excédent lors de $prefix$shortRef (imputation FIFO)',
      driverId: sellerId ?? '',
    );
  }

  Future<double> getTodaySaleRevenue(String sellerId) async {
    // 1. Calculate Local Day Range (Start & End)
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    // 2. Convert to UTC ISO Strings
    final startIso = startOfDay.toUtc().toIso8601String();
    final endIso = endOfDay.toUtc().toIso8601String();

    debugPrint('💰 [REVENUE_DEBUG] Fetching for seller: $sellerId (Item-Centric)');

    double totalRevenue = 0.0;
    final isConnected = await _connectivity.isConnected();

    if (isConnected) {
      try {
        // ONLINE: Use the dedicated gross revenue view
        final dynamic response = await _supabase
            .from('transaction_gross_revenue')
            .select('gross_revenue')
            .eq('created_by', sellerId)
            .gte('created_at', startIso)
            .lt('created_at', endIso);

        final List<dynamic> data = response as List<dynamic>;
        for (var item in data) {
          totalRevenue += (item['gross_revenue'] as num).toDouble();
        }
        debugPrint('💰 [REVENUE_DEBUG] Remote Total (Items): $totalRevenue');
        return totalRevenue;
      } catch (e) {
        debugPrint('⚠️ [REVENUE_DEBUG] Remote fetch failed: $e');
      }
    }

    // OFFLINE / FALLBACK: Sum items locally
    try {
      final db = await _db.database;
      final localSales = await db.rawQuery('''
        SELECT 
          t.created_at,
          t.discount,
          (SELECT SUM(total_price) FROM transaction_items WHERE transaction_id = t.id) as gross_total
        FROM transactions t
        WHERE t.category = 'sale' AND t.created_by = ?
      ''', [sellerId]);

      for (var tx in localSales) {
        final createdAtStr = tx['created_at'] as String;
        final createdAt = DateTime.tryParse(createdAtStr);

        if (createdAt != null) {
          final localCreatedAt = createdAt.toLocal();
          if (localCreatedAt.isAfter(startOfDay.subtract(const Duration(milliseconds: 1))) &&
              localCreatedAt.isBefore(endOfDay)) {
            final grossTotal = (tx['gross_total'] as num?)?.toDouble() ?? 0.0;
            totalRevenue += grossTotal;
          }
        }
      }
      debugPrint('💰 [REVENUE_DEBUG] Local Total (Items): $totalRevenue');
    } catch (e) {
      debugPrint('❌ [REVENUE_DEBUG] Local calc failed: $e');
    }

    return totalRevenue;
  }

  Future<double> getTodayTotalRevenue(String sellerId) async {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    final startIso = startOfDay.toUtc().toIso8601String();
    final endIso = endOfDay.toUtc().toIso8601String();

    double totalRevenue = 0.0;
    final isConnected = await _connectivity.isConnected();

    if (isConnected) {
      try {
        final dynamic response = await _supabase
            .from('transactions')
            .select('category, total_amount')
            .or('driver_id.eq.$sellerId,created_by.eq.$sellerId')
            .inFilter('category', ['sale', 'sale_return'])
            .eq('is_cancelled', false)
            .gte('created_at', startIso)
            .lt('created_at', endIso);

        for (var item in response as List) {
          final amt = (item['total_amount'] as num?)?.toDouble() ?? 0.0;
          if (item['category'] == 'sale_return') {
            totalRevenue -= amt;
          } else {
            totalRevenue += amt;
          }
        }
        totalRevenue += await _getLocalRevenueSum(
          sellerId,
          startOfDay,
          endOfDay,
          unsyncedOnly: true,
        );
        return totalRevenue;
      } catch (e) {
        debugPrint('⚠️ Remote revenue fetch failed: $e');
      }
    }

    return await _getLocalRevenueSum(
      sellerId,
      startOfDay,
      endOfDay,
      unsyncedOnly: false,
    );
  }

  Future<double> _getLocalRevenueSum(
    String sellerId,
    DateTime startOfDay,
    DateTime endOfDay, {
    required bool unsyncedOnly,
  }) async {
    double sum = 0.0;
    try {
      final db = await _db.database;
      final where = unsyncedOnly
          ? "category IN ('sale', 'sale_return') AND (created_by = ? OR driver_id = ?) AND is_synced = 0"
          : "category IN ('sale', 'sale_return') AND (created_by = ? OR driver_id = ?)";
      final localRows = await db.query(
        'transactions',
        columns: ['created_at', 'category', 'total_amount'],
        where: where,
        whereArgs: [sellerId, sellerId],
      );

      for (var tx in localRows) {
        final createdAtStr = tx['created_at'] as String?;
        final createdAt = createdAtStr != null ? DateTime.tryParse(createdAtStr) : null;
        if (createdAt == null) continue;
        final localCreatedAt = createdAt.toLocal();
        if (!localCreatedAt.isBefore(startOfDay) && localCreatedAt.isBefore(endOfDay)) {
          final amt = (tx['total_amount'] as num?)?.toDouble() ?? 0.0;
          sum += (tx['category'] == 'sale_return') ? -amt : amt;
        }
      }
    } catch (e) {
      debugPrint('❌ Local revenue calc failed: $e');
    }
    return sum;
  }

  Future<List<Map<String, dynamic>>> getTodaySalesTransactions(String sellerId) async {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    final startIso = startOfDay.toUtc().toIso8601String();
    final endIso = endOfDay.toUtc().toIso8601String();

    final isConnected = await _connectivity.isConnected();
    List<Map<String, dynamic>> salesList = [];
    final profileService = ProfileService();

    bool remoteLoaded = false;
    if (isConnected) {
      try {
        final response = await _supabase
            .from('transactions')
            .select('*')
            .or('driver_id.eq.$sellerId,created_by.eq.$sellerId')
            .eq('category', 'sale')
            .eq('is_cancelled', false)
            .gte('created_at', startIso)
            .lt('created_at', endIso)
            .order('created_at', ascending: false);

        for (var row in response as List) {
          final isOrder = row['source'] == 'order_delivery';
          final reference = isOrder ? (row['order_id'] ?? row['id']) : row['id'];
          final totalAmount = (row['total_amount'] as num?)?.toDouble() ?? 0.0;
          final amountPaid = (row['amount_paid'] as num?)?.toDouble() ?? 0.0;
          
          String customerName = 'Client Inconnu';
          if (row['party_id'] != null) {
            final profile = await profileService.getProfileOffline(row['party_id']);
            if (profile != null) customerName = profile.name;
          }

          salesList.add({
            'id': row['id'],
            'type': isOrder ? 'order' : 'direct_sale',
            'reference': reference.toString().substring(0, 8),
            'customer_name': customerName,
            'total_amount': totalAmount,
            'amount_paid': amountPaid,
            'remaining_debt': totalAmount - amountPaid,
            'created_at': row['created_at'],
          });
        }
        remoteLoaded = true;
      } catch (e) {
        debugPrint('Error fetching remote sales transactions: $e');
      }
    }

    try {
      final db = await _db.database;
      final localSales = await db.query(
        'transactions',
        where: remoteLoaded
            ? 'category = ? AND (created_by = ? OR driver_id = ?) AND is_synced = 0'
            : 'category = ? AND (created_by = ? OR driver_id = ?)',
        whereArgs: ['sale', sellerId, sellerId],
        orderBy: 'created_at DESC',
      );

      for (var row in localSales) {
        final createdAtStr = row['created_at'] as String?;
        if (createdAtStr != null) {
          final createdAt = DateTime.tryParse(createdAtStr);
          if (createdAt != null) {
            final localCreatedAt = createdAt.toLocal();
            if (localCreatedAt.isAfter(startOfDay.subtract(const Duration(milliseconds: 1))) &&
                localCreatedAt.isBefore(endOfDay)) {
              
              final isOrder = row['source'] == 'order_delivery';
              final reference = isOrder ? (row['order_id'] ?? row['id']) : row['id'];
              final totalAmount = (row['total_amount'] as num?)?.toDouble() ?? 0.0;
              final amountPaid = (row['amount_paid'] as num?)?.toDouble() ?? 0.0;
              
              String customerName = 'Client Inconnu';
              if (row['party_id'] != null) {
                 final profile = await profileService.getProfileOffline(row['party_id'] as String);
                 if (profile != null) {
                    customerName = profile.name;
                 }
              }

              salesList.add({
                'id': row['id'],
                'type': isOrder ? 'order' : 'direct_sale',
                'reference': reference.toString().substring(0, 8),
                'customer_name': customerName,
                'total_amount': totalAmount,
                'amount_paid': amountPaid,
                'remaining_debt': totalAmount - amountPaid,
                'created_at': row['created_at'],
              });
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error fetching local sales transactions: $e');
    }
    
    return salesList;
  }

  Future<void> updateWhatsAppStatus(String transactionId) async {
    // 🚨 Table 'transaction_receipts' was deleted from Supabase.
    // Tracking is now handled locally or via ephemeral logs.
  }

  Future<String> processReturn({
    required String parentTransactionId,
    required String category, // 'sale_return' or 'purchase_return'
    required String partyId,
    required String partyType, // 'customer' or 'supplier'
    required String driverId,
    required String? registerId,
    required List<ReturnItemRequest> items,
    required bool applyToDebt,
    String? notes,
  }) async {
    final isConnected = await _connectivity.isConnected();
    if (!isConnected) {
      throw Exception(
        'Connexion internet requise pour valider un avoir / retour.',
      );
    }

    try {
      final response = await _supabase.rpc(
        'process_return_transaction',
        params: {
          'p_parent_transaction_id': parentTransactionId,
          'p_category': category,
          'p_party_id': partyId,
          'p_party_type': partyType,
          'p_driver_id': driverId,
          'p_register_id': registerId,
          'p_items': items.map((e) => e.toJson()).toList(),
          'p_apply_to_debt': applyToDebt,
          'p_pre_order_id': null,
          'p_notes': (notes != null && notes.trim().isNotEmpty) ? notes.trim() : null,
        },
      );
      
      return response.toString();
    } catch (e) {
      debugPrint('Error processing return: $e');
      rethrow;
    }
  }
}
