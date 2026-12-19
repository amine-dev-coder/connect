import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';
import '../utils/date_logic.dart';

class DriverSalesOverview {
  final String driverId;
  final String driverName;
  final double dailySalesVolume;
  final double dailyNetSalesVolume;
  final double lifetimeSalesVolume;
  final double lifetimeNetSalesVolume;

  DriverSalesOverview({
    required this.driverId,
    required this.driverName,
    required this.dailySalesVolume,
    required this.dailyNetSalesVolume,
    required this.lifetimeSalesVolume,
    required this.lifetimeNetSalesVolume,
  });

  factory DriverSalesOverview.fromJson(Map<String, dynamic> json) {
    return DriverSalesOverview(
      driverId: json['driver_id'],
      driverName: json['driver_name'] ?? 'Unknown',
      dailySalesVolume: (json['daily_sales_volume'] as num?)?.toDouble() ?? 0.0,
      dailyNetSalesVolume: (json['daily_net_sales_volume'] as num?)?.toDouble() ?? 0.0,
      lifetimeSalesVolume: (json['lifetime_sales_volume'] as num?)?.toDouble() ?? 0.0,
      lifetimeNetSalesVolume: (json['lifetime_net_sales_volume'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class DriverDetailedStats {
  final double totalSalesValue;
  final int orderCount;
  final double averageOrderValue;

  DriverDetailedStats({
    required this.totalSalesValue,
    required this.orderCount,
    required this.averageOrderValue,
  });

  factory DriverDetailedStats.fromJson(Map<String, dynamic> json) {
    return DriverDetailedStats(
      totalSalesValue: (json['total_sales_value'] as num).toDouble(),
      orderCount: (json['order_count'] as num).toInt(),
      averageOrderValue: (json['average_order_value'] as num).toDouble(),
    );
  }
}

Map<String, dynamic> _parseAnalyticsJson(dynamic response) {
  return Map<String, dynamic>.from(response);
}

class SalesDetailSummary {
  final double grossSales;
  final double discounts;
  final double returns;
  final double netSales;
  final double collected;
  final double credit;
  final double fifoCogs;
  final double grossMargin;
  final int salesCount;
  final int returnsCount;
  final int cancelledCount;

  const SalesDetailSummary({
    required this.grossSales,
    required this.discounts,
    required this.returns,
    required this.netSales,
    required this.collected,
    required this.credit,
    required this.fifoCogs,
    required this.grossMargin,
    required this.salesCount,
    required this.returnsCount,
    required this.cancelledCount,
  });

  static const empty = SalesDetailSummary(
    grossSales: 0,
    discounts: 0,
    returns: 0,
    netSales: 0,
    collected: 0,
    credit: 0,
    fifoCogs: 0,
    grossMargin: 0,
    salesCount: 0,
    returnsCount: 0,
    cancelledCount: 0,
  );

  factory SalesDetailSummary.fromJson(Map<String, dynamic> json) {
    return SalesDetailSummary(
      grossSales: (json['gross_sales'] as num?)?.toDouble() ?? 0.0,
      discounts: (json['discounts'] as num?)?.toDouble() ?? 0.0,
      returns: (json['returns'] as num?)?.toDouble() ?? 0.0,
      netSales: (json['net_sales'] as num?)?.toDouble() ?? 0.0,
      collected: (json['collected'] as num?)?.toDouble() ?? 0.0,
      credit: (json['credit'] as num?)?.toDouble() ?? 0.0,
      fifoCogs: (json['fifo_cogs'] as num?)?.toDouble() ?? 0.0,
      grossMargin: (json['gross_margin'] as num?)?.toDouble() ?? 0.0,
      salesCount: (json['sales_count'] as num?)?.toInt() ?? 0,
      returnsCount: (json['returns_count'] as num?)?.toInt() ?? 0,
      cancelledCount: (json['cancelled_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class SalesDetailItem {
  final String id;
  final String docRef;
  final String category;
  final String? source;
  final String? partyId;
  final String partyName;
  final String partyPhone;
  final String? createdByName;
  final String? driverName;
  final double totalAmount;
  final double discount;
  final double grossAmount;
  final double amountPaid;
  final double remainingAmount;
  final String paymentMethod;
  final String? notes;
  final bool isCancelled;
  final String? cancellationReason;
  final double fifoCogs;
  final double margin;
  final int itemsCount;
  final DateTime createdAt;

  const SalesDetailItem({
    required this.id,
    required this.docRef,
    required this.category,
    this.source,
    this.partyId,
    required this.partyName,
    required this.partyPhone,
    this.createdByName,
    this.driverName,
    required this.totalAmount,
    required this.discount,
    required this.grossAmount,
    required this.amountPaid,
    required this.remainingAmount,
    required this.paymentMethod,
    this.notes,
    required this.isCancelled,
    this.cancellationReason,
    required this.fifoCogs,
    required this.margin,
    required this.itemsCount,
    required this.createdAt,
  });

  bool get isReturn => category == 'sale_return';

  double get signedNetAmount => isReturn ? -totalAmount : totalAmount;

  factory SalesDetailItem.fromJson(Map<String, dynamic> json) {
    return SalesDetailItem(
      id: json['id']?.toString() ?? '',
      docRef: json['doc_ref']?.toString() ?? '',
      category: json['category']?.toString() ?? 'sale',
      source: json['source']?.toString(),
      partyId: json['party_id']?.toString(),
      partyName: json['party_name']?.toString() ?? 'Client Comptoir',
      partyPhone: json['party_phone']?.toString() ?? '',
      createdByName: json['created_by_name']?.toString(),
      driverName: json['driver_name']?.toString(),
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      discount: (json['discount'] as num?)?.toDouble() ?? 0.0,
      grossAmount: (json['gross_amount'] as num?)?.toDouble() ?? 0.0,
      amountPaid: (json['amount_paid'] as num?)?.toDouble() ?? 0.0,
      remainingAmount: (json['remaining_amount'] as num?)?.toDouble() ?? 0.0,
      paymentMethod: json['payment_method']?.toString() ?? 'cash',
      notes: json['notes']?.toString(),
      isCancelled: json['is_cancelled'] == true,
      cancellationReason: json['cancellation_reason']?.toString(),
      fifoCogs: (json['fifo_cogs'] as num?)?.toDouble() ?? 0.0,
      margin: (json['margin'] as num?)?.toDouble() ?? 0.0,
      itemsCount: (json['items_count'] as num?)?.toInt() ?? 0,
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
              DateTime.now(),
    );
  }
}

class SalesDetailWorkspaceResult {
  final SalesDetailSummary summary;
  final List<SalesDetailItem> items;
  final int totalCount;
  final bool hasMore;
  final bool isFromCache;

  const SalesDetailWorkspaceResult({
    required this.summary,
    required this.items,
    required this.totalCount,
    required this.hasMore,
    required this.isFromCache,
  });
}

class SalesService {
  static final SalesService _instance = SalesService._internal();
  factory SalesService() => _instance;
  SalesService._internal();

  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _cache = PersistentCacheService();

  static String _detailCacheKey(String period) => 'sales_detail_ws_$period';

  Future<void> _checkConnectivity() async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Internet connection required for reporting.');
    }
  }

  Future<SalesDetailWorkspaceResult?> getCachedSalesDetailWorkspace(
    String period,
  ) async {
    try {
      final raw = await _cache.getCache(_detailCacheKey(period));
      if (raw is! Map) return null;
      return _parseSalesDetailWorkspace(
        Map<String, dynamic>.from(raw),
        isFromCache: true,
      );
    } catch (e) {
      debugPrint('SalesDetail cache read failed: $e');
      return null;
    }
  }

  SalesDetailWorkspaceResult _parseSalesDetailWorkspace(
    Map<String, dynamic> map, {
    required bool isFromCache,
  }) {
    final summaryMap = map['summary'] is Map
        ? Map<String, dynamic>.from(map['summary'] as Map)
        : <String, dynamic>{};
    final itemsList = ((map['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => SalesDetailItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    return SalesDetailWorkspaceResult(
      summary: SalesDetailSummary.fromJson(summaryMap),
      items: itemsList,
      totalCount: (map['total_count'] as num?)?.toInt() ?? itemsList.length,
      hasMore: map['has_more'] == true,
      isFromCache: isFromCache,
    );
  }

  Future<SalesDetailWorkspaceResult> getSalesDetailWorkspace({
    required String period,
    DateTime? customStart,
    DateTime? customEnd,
    String category = 'all',
    String search = '',
    bool includeCancelled = false,
    int page = 1,
    int pageSize = 30,
  }) async {
    final bool canUseCache =
        page == 1 &&
        period != 'custom' &&
        category == 'all' &&
        search.trim().isEmpty &&
        !includeCancelled;
    final cached = canUseCache ? await getCachedSalesDetailWorkspace(period) : null;

    if (!await _connectivity.isConnected()) {
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune donnée de ventes en cache.');
    }

    final range = DateLogic.getSqlDateRange(
      period,
      customStart: customStart,
      customEnd: customEnd,
    );
    try {
      final res = await _supabase
          .rpc(
            'get_sales_detail_workspace',
            params: {
              'p_start_date': range.startDate,
              'p_end_date': range.endDate,
              'p_category': category,
              'p_search': search.trim().isEmpty ? null : search.trim(),
              'p_include_cancelled': includeCancelled,
              'p_page': page,
              'p_page_size': pageSize,
            },
          )
          .timeout(const Duration(seconds: 12));

      if (res is! Map) {
        throw Exception('Réponse invalide de get_sales_detail_workspace.');
      }
      final payload = Map<String, dynamic>.from(res);
      if (canUseCache) {
        await _cache.setCache(_detailCacheKey(period), payload);
      }
      return _parseSalesDetailWorkspace(payload, isFromCache: false);
    } catch (e) {
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// Fetches an overview of all drivers and their daily sales volume.
  Future<List<DriverSalesOverview>> getDriversOverview() async {
    await _checkConnectivity();
    
    // Get local today date string (YYYY-MM-DD)
    final localNow = DateTime.now();
    final localToday = "${localNow.year}-${localNow.month.toString().padLeft(2, '0')}-${localNow.day.toString().padLeft(2, '0')}";

    try {
      final response = await _supabase.rpc(
        'get_drivers_sales_overview',
        params: {'p_local_today': localToday},
      );

      final List<dynamic> data = response as List<dynamic>;
      return data.map((json) => DriverSalesOverview.fromJson(json)).toList();
    } catch (e) {
      debugPrint('Error fetching drivers sales overview: $e');
      rethrow;
    }
  }

  /// Fetches detailed stats for a specific driver for a given timeframe ('daily', 'weekly', 'monthly').
  Future<DriverDetailedStats> getDriverDetailedStats(String driverId, String timeframe) async {
    await _checkConnectivity();
    
    // Send current ISO string so DB can anchor the calculations
    final localNowIso = DateTime.now().toIso8601String();

    try {
      final response = await _supabase.rpc(
        'get_driver_timeframe_stats',
        params: {
          'p_driver_id': driverId,
          'p_timeframe': timeframe,
          'p_local_now': localNowIso,
        },
      );

      return DriverDetailedStats.fromJson(response[0]);
    } catch (e) {
      debugPrint('Error fetching driver detailed stats: $e');
      rethrow;
    }
  }

  /// Fetches global sales analytics matching the Desktop ERP using get_sales_analytics RPC.
  Future<Map<String, dynamic>> getSalesAnalytics({DateTime? startDate, DateTime? endDate}) async {
    await _checkConnectivity();
    
    try {
      final response = await _supabase.rpc(
        'get_sales_analytics',
        params: {
          if (startDate != null) 'p_start_date': startDate.toLocal().toIso8601String().split('T')[0],
          if (endDate != null) 'p_end_date': endDate.toLocal().toIso8601String().split('T')[0],
        },
      );
      return await compute(_parseAnalyticsJson, response);
    } catch (e) {
      debugPrint('Error fetching sales analytics: $e');
      rethrow;
    }
  }

  /// Fetches global purchases analytics matching the Desktop ERP using get_purchases_analytics RPC.
  Future<Map<String, dynamic>> getPurchasesAnalytics({DateTime? startDate, DateTime? endDate}) async {
    await _checkConnectivity();
    
    try {
      final response = await _supabase.rpc(
        'get_purchases_analytics',
        params: {
          if (startDate != null) 'p_start_date': startDate.toLocal().toIso8601String().split('T')[0],
          if (endDate != null) 'p_end_date': endDate.toLocal().toIso8601String().split('T')[0],
        },
      );
      return await compute(_parseAnalyticsJson, response);
    } catch (e) {
      debugPrint('Error fetching purchases analytics: $e');
      rethrow;
    }
  }
}
