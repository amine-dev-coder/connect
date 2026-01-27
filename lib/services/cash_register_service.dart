import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'connectivity_service.dart';
import 'database_service.dart';

class CashTransaction {
  final String id;
  final String registerId;
  final String title;
  final double amount;
  final DateTime timestamp;
  final bool isInflow;
  final String? type;

  CashTransaction({
    required this.id,
    required this.registerId,
    required this.title,
    required this.amount,
    required this.timestamp,
    required this.isInflow,
    this.type,
  });

  factory CashTransaction.fromJson(Map<String, dynamic> json) =>
      CashTransaction(
        id: json['id'],
        registerId: json['register_id'],
        title: json['title'],
        amount: (json['amount'] as num).toDouble(),
        timestamp: DateTime.parse(json['timestamp']),
        isInflow: json['is_inflow'] == 1 || json['is_inflow'] == true,
        type: json['type'],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'register_id': registerId,
        'title': title,
        'amount': amount,
        'timestamp': timestamp.toIso8601String(),
        'is_inflow': isInflow,
        'type': type,
      };
}

class CashRegisterData {
  final String id;
  final String driverId;
  final DateTime date;
  double openingBalance;
  List<CashTransaction> transactions;
  bool isClosed;
  double? actualClosingBalance;
  String? discrepancyReason;
  String? driverName;

  CashRegisterData({
    required this.id,
    required this.driverId,
    required this.date,
    this.openingBalance = 0.0,
    this.transactions = const [],
    this.isClosed = false,
    this.actualClosingBalance,
    this.discrepancyReason,
    this.driverName,
  });

  bool get isInitialized => openingBalance > 0;

  double get totalInflows => transactions
      .where((t) => t.isInflow)
      .fold(0.0, (sum, t) => sum + t.amount);

  double get totalOutflows => transactions
      .where((t) => !t.isInflow)
      .fold(0.0, (sum, t) => sum + t.amount);

  double get expectedBalance => openingBalance + totalInflows - totalOutflows;

  factory CashRegisterData.fromJson(Map<String, dynamic> json,
          [List<dynamic>? transJson]) =>
      CashRegisterData(
        id: json['id'],
        driverId: json['driver_id'],
        date: DateTime.parse(json['date']),
        openingBalance: (json['opening_balance'] as num).toDouble(),
        isClosed: json['is_closed'] == 1 || json['is_closed'] == true,
        actualClosingBalance: json['actual_closing_balance'] != null
            ? (json['actual_closing_balance'] as num).toDouble()
            : null,
        discrepancyReason: json['discrepancy_reason'],
        driverName: json['profiles']?['name'] ?? json['driver_name'],
        transactions: transJson != null
            ? transJson.map((t) => CashTransaction.fromJson(t)).toList()
            : [],
      );
}

class CashRegisterService {
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _db = DatabaseService();

  static const String tableRegisters = 'cash_registers';
  static const String tableTransactions = 'cash_transactions';

  static final CashRegisterService _instance = CashRegisterService._internal();
  factory CashRegisterService() => _instance;
  CashRegisterService._internal();

  String? _getCurrentUserId() => _supabase.auth.currentUser?.id;

  Future<CashRegisterData?> getRegisterForDate(DateTime date,
      [String? driverId]) async {
    final uid = driverId ?? _getCurrentUserId();
    if (uid == null) return null;

    final dateStr =
        "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final response = await _supabase
            .from(tableRegisters)
            .select('*, profiles!cash_registers_driver_id_fkey(name)')
            .eq('driver_id', uid)
            .eq('date', dateStr)
            .maybeSingle();

        if (response != null) {
          final List transResponse = await _supabase
              .from(tableTransactions)
              .select()
              .eq('register_id', response['id'])
              .order('timestamp');

          final data = CashRegisterData.fromJson(response, transResponse);
          // Cache locally
          await _db.insert('cash_registers', {
            'id': data.id,
            'driver_id': data.driverId,
            'date': dateStr,
            'opening_balance': data.openingBalance,
            'is_closed': data.isClosed ? 1 : 0,
            'actual_closing_balance': data.actualClosingBalance,
            'discrepancy_reason': data.discrepancyReason,
            'is_synced': 1
          });
          for (var t in data.transactions) {
            await _db.insert('cash_transactions', {
              ...t.toJson(),
              'is_inflow': t.isInflow ? 1 : 0,
              'is_synced': 1
            });
          }
          return data;
        }
      } catch (e) {
        debugPrint('Remote register fetch failed: $e');
      }
    }

    // Local fallback
    final localReg = await _db.query('cash_registers',
        where: 'driver_id = ? AND date = ?', whereArgs: [uid, dateStr]);
    if (localReg.isNotEmpty) {
      final regId = localReg.first['id'];
      final localTrans = await _db.query('cash_transactions',
          where: 'register_id = ?', whereArgs: [regId]);
      return CashRegisterData.fromJson(localReg.first, localTrans);
    }
    return null;
  }

  Future<void> setOpeningBalance(DateTime date, double amount) async {
    final uid = _getCurrentUserId();
    if (uid == null) return;

    final dateStr =
        "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

    final registerId = 'reg_${uid}_$dateStr';
    final regData = {
      'id': registerId,
      'driver_id': uid,
      'date': dateStr,
      'opening_balance': amount,
      'is_closed': 0,
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _supabase.from(tableRegisters).upsert(regData);
        await _db.insert('cash_registers', {...regData, 'is_synced': 1});
        await _addFoodAllowance(registerId, connected);
        return;
      } catch (e) {
        debugPrint('Remote opening balance failed: $e');
      }
    }

    await _db.insert('cash_registers', {...regData, 'is_synced': 0});
    await _db.addToSyncQueue(tableRegisters, registerId, 'INSERT', regData);
    await _addFoodAllowance(registerId, false);
  }

  Future<void> _addFoodAllowance(String registerId, bool connected) async {
    final transactionId = '${registerId}_food';
    final data = {
      'id': transactionId,
      'register_id': registerId,
      'title': 'Frais de repas (Déduction automatique)',
      'amount': 250.0,
      'is_inflow': 0,
      'type': 'food',
      'timestamp': DateTime.now().toIso8601String(),
    };

    if (connected) {
      try {
        await _supabase.from(tableTransactions).upsert(data);
        await _db.insert('cash_transactions', {...data, 'is_synced': 1});
        return;
      } catch (e) {
        debugPrint('Remote food allowance failed: $e');
      }
    }

    await _db.insert('cash_transactions', {...data, 'is_synced': 0});
    await _db.addToSyncQueue(tableTransactions, transactionId, 'INSERT', data);
  }

  Future<void> addTransaction(
      String registerId, String title, double amount, bool isInflow,
      [String? type]) async {
    final transactionId = 'trans_${DateTime.now().millisecondsSinceEpoch}';
    final data = {
      'id': transactionId,
      'register_id': registerId,
      'title': title,
      'amount': amount,
      'is_inflow': isInflow ? 1 : 0,
      'type': type ?? (isInflow ? 'sale' : 'expense'),
      'timestamp': DateTime.now().toIso8601String(),
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _supabase.from(tableTransactions).insert({
          ...data,
          'is_inflow': isInflow // Supabase expects boolean
        });
        await _db.insert('cash_transactions', {...data, 'is_synced': 1});
        return;
      } catch (e) {
        debugPrint('Remote transaction add failed: $e');
      }
    }

    await _db.insert('cash_transactions', {...data, 'is_synced': 0});
    await _db.addToSyncQueue(tableTransactions, transactionId, 'INSERT',
        {...data, 'is_inflow': isInflow});
  }

  Future<void> addTransactionByDate(
      DateTime date, String title, double amount, bool isInflow,
      [String? type]) async {
    final reg = await getRegisterForDate(date);
    if (reg == null) {
      throw Exception('Register not initialized for this date.');
    }
    await addTransaction(reg.id, title, amount, isInflow, type);
  }

  Future<void> closeRegister(
      String registerId, double actualBalance, String? reason) async {
    final data = {
      'is_closed': 1,
      'actual_closing_balance': actualBalance,
      'discrepancy_reason': reason,
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        await _supabase.from(tableRegisters).update({
          'is_closed': true,
          'actual_closing_balance': actualBalance,
          'discrepancy_reason': reason,
        }).eq('id', registerId);

        await _db.database.then((db) => db.update(
            'cash_registers', {...data, 'is_synced': 1},
            where: 'id = ?', whereArgs: [registerId]));
        return;
      } catch (e) {
        debugPrint('Remote register close failed: $e');
      }
    }

    await _db.database.then((db) => db.update(
        'cash_registers', {...data, 'is_synced': 0},
        where: 'id = ?', whereArgs: [registerId]));
    await _db.addToSyncQueue(tableRegisters, registerId, 'UPDATE', {
      'is_closed': true,
      'actual_closing_balance': actualBalance,
      'discrepancy_reason': reason,
    });
  }

  Future<void> reopenRegister(String registerId) async {
    final adminId = _getCurrentUserId();
    final data = {
      'is_closed': false,
      'reopened_at': DateTime.now().toIso8601String(),
      'reopened_by': adminId,
    };

    final connected = await _connectivity.isConnected();
    if (connected) {
      await _supabase.from(tableRegisters).update(data).eq('id', registerId);
    }

    await _db.database.then((db) => db.update(
        'cash_registers', {...data, 'is_closed': 0},
        where: 'id = ?', whereArgs: [registerId]));
    // Reopen is usually an admin action, might not need complex offline support but added for consistency
    if (!connected) {
      await _db.addToSyncQueue(tableRegisters, registerId, 'UPDATE', data);
    }
  }

  Future<List<CashRegisterData>> getAllRegisters() async {
    final response = await _supabase
        .from(tableRegisters)
        .select('*, profiles!cash_registers_driver_id_fkey(name)')
        .order('date', ascending: false);

    final List<CashRegisterData> results = [];
    for (var reg in response as List) {
      results.add(CashRegisterData.fromJson(reg));
    }
    return results;
  }

  Future<bool> isInitialized(DateTime date) async {
    final reg = await getRegisterForDate(date);
    return reg != null && reg.openingBalance > 0;
  }
}
