import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'connectivity_service.dart';
import 'database_service.dart';
import 'driver_permission_service.dart';
import 'persistent_cache_service.dart';

class CashTransaction {
  final String id;
  final String registerId;
  final String title;
  final double amount;
  final DateTime timestamp;
  final bool isInflow;
  final String? type;
  final String? category;
  final String? expenseCategoryId;

  CashTransaction({
    required this.id,
    required this.registerId,
    required this.title,
    required this.amount,
    required this.timestamp,
    required this.isInflow,
    this.type,
    this.category,
    this.expenseCategoryId,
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
        category: json['category'],
        expenseCategoryId: json['expense_category_id'],
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'register_id': registerId,
    'title': title,
    'amount': amount,
    'timestamp': timestamp.toIso8601String(),
    'is_inflow': isInflow,
    'type': type,
    'category': category,
    'expense_category_id': expenseCategoryId,
  };
}

class CashRegisterAuditEntry {
  final String id;
  final String cashRegisterId;
  final String actionType;
  final String? performedBy;
  final String? performedByName;
  final DateTime performedAt;
  final String? reason;
  final Map<String, dynamic>? metadata;

  CashRegisterAuditEntry({
    required this.id,
    required this.cashRegisterId,
    required this.actionType,
    this.performedBy,
    this.performedByName,
    required this.performedAt,
    this.reason,
    this.metadata,
  });

  factory CashRegisterAuditEntry.fromJson(Map<String, dynamic> json) {
    return CashRegisterAuditEntry(
      id: json['id'].toString(),
      cashRegisterId: json['cash_register_id'].toString(),
      actionType: json['action_type']?.toString() ?? '',
      performedBy: json['performed_by']?.toString(),
      performedByName: json['performed_by_name']?.toString(),
      performedAt:
          DateTime.tryParse(json['performed_at']?.toString() ?? '') ??
          DateTime.now(),
      reason: json['reason']?.toString(),
      metadata: json['metadata'] is Map
          ? Map<String, dynamic>.from(json['metadata'] as Map)
          : null,
    );
  }
}

class CashArchiveSummary {
  final double totalLiquidity;
  final double adminBalance;
  final double openDriversBalance;
  final int openDriversCount;
  final int discrepanciesCount;
  final int totalCount;

  const CashArchiveSummary({
    required this.totalLiquidity,
    required this.adminBalance,
    required this.openDriversBalance,
    required this.openDriversCount,
    required this.discrepanciesCount,
    required this.totalCount,
  });

  factory CashArchiveSummary.fromJson(Map<String, dynamic> json) {
    return CashArchiveSummary(
      totalLiquidity: (json['total_liquidity'] as num?)?.toDouble() ?? 0.0,
      adminBalance: (json['admin_balance'] as num?)?.toDouble() ?? 0.0,
      openDriversBalance:
          (json['open_drivers_balance'] as num?)?.toDouble() ?? 0.0,
      openDriversCount: (json['open_drivers_count'] as num?)?.toInt() ?? 0,
      discrepanciesCount: (json['discrepancies_count'] as num?)?.toInt() ?? 0,
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class CashArchiveWorkspaceResult {
  final CashArchiveSummary summary;
  final List<CashRegisterData> registers;
  final bool isFromCache;
  final DateTime? fetchedAt;

  const CashArchiveWorkspaceResult({
    required this.summary,
    required this.registers,
    required this.isFromCache,
    this.fetchedAt,
  });
}

class CashRegisterDetailsBundle {
  final List<CashTransaction> transactions;
  final List<CashRegisterAuditEntry> auditLogs;

  const CashRegisterDetailsBundle({
    required this.transactions,
    required this.auditLogs,
  });
}

class CashRegisterData {
  final String id;
  final String driverId;
  final DateTime date;
  final DateTime? createdAt;
  final DateTime? closedAt;
  final DateTime? reopenedAt;
  final String? reopenedBy;
  List<CashTransaction> transactions;
  bool isClosed;
  double? actualClosingBalance;
  double? discrepancyAmount;
  String? discrepancyReason;
  String? driverName;
  String? driverRole;
  String status;
  final double openingBalance;
  final String type;
  final double? summaryTotalInflows;
  final double? summaryTotalOutflows;
  final double? operationalInflows;
  final double? operationalOutflows;
  final double? transfersIn;
  final double? transfersOut;
  final double? expectedBeforeClose;
  final int? txCount;
  final int? auditCount;

  CashRegisterData({
    required this.id,
    required this.driverId,
    required this.date,
    this.createdAt,
    this.closedAt,
    this.reopenedAt,
    this.reopenedBy,
    this.transactions = const [],
    this.isClosed = false,
    this.actualClosingBalance,
    this.discrepancyAmount,
    this.discrepancyReason,
    this.driverName,
    this.driverRole,
    this.status = 'open',
    this.openingBalance = 0.0,
    this.type = 'driver',
    this.summaryTotalInflows,
    this.summaryTotalOutflows,
    this.operationalInflows,
    this.operationalOutflows,
    this.transfersIn,
    this.transfersOut,
    this.expectedBeforeClose,
    this.txCount,
    this.auditCount,
  });

  bool get isAdminRegister => type.toLowerCase() == 'admin';

  bool get hasDiscrepancy =>
      (discrepancyAmount ?? 0.0).abs() > 0.009 ||
      (discrepancyReason != null && discrepancyReason!.trim().isNotEmpty);

  DateTime get effectiveDate => (closedAt ?? date).toLocal();

  bool get wasClosedToday {
    if (!isClosed) return false;
    final ref = (closedAt ?? date).toLocal();
    final now = DateTime.now();
    return ref.year == now.year && ref.month == now.month && ref.day == now.day;
  }

  double? overrideExpectedBalance;

  double get totalInflows {
    if (transactions.isEmpty && summaryTotalInflows != null) {
      return summaryTotalInflows!;
    }
    final int cents = transactions
        .where((t) => t.isInflow)
        .fold(0, (sum, t) => sum + (t.amount * 100).round());
    return cents / 100.0;
  }

  double get totalOutflows {
    if (transactions.isEmpty && summaryTotalOutflows != null) {
      return summaryTotalOutflows!;
    }
    final int cents = transactions
        .where((t) => !t.isInflow)
        .fold(0, (sum, t) => sum + (t.amount * 100).round());
    return cents / 100.0;
  }

  double get expectedBalance {
    if (overrideExpectedBalance != null) return overrideExpectedBalance!;
    final int openingCents = (openingBalance * 100).round();
    final int totalIn = transactions
        .where((t) => t.isInflow)
        .fold(0, (sum, t) => sum + (t.amount * 100).round());
    final int totalOut = transactions
        .where((t) => !t.isInflow)
        .fold(0, (sum, t) => sum + (t.amount * 100).round());
    return (openingCents + totalIn - totalOut) / 100.0;
  }

  factory CashRegisterData.fromJson(
    Map<String, dynamic> json, [
    List<dynamic>? transJson,
  ]) {
    final data = CashRegisterData(
      id: json['id'],
      driverId: json['driver_id'],
      date: DateTime.parse(json['date']),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      closedAt: json['closed_at'] != null
          ? DateTime.tryParse(json['closed_at'].toString())
          : null,
      reopenedAt: json['reopened_at'] != null
          ? DateTime.tryParse(json['reopened_at'].toString())
          : null,
      reopenedBy: json['reopened_by']?.toString(),
      isClosed: json['is_closed'] == 1 || json['is_closed'] == true,
      actualClosingBalance: json['actual_closing_balance'] != null
          ? (json['actual_closing_balance'] as num).toDouble()
          : null,
      discrepancyAmount: json['discrepancy_amount'] != null
          ? (json['discrepancy_amount'] as num).toDouble()
          : null,
      discrepancyReason: json['discrepancy_reason'],
      driverName: json['profiles']?['name'] ?? json['driver_name'],
      driverRole: json['profiles']?['role'] ?? json['driver_role'],
      status: json['status'] ?? 'open',
      openingBalance: (json['opening_balance'] as num?)?.toDouble() ?? 0.0,
      type: json['type'] ?? 'driver',
      summaryTotalInflows: (json['total_inflows'] as num?)?.toDouble(),
      summaryTotalOutflows: (json['total_outflows'] as num?)?.toDouble(),
      operationalInflows: (json['operational_inflows'] as num?)?.toDouble(),
      operationalOutflows: (json['operational_outflows'] as num?)?.toDouble(),
      transfersIn: (json['transfers_in'] as num?)?.toDouble(),
      transfersOut: (json['transfers_out'] as num?)?.toDouble(),
      expectedBeforeClose: (json['expected_before_close'] as num?)?.toDouble(),
      txCount: (json['tx_count'] as num?)?.toInt(),
      auditCount: (json['audit_count'] as num?)?.toInt(),
      transactions: transJson != null
          ? transJson.map((t) => CashTransaction.fromJson(t)).toList()
          : [],
    );
    if (transJson == null && json['current_balance'] != null) {
      data.overrideExpectedBalance = (json['current_balance'] as num)
          .toDouble();
    }
    return data;
  }
}

class CashRegisterService {
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _cache = PersistentCacheService();

  static const String _archiveCacheKey = 'cash_archive_workspace_v1';
  static const String _registerSelectCols =
      'id, driver_id, date, created_at, closed_at, reopened_at, reopened_by, is_closed, actual_closing_balance, discrepancy_amount, discrepancy_reason, status, opening_balance, type, current_balance';
  static const String _txSelectCols =
      'id, register_id, title, amount, timestamp, is_inflow, type, category, expense_category_id';

  Future<void> _invalidateRegisterCaches() async {
    try {
      await _cache.clearCache('admin_register_snapshot');
      await _cache.clearCache('system_open_registers');
      await _cache.clearCache(_archiveCacheKey);
      final uid = _getCurrentUserId();
      if (uid != null && uid.isNotEmpty) {
        await _cache.clearCache('driver_dashboard_workspace_$uid');
        await _cache.clearCache('driver_kpi_progress_$uid');
      }
    } catch (e) {
      debugPrint('Register cache invalidation warning: $e');
    }
  }

  static const String tableRegisters = 'cash_registers';
  static const String tableTransactions = 'cash_transactions';

  static final CashRegisterService _instance = CashRegisterService._internal();
  factory CashRegisterService() => _instance;
  CashRegisterService._internal();

  String? _getCurrentUserId() => _supabase.auth.currentUser?.id;

  Future<void> _checkConnectivity() async {
    if (!await _connectivity.isConnected()) {
      throw Exception(
        'Connexion Internet requise pour cette opération. / Internet connection required.',
      );
    }
  }

  Future<CashRegisterData?> getRegisterForDate(
    DateTime date, [
    String? driverId,
  ]) async {
    final uid = driverId ?? _getCurrentUserId();
    if (uid == null) {
      throw Exception(
        'Erreur d\'authentification. Veuillez vous reconnecter. / Auth error, please relogin.',
      );
    }

    final dateStr =
        "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

    await _checkConnectivity();
    try {
      final response = await _supabase
          .from(tableRegisters)
          .select(_registerSelectCols)
          .eq('driver_id', uid)
          .eq('date', dateStr)
          .maybeSingle();

      if (response != null) {
        final List remoteTrans = await _supabase
            .from(tableTransactions)
            .select(_txSelectCols)
            .eq('register_id', response['id'])
            .order('timestamp', ascending: false)
            .limit(200);

        return CashRegisterData.fromJson(response, remoteTrans);
      }
    } catch (e) {
      debugPrint('Remote register fetch failed for date $dateStr: $e');
      rethrow;
    }
    return null;
  }

  /// Returns the open driver register first (even from a prior day), or falls back to the latest driver register.
  Future<CashRegisterData?> getActiveRegister() async {
    final uid = _getCurrentUserId();
    if (uid == null) {
      throw Exception(
        'Erreur d\'authentification. Veuillez vous reconnecter. / Auth error, please relogin.',
      );
    }

    await _checkConnectivity();

    try {
      var response = await _supabase
          .from(tableRegisters)
          .select(_registerSelectCols)
          .eq('driver_id', uid)
          .eq('type', 'driver')
          .eq('is_closed', false)
          .order('date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      response ??= await _supabase
          .from(tableRegisters)
          .select(_registerSelectCols)
          .eq('driver_id', uid)
          .eq('type', 'driver')
          .order('date', ascending: false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      if (response != null) {
        final List remoteTrans = await _supabase
            .from(tableTransactions)
            .select(_txSelectCols)
            .eq('register_id', response['id'])
            .order('timestamp', ascending: false)
            .limit(200);

        return CashRegisterData.fromJson(response, remoteTrans);
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching active register: $e');
      rethrow;
    }
  }

  /// Fetches the authoritative live expected balance for [registerId].
  Future<double> getLiveRegisterBalance(String registerId) async {
    await _checkConnectivity();
    final reg = await _supabase
        .from(tableRegisters)
        .select('opening_balance, is_closed')
        .eq('id', registerId)
        .single()
        .timeout(const Duration(seconds: 8));
    if (reg['is_closed'] == true) {
      throw Exception('Cette caisse a déjà été clôturée.');
    }
    final double opening = (reg['opening_balance'] as num?)?.toDouble() ?? 0.0;
    final List rows = await _supabase
        .from(tableTransactions)
        .select('amount, is_inflow')
        .eq('register_id', registerId)
        .timeout(const Duration(seconds: 8));
    double delta = 0.0;
    for (final row in rows) {
      final amt = (row['amount'] as num?)?.toDouble() ?? 0.0;
      final isInflow = row['is_inflow'] == true;
      delta += isInflow ? amt : -amt;
    }
    return ((opening + delta) * 100).roundToDouble() / 100;
  }

  /// Alias for getActiveRegister for backwards compatibility in external logic.
  Future<CashRegisterData?> findActiveRegister() async {
    return await getActiveRegister();
  }

  /// Returns the current expected balance of the active register.
  Future<double> getCurrentBalance() async {
    final register = await getActiveRegister();
    if (register == null || register.isClosed) return 0.0;
    return register.expectedBalance;
  }

  /// Returns balance plus closure status of the latest driver register.
  Future<({double balance, bool isClosed, bool closedToday, bool exists})>
  getCurrentCashSummary() async {
    final register = await getActiveRegister();
    if (register == null) {
      return (balance: 0.0, isClosed: true, closedToday: false, exists: false);
    }
    final canViewBalance = DriverPermissionService().canViewCashBalance;
    return (
      balance: (!canViewBalance || register.isClosed)
          ? 0.0
          : register.expectedBalance,
      isClosed: register.isClosed,
      closedToday: register.wasClosedToday,
      exists: true,
    );
  }

  /// Lightweight Admin register ID + balance summary without pulling `cash_transactions`.
  Future<({String? registerId, double balance})?>
  getAdminRegisterSummary() async {
    final uid = _getCurrentUserId();
    if (uid == null) {
      throw Exception('Erreur d\'authentification. Veuillez vous reconnecter.');
    }

    await _checkConnectivity();
    final regRow = await _supabase
        .from(tableRegisters)
        .select('id')
        .eq('type', 'admin')
        .eq('is_closed', false)
        .order('created_at', ascending: true)
        .limit(1)
        .maybeSingle();

    if (regRow == null) return null;

    final totalCash = await _supabase.rpc(
      'get_user_cash_balance',
      params: {'arg_user_id': uid},
    );

    return (
      registerId: regRow['id']?.toString(),
      balance: (totalCash as num?)?.toDouble() ?? 0.0,
    );
  }

  Future<CashRegisterData?> getCachedAdminRegister() async {
    try {
      final raw = await _cache.getCache('admin_register_snapshot');
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final regJson = map['register'] is Map
            ? Map<String, dynamic>.from(map['register'] as Map)
            : null;
        if (regJson == null) return null;
        final txList = (map['transactions'] as List?) ?? const [];
        final data = CashRegisterData.fromJson(regJson, txList);
        data.overrideExpectedBalance =
            (map['total_cash'] as num?)?.toDouble() ?? 0.0;
        return data;
      }
    } catch (e) {
      debugPrint('Error reading cached admin register: $e');
    }
    return null;
  }

  /// Returns the shared permanent Admin register if one has been initialized, or null.
  Future<CashRegisterData?> getAdminRegister({
    bool includeTransactions = true,
  }) async {
    final uid = _getCurrentUserId();
    if (uid == null) {
      throw Exception('Erreur d\'authentification. Veuillez vous reconnecter.');
    }

    if (!await _connectivity.isConnected()) {
      final cached = await getCachedAdminRegister();
      if (cached != null) return cached;
      throw Exception(
        'Mode hors-ligne : caisse Admin non disponible en cache.',
      );
    }

    try {
      final response = await _supabase
          .from(tableRegisters)
          .select(
            'id, driver_id, date, created_at, closed_at, reopened_at, reopened_by, is_closed, actual_closing_balance, discrepancy_amount, discrepancy_reason, status, opening_balance, type, current_balance, profiles!cash_registers_driver_id_fkey(name, role)',
          )
          .eq('type', 'admin')
          .eq('is_closed', false)
          .order('created_at', ascending: true)
          .limit(1)
          .maybeSingle();

      if (response != null) {
        List remoteTrans = const [];
        if (includeTransactions) {
          remoteTrans = await _supabase
              .from(tableTransactions)
              .select(
                'id, register_id, title, amount, timestamp, is_inflow, type, category, expense_category_id',
              )
              .eq('register_id', response['id'])
              .order('timestamp', ascending: false)
              .limit(200);
        }

        // Fetch the shared permanent Admin physical cash balance securely via RPC
        final totalCash = await _supabase.rpc(
          'get_user_cash_balance',
          params: {'arg_user_id': uid},
        );
        final double balance = totalCash is num
            ? totalCash.toDouble()
            : (double.tryParse(totalCash?.toString() ?? '') ?? 0.0);

        await _cache.setCache('admin_register_snapshot', {
          'register': response,
          'transactions': remoteTrans,
          'total_cash': balance,
        });

        final data = CashRegisterData.fromJson(response, remoteTrans);
        data.overrideExpectedBalance = balance;
        return data;
      }
    } catch (e) {
      debugPrint('Error fetching admin register: $e');
      final cached = await getCachedAdminRegister();
      if (cached != null) return cached;
      rethrow;
    }
    return null;
  }

  /// Initializes the Admin register via RPC if it doesn't already exist.
  Future<void> initAdminRegister() async {
    final uid = _getCurrentUserId();
    if (uid == null) throw Exception('Auth error');
    await _checkConnectivity();
    try {
      await _supabase.rpc(
        'get_or_create_admin_register',
        params: {'arg_admin_id': uid},
      );
    } catch (e) {
      debugPrint('Error initializing admin register via RPC: $e');
      rethrow;
    }
  }

  /// Creates a new register via server RPC `create_cash_register`, respecting closed-today guards.
  Future<void> createNewRegister() async {
    final uid = _getCurrentUserId();
    if (uid == null) {
      throw Exception('Utilisateur non identifié. / User not authenticated.');
    }

    await _checkConnectivity();
    try {
      await _supabase.rpc(
        'create_cash_register',
        params: {'arg_driver_id': uid},
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error creating register: $e');
      rethrow;
    }
  }

  Future<void> addTransaction(
    String registerId,
    String title,
    double amount,
    bool isInflow, [
    String? type,
    bool forceNullType = false,
    String? category,
    String? expenseCategoryId,
  ]) async {
    await _checkConnectivity();
    try {
      await _supabase.rpc(
        'add_cash_transaction',
        params: {
          'arg_register_id': registerId,
          'arg_amount': amount,
          'arg_is_inflow': isInflow,
          'arg_title': title,
          'arg_category': forceNullType
              ? (category ?? type ?? '')
              : (category ?? type ?? 'other'),
          'arg_order_id': null,
          'arg_force_null_type': forceNullType,
          'arg_expense_category_id': expenseCategoryId,
        },
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error adding transaction: $e');
      rethrow;
    }
  }

  Future<void> recordOrderIncome(
    String registerId,
    String orderId,
    double amount,
  ) async {
    await _checkConnectivity();
    try {
      final shortRef = orderId.length > 8 ? orderId.substring(0, 8) : orderId;
      await _supabase.rpc(
        'add_cash_transaction',
        params: {
          'arg_register_id': registerId,
          'arg_amount': amount,
          'arg_is_inflow': true,
          'arg_title': 'Encaissement Commande #$shortRef',
          'arg_category': 'sale',
          'arg_order_id': orderId,
          'arg_force_null_type': false,
          'arg_expense_category_id': null,
        },
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error recording order income: $e');
      rethrow;
    }
  }

  Future<void> addTransactionToActiveRegister(
    String title,
    double amount,
    bool isInflow, [
    String? type,
    bool forceNullType = false,
    String? category,
    String? expenseCategoryId,
  ]) async {
    var reg = await getActiveRegister();
    if (reg == null) {
      await createNewRegister();
      reg = await getActiveRegister();
    }

    if (reg == null) {
      throw Exception('Failed to initialize an active register');
    }
    if (reg.isClosed) {
      throw Exception(
        'La caisse est fermée pour aujourd\'hui. / Register is closed for today.',
      );
    }
    await addTransaction(
      reg.id,
      title,
      amount,
      isInflow,
      type,
      forceNullType,
      category,
      expenseCategoryId,
    );
  }

  /// Ensures the current user has an open register if none was already closed today.
  /// Throws when the register is closed for today so no cash transaction can proceed.
  Future<void> ensureOpenRegister() async {
    var active = await getActiveRegister();
    if (active != null && !active.isClosed) {
      return;
    }
    if (active != null && active.isClosed && active.wasClosedToday) {
      throw Exception(
        'La caisse est fermée pour aujourd\'hui. / Register is closed for today.',
      );
    }
    await createNewRegister();
    active = await getActiveRegister();
    if (active == null || active.isClosed) {
      throw Exception(
        'La caisse est fermée pour aujourd\'hui. / Register is closed for today.',
      );
    }
  }

  Future<void> recordOrderIncomeToActiveRegister(
    String orderId,
    double amount,
  ) async {
    var reg = await getActiveRegister();
    if (reg == null || (reg.isClosed && !reg.wasClosedToday)) {
      await createNewRegister();
      reg = await getActiveRegister();
    }

    if (reg == null) {
      throw Exception('Failed to initialize an active register');
    }
    if (reg.isClosed) {
      throw Exception(
        'La caisse est fermée pour aujourd\'hui. / Register is closed for today.',
      );
    }
    await recordOrderIncome(reg.id, orderId, amount);
  }

  /// Strict-match driver closure & immediate transfer into the existing open Admin register.
  Future<void> closeDriverRegisterStrict({
    required String registerId,
    required double countedAmount,
  }) async {
    await _checkConnectivity();

    // Ensure no offline mutations remain unsynced before closing the cashbox
    final pendingSync = await DatabaseService().query(
      'sync_queue',
      where: 'status = ?',
      whereArgs: ['PENDING'],
      limit: 1,
    );
    if (pendingSync.isNotEmpty) {
      throw Exception(
        'Synchronisation requise : vous avez des opérations hors-ligne en attente. '
        'Synchronisez vos données avant de clôturer la caisse.',
      );
    }

    try {
      await _supabase.rpc(
        'close_driver_register_strict',
        params: {
          'arg_register_id': registerId,
          'arg_counted_amount': (countedAmount * 100).roundToDouble() / 100,
        },
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error in strict driver register closure: $e');
      rethrow;
    }
  }

  /// Admin-only exceptional closure (supports variances with mandatory reason)
  /// transferring remaining cash to the shared permanent Admin register.
  Future<void> adminCloseDriverRegister({
    required String sourceRegisterId,
    required double expectedBalance,
    required double actualBalance,
    required String discrepancyReason,
    String? targetAdminRegisterId,
  }) async {
    await _checkConnectivity();
    final adminReg = targetAdminRegisterId != null
        ? null
        : await getAdminRegister(includeTransactions: false);
    final resolvedTargetId = targetAdminRegisterId ?? adminReg?.id;
    if (resolvedTargetId == null) {
      throw Exception('Aucune caisse Admin ouverte trouvée.');
    }

    try {
      await _supabase.rpc(
        'process_register_closure',
        params: {
          'arg_source_register_id': sourceRegisterId,
          'arg_target_register_id': resolvedTargetId,
          'arg_expected_balance': (expectedBalance * 100).roundToDouble() / 100,
          'arg_actual_balance': (actualBalance * 100).roundToDouble() / 100,
          'arg_discrepancy_reason': discrepancyReason,
          'arg_source_title': 'Remise Sortante (Clôture Exceptionnelle)',
          'arg_target_title': 'Remise Entrante (Clôture Exceptionnelle)',
        },
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error in admin exceptional register closure: $e');
      rethrow;
    }
  }

  Future<void> reopenRegister(
    String registerId, {
    String reason = 'Réouverture par Admin',
  }) async {
    await _checkConnectivity();
    try {
      await _supabase.rpc(
        'reopen_cash_register',
        params: {'arg_register_id': registerId, 'arg_reason': reason},
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error reopening register: $e');
      rethrow;
    }
  }

  Future<CashArchiveWorkspaceResult?> getCachedCashArchiveWorkspace() async {
    try {
      final raw = await _cache.getCache(_archiveCacheKey);
      if (raw is! Map) return null;
      final map = Map<String, dynamic>.from(raw);
      return _parseArchiveWorkspace(
        map,
        isFromCache: true,
        fetchedAt: DateTime.tryParse(map['cached_at']?.toString() ?? ''),
      );
    } catch (e) {
      debugPrint('CashArchive cache read error: $e');
      return null;
    }
  }

  CashArchiveWorkspaceResult _parseArchiveWorkspace(
    Map<String, dynamic> payload, {
    required bool isFromCache,
    DateTime? fetchedAt,
  }) {
    final summaryRaw = payload['summary'] is Map
        ? Map<String, dynamic>.from(payload['summary'] as Map)
        : <String, dynamic>{};
    final regListRaw = (payload['registers'] as List?) ?? const [];
    final regs = regListRaw
        .whereType<Map>()
        .map((e) => CashRegisterData.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    return CashArchiveWorkspaceResult(
      summary: CashArchiveSummary.fromJson(summaryRaw),
      registers: regs,
      isFromCache: isFromCache,
      fetchedAt: fetchedAt,
    );
  }

  Future<CashArchiveWorkspaceResult> getCashArchiveWorkspace({
    int limit = 120,
  }) async {
    final cached = await getCachedCashArchiveWorkspace();
    if (!await _connectivity.isConnected()) {
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune archive caisse en cache.');
    }

    try {
      final res = await _supabase
          .rpc('get_cash_archive_workspace', params: {'p_limit': limit})
          .timeout(const Duration(seconds: 12));
      if (res is! Map) {
        throw Exception('Réponse invalide de get_cash_archive_workspace.');
      }
      final payload = Map<String, dynamic>.from(res);
      final now = DateTime.now().toUtc();
      await _cache.setCache(_archiveCacheKey, {
        ...payload,
        'cached_at': now.toIso8601String(),
      });
      return _parseArchiveWorkspace(
        payload,
        isFromCache: false,
        fetchedAt: now,
      );
    } catch (e) {
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<CashRegisterDetailsBundle> getRegisterDetailsBundle(
    String registerId, {
    int txLimit = 200,
  }) async {
    await _checkConnectivity();
    final res = await _supabase
        .rpc(
          'get_cash_register_details',
          params: {'p_register_id': registerId, 'p_tx_limit': txLimit},
        )
        .timeout(const Duration(seconds: 12));

    if (res is! Map) {
      throw Exception('Réponse invalide pour les détails de la caisse.');
    }
    final map = Map<String, dynamic>.from(res);
    final txs = ((map['transactions'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => CashTransaction.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final logs = ((map['audit_logs'] as List?) ?? const [])
        .whereType<Map>()
        .map(
          (e) => CashRegisterAuditEntry.fromJson(Map<String, dynamic>.from(e)),
        )
        .toList();
    return CashRegisterDetailsBundle(transactions: txs, auditLogs: logs);
  }

  Future<List<CashRegisterData>> getAllRegisters() async {
    await _checkConnectivity();
    try {
      final response = await _supabase
          .from(tableRegisters)
          .select(
            '$_registerSelectCols, profiles!cash_registers_driver_id_fkey(name, role)',
          )
          .order('date', ascending: false)
          .limit(200);

      final List<CashRegisterData> results = [];
      for (var reg in response as List) {
        results.add(CashRegisterData.fromJson(reg));
      }
      return results;
    } catch (e) {
      debugPrint('Error fetching all registers: $e');
      rethrow;
    }
  }

  Future<bool> hasActiveRegister() async {
    try {
      final reg = await getActiveRegister();
      return reg != null;
    } catch (e) {
      return false;
    }
  }

  Future<List<CashRegisterData>> getOpenRegisters() async {
    await _checkConnectivity();
    final currentDriverId = _getCurrentUserId();
    if (currentDriverId == null) {
      throw Exception('Not authenticated');
    }

    try {
      final response = await _supabase.rpc('get_transfer_target_registers');

      final List<CashRegisterData> results = [];
      for (var reg in response as List) {
        final data = CashRegisterData(
          id: reg['register_id'],
          driverId: reg['driver_id'],
          date: DateTime.parse(reg['register_date']),
          driverName: reg['driver_name'],
          driverRole: reg['driver_role'],
          isClosed: false,
          type: reg['driver_role'] == 'admin' ? 'admin' : 'driver',
        );
        results.add(data);
      }

      // Deduplicate by driver_id keeping only the most recent register for each user
      final seenDrivers = <String>{};
      final uniqueResults = results
          .where((reg) => seenDrivers.add(reg.driverId))
          .toList();

      return uniqueResults;
    } catch (e) {
      debugPrint('Error fetching open registers: $e');
      rethrow;
    }
  }

  Future<void> transferCash(
    String sourceRegisterId,
    String targetRegisterId,
    double amount,
    String sourceTitle,
    String targetTitle,
  ) async {
    await _checkConnectivity();
    try {
      await _supabase.rpc(
        'process_cash_transfer',
        params: {
          'arg_source_register_id': sourceRegisterId,
          'arg_target_register_id': targetRegisterId,
          'arg_amount': (amount * 100).roundToDouble() / 100,
          'arg_source_title': sourceTitle,
          'arg_target_title': targetTitle,
        },
      );
      await _invalidateRegisterCaches();
    } catch (e) {
      debugPrint('Error transferring cash: $e');
      rethrow;
    }
  }

  /// Returns ALL currently open registers in the system (Admins + Drivers).
  Future<List<CashRegisterData>?> getCachedSystemOpenRegisters() async {
    try {
      final raw = await _cache.getCache('system_open_registers');
      if (raw is! List) return null;
      final results = <CashRegisterData>[];
      for (final reg in raw) {
        if (reg is Map) {
          final data = CashRegisterData(
            id: reg['register_id']?.toString() ?? '',
            driverId: reg['driver_id']?.toString() ?? '',
            date:
                DateTime.tryParse(reg['register_date']?.toString() ?? '') ??
                DateTime.now(),
            driverName: reg['driver_name']?.toString(),
            driverRole: reg['driver_role']?.toString(),
            isClosed: false,
          );
          data.overrideExpectedBalance =
              (reg['expected_balance'] as num?)?.toDouble() ?? 0.0;
          results.add(data);
        }
      }
      return results;
    } catch (_) {
      return null;
    }
  }

  Future<List<CashRegisterData>> getSystemOpenRegisters() async {
    if (!await _connectivity.isConnected()) {
      final cached = await getCachedSystemOpenRegisters();
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune caisse ouverte en cache.');
    }
    try {
      // 1. Fetch all unclosed registers AND all admin registers
      // This ensures we capture permanent admin liquidity even if a specific register was closed
      // Use the O(1) view instead of N+1 joins
      final response = await _supabase
          .from('view_open_registers_balances')
          .select(
            'register_id, driver_id, register_date, driver_name, driver_role, expected_balance',
          )
          .order('register_date', ascending: false);

      final rawList = (response as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      await _cache.setCache('system_open_registers', rawList);

      final List<CashRegisterData> results = [];
      final Set<String> seenDrivers = {};

      for (var reg in rawList) {
        final String driverId = reg['driver_id'];

        // Deduplicate to avoid double-counting users with multiple registers
        if (seenDrivers.contains(driverId)) continue;
        seenDrivers.add(driverId);

        final data = CashRegisterData(
          id: reg['register_id'],
          driverId: reg['driver_id'],
          date: DateTime.parse(reg['register_date']),
          driverName: reg['driver_name'],
          driverRole: reg['driver_role'],
          isClosed: false,
        );
        data.overrideExpectedBalance = (reg['expected_balance'] as num)
            .toDouble();
        results.add(data);
      }
      return results;
    } catch (e) {
      debugPrint('Error fetching system-wide open registers: $e');
      final cached = await getCachedSystemOpenRegisters();
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// Returns transactions for any specific register ID.
  Future<List<CashTransaction>> getTransactionsForRegister(
    String registerId,
    String driverId,
  ) async {
    await _checkConnectivity();
    try {
      final response = await _supabase
          .from(tableTransactions)
          .select(_txSelectCols)
          .eq('register_id', registerId)
          .order('timestamp')
          .limit(200);

      return (response as List)
          .map((t) => CashTransaction.fromJson(t))
          .toList();
    } catch (e) {
      debugPrint('Error fetching transactions for register $registerId: $e');
      rethrow;
    }
  }
}
