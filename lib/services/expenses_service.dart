import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';
import '../utils/date_logic.dart';

class ExpenseWorkspaceSummary {
  final double totalAmount;
  final int expenseCount;
  final double avgAmount;
  final int reversedCount;
  final double currentMonthTotal;
  final double prevMonthTotal;
  final double periodPrevTotal;
  final bool hasCustomPrev;
  final String topCategoryName;
  final double topCategoryAmount;
  final double topCategorySharePct;

  const ExpenseWorkspaceSummary({
    required this.totalAmount,
    required this.expenseCount,
    required this.avgAmount,
    required this.reversedCount,
    required this.currentMonthTotal,
    required this.prevMonthTotal,
    required this.periodPrevTotal,
    required this.hasCustomPrev,
    required this.topCategoryName,
    required this.topCategoryAmount,
    required this.topCategorySharePct,
  });

  static const empty = ExpenseWorkspaceSummary(
    totalAmount: 0,
    expenseCount: 0,
    avgAmount: 0,
    reversedCount: 0,
    currentMonthTotal: 0,
    prevMonthTotal: 0,
    periodPrevTotal: 0,
    hasCustomPrev: false,
    topCategoryName: 'Aucune',
    topCategoryAmount: 0,
    topCategorySharePct: 0,
  );

  factory ExpenseWorkspaceSummary.fromJson(Map<String, dynamic> json) {
    return ExpenseWorkspaceSummary(
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      expenseCount: (json['expense_count'] as num?)?.toInt() ?? 0,
      avgAmount: (json['avg_amount'] as num?)?.toDouble() ?? 0.0,
      reversedCount: (json['reversed_count'] as num?)?.toInt() ?? 0,
      currentMonthTotal:
          (json['current_month_total'] as num?)?.toDouble() ?? 0.0,
      prevMonthTotal: (json['prev_month_total'] as num?)?.toDouble() ?? 0.0,
      periodPrevTotal: (json['period_prev_total'] as num?)?.toDouble() ?? 0.0,
      hasCustomPrev: json['has_custom_prev'] == true,
      topCategoryName: json['top_category_name']?.toString() ?? 'Aucune',
      topCategoryAmount:
          (json['top_category_amount'] as num?)?.toDouble() ?? 0.0,
      topCategorySharePct:
          (json['top_category_share_pct'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class ExpenseCategoryBreakdown {
  final String? categoryId;
  final String categoryName;
  final int expenseCount;
  final double totalAmount;
  final double sharePct;

  const ExpenseCategoryBreakdown({
    this.categoryId,
    required this.categoryName,
    required this.expenseCount,
    required this.totalAmount,
    required this.sharePct,
  });

  factory ExpenseCategoryBreakdown.fromJson(Map<String, dynamic> json) {
    return ExpenseCategoryBreakdown(
      categoryId: json['category_id']?.toString(),
      categoryName: json['category_name']?.toString() ?? 'Divers',
      expenseCount: (json['expense_count'] as num?)?.toInt() ?? 0,
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      sharePct: (json['share_pct'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class ExpenseRegisterOption {
  final String id;
  final String type;
  final String? driverId;
  final String driverName;
  final String label;
  final String shortLabel;
  final double currentBalance;
  final bool isClosed;

  const ExpenseRegisterOption({
    required this.id,
    required this.type,
    this.driverId,
    required this.driverName,
    required this.label,
    required this.shortLabel,
    required this.currentBalance,
    required this.isClosed,
  });

  factory ExpenseRegisterOption.fromJson(Map<String, dynamic> json) {
    return ExpenseRegisterOption(
      id: json['id']?.toString() ?? '',
      type: json['type']?.toString() ?? 'driver',
      driverId: json['driver_id']?.toString(),
      driverName: json['driver_name']?.toString() ?? 'Système',
      label: json['label']?.toString() ??
          json['short_label']?.toString() ??
          'Caisse',
      shortLabel: json['short_label']?.toString() ?? 'Caisse',
      currentBalance: (json['current_balance'] as num?)?.toDouble() ?? 0.0,
      isClosed: json['is_closed'] == true,
    );
  }
}

class ExpenseCategoryOption {
  final String id;
  final String name;
  final bool isActive;

  const ExpenseCategoryOption({
    required this.id,
    required this.name,
    required this.isActive,
  });

  factory ExpenseCategoryOption.fromJson(Map<String, dynamic> json) {
    return ExpenseCategoryOption(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Divers',
      isActive: json['is_active'] != false,
    );
  }
}

class ExpenseWorkspaceItem {
  final String id;
  final String registerId;
  final String registerType;
  final bool registerClosed;
  final String registerLabel;
  final String? transactionId;
  final double amount;
  final DateTime timestamp;
  final String title;
  final String? expenseCategoryId;
  final String expenseCategoryName;
  final String? driverId;
  final String driverName;
  final String driverRole;
  final bool isReversed;
  final DateTime? reversedAt;
  final String? reversalTitle;

  const ExpenseWorkspaceItem({
    required this.id,
    required this.registerId,
    required this.registerType,
    required this.registerClosed,
    required this.registerLabel,
    this.transactionId,
    required this.amount,
    required this.timestamp,
    required this.title,
    this.expenseCategoryId,
    required this.expenseCategoryName,
    this.driverId,
    required this.driverName,
    required this.driverRole,
    required this.isReversed,
    this.reversedAt,
    this.reversalTitle,
  });

  String get docRef =>
      '#DEP-${id.replaceAll('-', '').toUpperCase().substring(0, id.replaceAll('-', '').length >= 8 ? 8 : id.replaceAll('-', '').length)}';

  /// Deduplicates titles stored as "Dépense - Salaires" when category is also "Salaires".
  String get cleanDisplayTitle {
    final raw = title.trim();
    final cat = expenseCategoryName.trim();
    if (raw.isEmpty) return cat.isNotEmpty ? cat : 'Dépense';
    if (raw.toLowerCase() == 'dépense - ${cat.toLowerCase()}' ||
        raw.toLowerCase() == cat.toLowerCase()) {
      return cat.isNotEmpty ? cat : raw;
    }
    return raw;
  }

  factory ExpenseWorkspaceItem.fromJson(Map<String, dynamic> json) {
    return ExpenseWorkspaceItem(
      id: json['id']?.toString() ?? '',
      registerId: json['register_id']?.toString() ?? '',
      registerType: json['register_type']?.toString() ?? 'driver',
      registerClosed: json['register_closed'] == true,
      registerLabel: json['register_label']?.toString() ?? 'Caisse',
      transactionId: json['transaction_id']?.toString(),
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
          DateTime.now(),
      title: json['title']?.toString() ?? '',
      expenseCategoryId: json['expense_category_id']?.toString(),
      expenseCategoryName: json['expense_category_name']?.toString() ?? 'Divers',
      driverId: json['driver_id']?.toString(),
      driverName: json['driver_name']?.toString() ?? 'Système',
      driverRole: json['driver_role']?.toString() ?? 'admin',
      isReversed: json['is_reversed'] == true,
      reversedAt: json['reversed_at'] != null
          ? DateTime.tryParse(json['reversed_at'].toString())
          : null,
      reversalTitle: json['reversal_title']?.toString(),
    );
  }
}

class ExpensesWorkspaceResult {
  final ExpenseWorkspaceSummary summary;
  final List<ExpenseCategoryBreakdown> categoryBreakdown;
  final List<ExpenseWorkspaceItem> items;
  final List<ExpenseRegisterOption> openRegisters;
  final List<ExpenseCategoryOption> categories;
  final int totalCount;
  final bool hasMore;
  final bool isFromCache;

  const ExpensesWorkspaceResult({
    required this.summary,
    required this.categoryBreakdown,
    required this.items,
    required this.openRegisters,
    required this.categories,
    required this.totalCount,
    required this.hasMore,
    required this.isFromCache,
  });
}

class ExpensesService {
  static final ExpensesService _instance = ExpensesService._internal();
  factory ExpensesService() => _instance;
  ExpensesService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final PersistentCacheService _cache = PersistentCacheService();

  static String _cacheKey(String period) => 'expenses_detail_ws_$period';

  Future<ExpensesWorkspaceResult?> getCachedExpensesWorkspace(
    String period,
  ) async {
    try {
      final raw = await _cache.getCache(_cacheKey(period));
      if (raw is! Map) return null;
      return _parseWorkspace(
        Map<String, dynamic>.from(raw),
        page: 1,
        pageSize: 30,
        isFromCache: true,
      );
    } catch (e) {
      debugPrint('Expenses cache read error: $e');
      return null;
    }
  }

  ExpensesWorkspaceResult _parseWorkspace(
    Map<String, dynamic> map, {
    required int page,
    required int pageSize,
    required bool isFromCache,
  }) {
    final summaryMap = map['summary'] is Map
        ? Map<String, dynamic>.from(map['summary'] as Map)
        : <String, dynamic>{};
    final breakdownList = ((map['category_breakdown'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ExpenseCategoryBreakdown.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final itemsList = ((map['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ExpenseWorkspaceItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final openRegs = ((map['open_registers'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ExpenseRegisterOption.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final cats = ((map['categories'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ExpenseCategoryOption.fromJson(Map<String, dynamic>.from(e)))
        .where((c) => c.isActive)
        .toList();
    final totalCount = (map['total_count'] as num?)?.toInt() ?? itemsList.length;

    return ExpensesWorkspaceResult(
      summary: ExpenseWorkspaceSummary.fromJson(summaryMap),
      categoryBreakdown: breakdownList,
      items: itemsList,
      openRegisters: openRegs,
      categories: cats,
      totalCount: totalCount,
      hasMore: (page * pageSize) < totalCount,
      isFromCache: isFromCache,
    );
  }

  Future<ExpensesWorkspaceResult> getExpensesWorkspace({
    required String period,
    DateTime? customStart,
    DateTime? customEnd,
    String? categoryId,
    String? registerId,
    String search = '',
    bool includeReversed = false,
    int page = 1,
    int pageSize = 30,
  }) async {
    final bool canUseCache =
        page == 1 &&
        period != 'custom' &&
        categoryId == null &&
        registerId == null &&
        search.trim().isEmpty &&
        !includeReversed;

    final cached = canUseCache ? await getCachedExpensesWorkspace(period) : null;
    if (!await _connectivity.isConnected()) {
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune dépense en cache.');
    }

    final range = DateLogic.getSqlDateRange(
      period,
      customStart: customStart,
      customEnd: customEnd,
    );
    try {
      final res = await _supabase
          .rpc(
            'get_expenses_workspace',
            params: {
              'p_start_date': range.startDate,
              'p_end_date': range.endDate,
              'p_category_id': categoryId,
              'p_register_id': registerId,
              'p_search': search.trim().isEmpty ? null : search.trim(),
              'p_include_reversed': includeReversed,
              'p_page': page,
              'p_page_size': pageSize,
            },
          )
          .timeout(const Duration(seconds: 12));

      if (res is! Map) {
        throw Exception('Réponse invalide de get_expenses_workspace.');
      }
      final payload = Map<String, dynamic>.from(res);
      if (canUseCache) {
        await _cache.setCache(_cacheKey(period), payload);
      }
      return _parseWorkspace(
        payload,
        page: page,
        pageSize: pageSize,
        isFromCache: false,
      );
    } catch (e) {
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<double> getTotalExpenses(DateTime? start, DateTime? end) async {
    final response = await _supabase.rpc(
      'get_total_expenses',
      params: {
        'start_date': start?.toUtc().toIso8601String(),
        'end_date': end?.toUtc().toIso8601String(),
      },
    );
    return (response as num?)?.toDouble() ?? 0.0;
  }

  Future<List<Map<String, dynamic>>> getExpenseDetails(
    DateTime? start,
    DateTime? end,
  ) async {
    var query = _supabase.from('view_expense_details').select('*');

    if (start != null) {
      query = query.gte('timestamp', start.toUtc().toIso8601String());
    }
    if (end != null) {
      query = query.lte('timestamp', end.toUtc().toIso8601String());
    }

    final response = await query.order('timestamp', ascending: false);
    return List<Map<String, dynamic>>.from(response);
  }

  Future<Map<String, dynamic>> logExpense(
    double amount,
    String title, {
    String? expenseCategoryId,
    String category = 'expense',
    String? registerId,
    DateTime? timestamp,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour enregistrer une dépense.');
    }
    final userId = _supabase.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Erreur d\'authentification. Veuillez vous reconnecter.');
    }

    final response = await _supabase.rpc(
      'log_expense',
      params: {
        'arg_driver_id': userId,
        'arg_amount': amount,
        'arg_title': title,
        'arg_expense_category_id': expenseCategoryId,
        'arg_category': category,
        'arg_register_id': registerId,
        'arg_timestamp': timestamp?.toUtc().toIso8601String(),
      },
    );

    return Map<String, dynamic>.from(response as Map);
  }

  Future<Map<String, dynamic>> reverseExpense({
    required String cashTxId,
    String? reason,
    String? targetRegisterId,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour contre-passer une dépense.');
    }

    final response = await _supabase.rpc(
      'cancel_expense_reversal_rpc',
      params: {
        'p_cash_tx_id': cashTxId,
        'p_reason': reason,
        'p_target_register_id': targetRegisterId,
      },
    );

    return Map<String, dynamic>.from(response as Map);
  }
}
