import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'driver_permission_service.dart';
import 'persistent_cache_service.dart';

class DriverMetricProgress {
  final double todayActual;
  final double todayTarget;
  final double monthActual;
  final double monthTarget;

  const DriverMetricProgress({
    required this.todayActual,
    required this.todayTarget,
    required this.monthActual,
    required this.monthTarget,
  });

  bool get hasMonthTarget => monthTarget > 0;
  bool get hasTodayTarget => todayTarget > 0;

  double get monthPercent =>
      monthTarget > 0 ? (monthActual / monthTarget) * 100.0 : 0.0;

  double get monthProgressClamped =>
      monthTarget > 0 ? (monthActual / monthTarget).clamp(0.0, 1.0) : 0.0;

  double get remainingToGoal =>
      monthTarget > monthActual ? (monthTarget - monthActual) : 0.0;

  double requiredDailyPace(int daysRemaining) {
    if (monthTarget <= 0 || daysRemaining <= 0) return 0.0;
    return remainingToGoal / daysRemaining;
  }

  factory DriverMetricProgress.fromJson(
    Map<String, dynamic>? json, {
    double pendingTodayDelta = 0.0,
    double pendingMonthDelta = 0.0,
  }) {
    final map = json ?? const <String, dynamic>{};
    return DriverMetricProgress(
      todayActual: ((map['today_actual'] as num?)?.toDouble() ?? 0.0) + pendingTodayDelta,
      todayTarget: (map['today_target'] as num?)?.toDouble() ?? 0.0,
      monthActual: ((map['month_actual'] as num?)?.toDouble() ?? 0.0) + pendingMonthDelta,
      monthTarget: (map['month_target'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class DriverActiveChallenge {
  final String metricType;
  final DateTime startDate;
  final DateTime endDate;
  final double targetValue;
  final double actualValue;
  final int durationDays;

  const DriverActiveChallenge({
    required this.metricType,
    required this.startDate,
    required this.endDate,
    required this.targetValue,
    required this.actualValue,
    required this.durationDays,
  });

  double get progressClamped =>
      targetValue > 0 ? (actualValue / targetValue).clamp(0.0, 1.0) : 0.0;

  double get percent =>
      targetValue > 0 ? (actualValue / targetValue) * 100.0 : 0.0;

  factory DriverActiveChallenge.fromJson(
    Map<String, dynamic> json, {
    double pendingRevenueDelta = 0.0,
    double pendingCollectionsDelta = 0.0,
  }) {
    final metric = json['metric_type']?.toString() ?? 'Revenue';
    final pendingExtra = metric == 'Collections' ? pendingCollectionsDelta : pendingRevenueDelta;
    return DriverActiveChallenge(
      metricType: metric,
      startDate: DateTime.tryParse(json['start_date']?.toString() ?? '') ?? DateTime.now(),
      endDate: DateTime.tryParse(json['end_date']?.toString() ?? '') ?? DateTime.now(),
      targetValue: (json['target_value'] as num?)?.toDouble() ?? 0.0,
      actualValue: ((json['actual_value'] as num?)?.toDouble() ?? 0.0) + pendingExtra,
      durationDays: (json['duration_days'] as num?)?.toInt() ?? 1,
    );
  }
}

class DriverMonthlyTargetRow {
  final int monthNum;
  final double revenueActual;
  final double revenueTarget;
  final double collectionsActual;
  final double collectionsTarget;

  const DriverMonthlyTargetRow({
    required this.monthNum,
    required this.revenueActual,
    required this.revenueTarget,
    required this.collectionsActual,
    required this.collectionsTarget,
  });

  factory DriverMonthlyTargetRow.fromJson(
    Map<String, dynamic> json, {
    int? currentMonthNum,
    double pendingRevenue = 0.0,
    double pendingCollections = 0.0,
  }) {
    final m = (json['month_num'] as num?)?.toInt() ?? 1;
    final isCurrentMonth = currentMonthNum != null && m == currentMonthNum;
    return DriverMonthlyTargetRow(
      monthNum: m,
      revenueActual: ((json['revenue_actual'] as num?)?.toDouble() ?? 0.0) +
          (isCurrentMonth ? pendingRevenue : 0.0),
      revenueTarget: (json['revenue_target'] as num?)?.toDouble() ?? 0.0,
      collectionsActual: ((json['collections_actual'] as num?)?.toDouble() ?? 0.0) +
          (isCurrentMonth ? pendingCollections : 0.0),
      collectionsTarget: (json['collections_target'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class DriverKpiProgress {
  final String driverId;
  final DateTime asOfDate;
  final int year;
  final bool hasAnyTarget;
  final bool hasActiveMonthTarget;
  final int daysInMonth;
  final int daysElapsed;
  final int daysRemaining;
  final DriverMetricProgress revenue;
  final DriverMetricProgress collections;
  final DriverActiveChallenge? activeException;
  final List<DriverMonthlyTargetRow> monthlyBreakdown;
  final bool isFromCache;
  final int pendingSyncCount;
  final double pendingRevenue;
  final double pendingCollections;

  const DriverKpiProgress({
    required this.driverId,
    required this.asOfDate,
    required this.year,
    required this.hasAnyTarget,
    required this.hasActiveMonthTarget,
    required this.daysInMonth,
    required this.daysElapsed,
    required this.daysRemaining,
    required this.revenue,
    required this.collections,
    required this.activeException,
    required this.monthlyBreakdown,
    this.isFromCache = false,
    this.pendingSyncCount = 0,
    this.pendingRevenue = 0.0,
    this.pendingCollections = 0.0,
  });

  bool get hasPendingSync => pendingSyncCount > 0;
}

class _PendingQueueDeltas {
  final int count;
  final double todayRevenue;
  final double todayCollections;
  final double monthRevenue;
  final double monthCollections;

  const _PendingQueueDeltas({
    this.count = 0,
    this.todayRevenue = 0.0,
    this.todayCollections = 0.0,
    this.monthRevenue = 0.0,
    this.monthCollections = 0.0,
  });
}

class KpiTargetService {
  static final KpiTargetService _instance = KpiTargetService._internal();
  factory KpiTargetService() => _instance;
  KpiTargetService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final DatabaseService _db = DatabaseService();
  final PersistentCacheService _cache = PersistentCacheService();

  static String _cacheKey(String driverId) => 'driver_kpi_progress_$driverId';

  Future<Map<String, dynamic>?> getDashboardWorkspace({String? asOfDate}) async {
    final user = _supabase.auth.currentUser;
    if (user == null) return null;
    final nowLocal = DateTime.now();
    final todayStr = asOfDate ??
        '${nowLocal.year}-${nowLocal.month.toString().padLeft(2, '0')}-${nowLocal.day.toString().padLeft(2, '0')}';

    final cacheKey = 'driver_dashboard_workspace_${user.id}';
    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final raw = await _supabase.rpc(
          'get_driver_dashboard_workspace',
          params: {'p_as_of_date': todayStr},
        );
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          await DriverPermissionService().refreshPermissions();
          _maskHiddenCashRegister(map);
          await _cache.setCache(cacheKey, map);
          return map;
        }
      } catch (e) {
        debugPrint('KpiTargetService.getDashboardWorkspace warning: $e');
      }
    }

    final cached = await _cache.getCache(cacheKey);
    if (cached is Map) {
      final map = Map<String, dynamic>.from(cached);
      _maskHiddenCashRegister(map);
      return map;
    }
    return null;
  }

  Future<Map<String, dynamic>?> getCachedDashboardWorkspace(String userId) async {
    final cached = await _cache.getCache('driver_dashboard_workspace_$userId');
    if (cached is Map) {
      final map = Map<String, dynamic>.from(cached);
      _maskHiddenCashRegister(map);
      return map;
    }
    return null;
  }

  void _maskHiddenCashRegister(Map<String, dynamic> workspace) {
    final cr = workspace['cash_register'];
    if (cr is! Map) return;
    final permAllowed = DriverPermissionService().canViewCashBalance;
    if (!permAllowed || cr['balance_hidden'] == true) {
      final updated = Map<String, dynamic>.from(cr);
      updated['balance_hidden'] = true;
      updated['opening_balance'] = 0.0;
      updated['current_balance'] = 0.0;
      updated['actual_closing_balance'] = null;
      workspace['cash_register'] = updated;
    }
  }

  Future<DriverKpiProgress> parseProgressWithPending(
    Map<String, dynamic> payload, {
    String? driverId,
    bool fromCache = false,
  }) async {
    final uid = driverId ?? payload['driver_id']?.toString() ?? _supabase.auth.currentUser?.id ?? '';
    final nowLocal = DateTime.now();
    final pending = uid.isNotEmpty
        ? await _computePendingQueueDeltas(uid, nowLocal)
        : const _PendingQueueDeltas();
    return _parseProgress(payload, pending, fromCache: fromCache);
  }

  Future<DriverKpiProgress?> getDriverProgress({String? driverId}) async {
    final user = _supabase.auth.currentUser;
    final targetDriverId = driverId ?? user?.id;
    if (targetDriverId == null) return null;

    Map<String, dynamic>? payload;
    bool fromCache = false;

    final nowLocal = DateTime.now();
    final todayStr =
        '${nowLocal.year}-${nowLocal.month.toString().padLeft(2, '0')}-${nowLocal.day.toString().padLeft(2, '0')}';

    final connected = await _connectivity.isConnected();
    if (connected) {
      try {
        final raw = await _supabase.rpc(
          'get_driver_kpi_progress',
          params: {
            'p_driver_id': targetDriverId,
            'p_as_of_date': todayStr,
          },
        );
        if (raw is Map) {
          payload = Map<String, dynamic>.from(raw);
          await _cache.setCache(_cacheKey(targetDriverId), payload);
        }
      } catch (e) {
        debugPrint('KpiTargetService.getDriverProgress RPC warning: $e');
      }
    }

    if (payload == null) {
      final cached = await _cache.getCache(_cacheKey(targetDriverId));
      if (cached is Map) {
        payload = Map<String, dynamic>.from(cached);
        fromCache = true;
      }
    }

    if (payload == null) return null;

    final pending = await _computePendingQueueDeltas(targetDriverId, nowLocal);
    return _parseProgress(payload, pending, fromCache: fromCache);
  }

  Future<_PendingQueueDeltas> _computePendingQueueDeltas(
    String driverId,
    DateTime nowLocal,
  ) async {
    try {
      final rows = await _db.query(
        DbConstants.syncQueue,
        where: 'status = ?',
        whereArgs: ['PENDING'],
      );
      if (rows.isEmpty) return const _PendingQueueDeltas();

      int count = 0;
      double todayRev = 0.0;
      double todayCol = 0.0;
      double monthRev = 0.0;
      double monthCol = 0.0;

      final todayDate = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);

      for (final row in rows) {
        final tableName = row['table_name']?.toString() ?? '';
        final rawData = row['data']?.toString();
        if (rawData == null || rawData.isEmpty) continue;

        Map<String, dynamic> data;
        try {
          data = Map<String, dynamic>.from(json.decode(rawData) as Map);
        } catch (_) {
          continue;
        }

        if (tableName == 'transactions' && (row['action']?.toString() ?? 'INSERT') == 'INSERT') {
          final rowDriver = data['driver_id']?.toString() ?? data['created_by']?.toString();
          if (rowDriver != null && rowDriver != driverId) continue;

          final cat = data['category']?.toString() ?? '';
          if (cat != 'sale' && cat != 'sale_return' && cat != 'customer_payment') continue;

          final totalAmount = (data['total_amount'] as num?)?.toDouble() ?? 0.0;
          final amountPaid = (data['amount_paid'] as num?)?.toDouble() ?? 0.0;

          final createdStr = data['created_at']?.toString() ?? row['created_at']?.toString();
          final parsed = createdStr != null ? DateTime.tryParse(createdStr)?.toLocal() : nowLocal;
          final txDate = parsed ?? nowLocal;
          if (txDate.year != nowLocal.year || txDate.month != nowLocal.month) continue;

          final isToday = DateTime(txDate.year, txDate.month, txDate.day) == todayDate;
          double revDelta = 0.0;
          double colDelta = 0.0;

          if (cat == 'sale') {
            revDelta = totalAmount;
            colDelta = amountPaid;
          } else if (cat == 'sale_return') {
            revDelta = -totalAmount;
            colDelta = -amountPaid;
          } else if (cat == 'customer_payment') {
            colDelta = totalAmount;
          }

          count++;
          monthRev += revDelta;
          monthCol += colDelta;
          if (isToday) {
            todayRev += revDelta;
            todayCol += colDelta;
          }
        } else if (tableName == 'rpc:confirm_order_delivery') {
          final rowDriver = data['p_driver_id']?.toString();
          if (rowDriver != null && rowDriver != driverId) continue;

          final totalAmount = (data['p_total_amount'] as num?)?.toDouble() ?? 0.0;
          final discount = (data['p_discount'] as num?)?.toDouble() ?? 0.0;
          final netTotal = (totalAmount - discount).clamp(0.0, totalAmount);
          final paidAmount = (data['p_paid_amount'] as num?)?.toDouble() ?? 0.0;

          count++;
          todayRev += netTotal;
          monthRev += netTotal;
          todayCol += paidAmount;
          monthCol += paidAmount;
        } else if (tableName == 'rpc:process_sale_transaction') {
          final rowDriver = data['_driver_id']?.toString();
          if (rowDriver != null && rowDriver != driverId) continue;

          final rawItems = data['p_items'];
          double subtotal = 0.0;
          if (rawItems is List) {
            for (final it in rawItems) {
              if (it is Map) {
                subtotal += (it['total_price'] as num?)?.toDouble() ?? 0.0;
              }
            }
          }
          final discount = (data['p_discount'] as num?)?.toDouble() ?? 0.0;
          final netTotal = (subtotal - discount).clamp(0.0, subtotal);
          final paidAmount = (data['p_amount_paid'] as num?)?.toDouble() ?? 0.0;

          final createdStr = data['_created_at']?.toString() ?? row['created_at']?.toString();
          final parsed = createdStr != null ? DateTime.tryParse(createdStr)?.toLocal() : nowLocal;
          final txDate = parsed ?? nowLocal;
          if (txDate.year != nowLocal.year || txDate.month != nowLocal.month) continue;

          final isToday = DateTime(txDate.year, txDate.month, txDate.day) == todayDate;
          count++;
          monthRev += netTotal;
          monthCol += paidAmount;
          if (isToday) {
            todayRev += netTotal;
            todayCol += paidAmount;
          }
        }
      }

      return _PendingQueueDeltas(
        count: count,
        todayRevenue: todayRev,
        todayCollections: todayCol,
        monthRevenue: monthRev,
        monthCollections: monthCol,
      );
    } catch (e) {
      debugPrint('KpiTargetService._computePendingQueueDeltas warning: $e');
      return const _PendingQueueDeltas();
    }
  }

  DriverKpiProgress _parseProgress(
    Map<String, dynamic> json,
    _PendingQueueDeltas pending, {
    required bool fromCache,
  }) {
    final asOf = DateTime.tryParse(json['as_of_date']?.toString() ?? '') ?? DateTime.now();
    final rawEx = json['active_exception'];
    final activeException = rawEx is Map
        ? DriverActiveChallenge.fromJson(
            Map<String, dynamic>.from(rawEx),
            pendingRevenueDelta: pending.monthRevenue,
            pendingCollectionsDelta: pending.monthCollections,
          )
        : null;

    final rawList = (json['monthly_breakdown'] as List<dynamic>?) ?? const [];
    final breakdown = rawList
        .whereType<Map>()
        .map(
          (e) => DriverMonthlyTargetRow.fromJson(
            Map<String, dynamic>.from(e),
            currentMonthNum: asOf.month,
            pendingRevenue: pending.monthRevenue,
            pendingCollections: pending.monthCollections,
          ),
        )
        .toList();

    return DriverKpiProgress(
      driverId: json['driver_id']?.toString() ?? '',
      asOfDate: asOf,
      year: (json['year'] as num?)?.toInt() ?? asOf.year,
      hasAnyTarget: json['has_any_target'] == true,
      hasActiveMonthTarget: json['has_active_month_target'] == true,
      daysInMonth: (json['days_in_month'] as num?)?.toInt() ?? 30,
      daysElapsed: (json['days_elapsed'] as num?)?.toInt() ?? asOf.day,
      daysRemaining: (json['days_remaining'] as num?)?.toInt() ?? 1,
      revenue: DriverMetricProgress.fromJson(
        json['revenue'] is Map ? Map<String, dynamic>.from(json['revenue'] as Map) : null,
        pendingTodayDelta: pending.todayRevenue,
        pendingMonthDelta: pending.monthRevenue,
      ),
      collections: DriverMetricProgress.fromJson(
        json['collections'] is Map ? Map<String, dynamic>.from(json['collections'] as Map) : null,
        pendingTodayDelta: pending.todayCollections,
        pendingMonthDelta: pending.monthCollections,
      ),
      activeException: activeException,
      monthlyBreakdown: breakdown,
      isFromCache: fromCache,
      pendingSyncCount: pending.count,
      pendingRevenue: pending.monthRevenue,
      pendingCollections: pending.monthCollections,
    );
  }

  RealtimeChannel subscribeToDriverTargets(String driverId, VoidCallback onChanged) {
    final channel = _supabase.channel('driver_kpi_$driverId');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'kpi_targets',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'driver_id',
            value: driverId,
          ),
          callback: (_) => onChanged(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'transactions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'driver_id',
            value: driverId,
          ),
          callback: (_) => onChanged(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'transactions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'created_by',
            value: driverId,
          ),
          callback: (_) => onChanged(),
        )
        .subscribe();
    return channel;
  }
}
