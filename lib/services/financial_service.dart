import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/date_logic.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';

class ProfitLossReport {
  final RevenueData revenue;
  final CogsData cogs;
  final ExpensesData expenses;
  final SummaryData summary;
  final bool isFromCache;

  ProfitLossReport({
    required this.revenue,
    required this.cogs,
    required this.expenses,
    required this.summary,
    this.isFromCache = false,
  });

  factory ProfitLossReport.fromJson(
    Map<String, dynamic> json, {
    bool isFromCache = false,
  }) {
    return ProfitLossReport(
      revenue: RevenueData.fromJson(json['revenue']),
      cogs: CogsData.fromJson(json['cogs']),
      expenses: ExpensesData.fromJson(json['expenses']),
      summary: SummaryData.fromJson(json['summary']),
      isFromCache: isFromCache,
    );
  }
}

class RevenueData {
  final double grossSales;
  final double salesReturns;
  final double netSales;
  final double customerReturnFees;
  final double inventoryGains;
  final double otherIncome;
  final double totalRevenue;

  RevenueData({
    required this.grossSales,
    required this.salesReturns,
    required this.netSales,
    required this.customerReturnFees,
    required this.inventoryGains,
    required this.otherIncome,
    required this.totalRevenue,
  });

  factory RevenueData.fromJson(Map<String, dynamic> json) {
    return RevenueData(
      grossSales: (json['gross_sales'] ?? 0).toDouble(),
      salesReturns: (json['sales_returns'] ?? 0).toDouble(),
      netSales: (json['net_sales'] ?? 0).toDouble(),
      customerReturnFees: (json['customer_return_fees'] ?? 0).toDouble(),
      inventoryGains: (json['inventory_gains'] ?? 0).toDouble(),
      otherIncome: (json['other_income'] ?? 0).toDouble(),
      totalRevenue: (json['total_revenue'] ?? 0).toDouble(),
    );
  }
}

class CogsData {
  final double grossCogs;
  final double returnsCogs;
  final double cogsVariance;
  final double netCogs;

  CogsData({
    required this.grossCogs,
    required this.returnsCogs,
    this.cogsVariance = 0.0,
    required this.netCogs,
  });

  factory CogsData.fromJson(Map<String, dynamic> json) {
    return CogsData(
      grossCogs: (json['gross_cogs'] ?? 0).toDouble(),
      returnsCogs: (json['returns_cogs'] ?? 0).toDouble(),
      cogsVariance: (json['cogs_variance'] ?? 0).toDouble(),
      netCogs: (json['net_cogs'] ?? 0).toDouble(),
    );
  }
}

class ExpensesData {
  final double inventoryLosses;
  final double supplierReturnVariances;
  final double operatingExpenses;
  final double totalExpenses;

  ExpensesData({
    required this.inventoryLosses,
    required this.supplierReturnVariances,
    required this.operatingExpenses,
    required this.totalExpenses,
  });

  factory ExpensesData.fromJson(Map<String, dynamic> json) {
    return ExpensesData(
      inventoryLosses: (json['inventory_losses'] ?? 0).toDouble(),
      supplierReturnVariances: (json['supplier_return_variances'] ?? 0).toDouble(),
      operatingExpenses: (json['operating_expenses'] ?? 0).toDouble(),
      totalExpenses: (json['total_expenses'] ?? 0).toDouble(),
    );
  }
}

class SummaryData {
  final double grossProfit;
  final double netProfit;

  SummaryData({
    required this.grossProfit,
    required this.netProfit,
  });

  factory SummaryData.fromJson(Map<String, dynamic> json) {
    return SummaryData(
      grossProfit: (json['gross_profit'] ?? 0).toDouble(),
      netProfit: (json['net_profit'] ?? 0).toDouble(),
    );
  }
}

class FinancialService {
  static final FinancialService _instance = FinancialService._internal();
  factory FinancialService() => _instance;
  FinancialService._internal();

  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _cache = PersistentCacheService();

  String _pnlCacheKey(DateTime startDate, DateTime endDate) =>
      'pnl_report_${DateLogic.toDzSqlDate(startDate)}_${DateLogic.toDzSqlDate(endDate)}';

  Future<ProfitLossReport?> getCachedProfitAndLoss(
    DateTime startDate,
    DateTime endDate,
  ) async {
    try {
      final raw = await _cache.getCache(_pnlCacheKey(startDate, endDate));
      if (raw is Map) {
        return ProfitLossReport.fromJson(
          Map<String, dynamic>.from(raw),
          isFromCache: true,
        );
      }
    } catch (e) {
      debugPrint('Error reading cached P&L: $e');
    }
    return null;
  }

  Future<ProfitLossReport> getProfitAndLoss(
    DateTime startDate,
    DateTime endDate,
  ) async {
    final cached = await getCachedProfitAndLoss(startDate, endDate);
    if (!await _connectivity.isConnected()) {
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucun rapport P&L en cache.');
    }

    try {
      final response = await _supabase.rpc(
        'get_profit_and_loss',
        params: {
          'p_start_date': DateLogic.toDzSqlDate(startDate),
          'p_end_date': DateLogic.toDzSqlDate(endDate),
        },
      ).timeout(const Duration(seconds: 12));

      final map = Map<String, dynamic>.from(response as Map);
      await _cache.setCache(_pnlCacheKey(startDate, endDate), map);
      return ProfitLossReport.fromJson(map, isFromCache: false);
    } catch (e) {
      debugPrint('Error fetching P&L: $e');
      if (cached != null) return cached;
      rethrow;
    }
  }
}
