import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'cash_register_service.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';

class AdminSalesSummary {
  final double brut;
  final double net;
  final double margeBrute;
  final double encaisse;
  final double credit;
  final double remises;
  final double retours;
  final int nbFactures;
  final double panierMoyen;

  const AdminSalesSummary({
    this.brut = 0,
    this.net = 0,
    this.margeBrute = 0,
    this.encaisse = 0,
    this.credit = 0,
    this.remises = 0,
    this.retours = 0,
    this.nbFactures = 0,
    this.panierMoyen = 0,
  });

  factory AdminSalesSummary.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AdminSalesSummary();
    return AdminSalesSummary(
      brut: (json['brut'] as num?)?.toDouble() ?? 0.0,
      net: (json['net'] as num?)?.toDouble() ?? 0.0,
      margeBrute: (json['marge_brute'] as num?)?.toDouble() ?? 0.0,
      encaisse: (json['encaisse'] as num?)?.toDouble() ?? 0.0,
      credit: (json['credit'] as num?)?.toDouble() ?? 0.0,
      remises: (json['remises'] as num?)?.toDouble() ?? 0.0,
      retours: (json['retours'] as num?)?.toDouble() ?? 0.0,
      nbFactures: (json['nb_factures'] as num?)?.toInt() ?? 0,
      panierMoyen: (json['panier_moyen'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AdminPurchasesSummary {
  final double brut;
  final double net;
  final double paye;
  final double resteAPayer;
  final double remises;
  final double retours;
  final int nbFactures;
  final double panierMoyen;

  const AdminPurchasesSummary({
    this.brut = 0,
    this.net = 0,
    this.paye = 0,
    this.resteAPayer = 0,
    this.remises = 0,
    this.retours = 0,
    this.nbFactures = 0,
    this.panierMoyen = 0,
  });

  factory AdminPurchasesSummary.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AdminPurchasesSummary();
    return AdminPurchasesSummary(
      brut: (json['brut'] as num?)?.toDouble() ?? 0.0,
      net: (json['net'] as num?)?.toDouble() ?? 0.0,
      paye: (json['paye'] as num?)?.toDouble() ?? 0.0,
      resteAPayer: (json['reste_a_payer'] as num?)?.toDouble() ?? 0.0,
      remises: (json['remises'] as num?)?.toDouble() ?? 0.0,
      retours: (json['retours'] as num?)?.toDouble() ?? 0.0,
      nbFactures: (json['nb_factures'] as num?)?.toInt() ?? 0,
      panierMoyen: (json['panier_moyen'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AdminPreviousPeriodSummary {
  final double revenue;
  final double grossMargin;
  final double netProfit;
  final double purchases;
  final double expenses;

  const AdminPreviousPeriodSummary({
    this.revenue = 0,
    this.grossMargin = 0,
    this.netProfit = 0,
    this.purchases = 0,
    this.expenses = 0,
  });

  factory AdminPreviousPeriodSummary.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AdminPreviousPeriodSummary();
    return AdminPreviousPeriodSummary(
      revenue: (json['revenue'] as num?)?.toDouble() ?? 0.0,
      grossMargin: (json['gross_margin'] as num?)?.toDouble() ?? 0.0,
      netProfit: (json['net_profit'] as num?)?.toDouble() ?? 0.0,
      purchases: (json['purchases'] as num?)?.toDouble() ?? 0.0,
      expenses: (json['expenses'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AdminOperationalAlerts {
  final int openDriverRegisters;
  final int dueCollectionReminders;
  final int lowStockProducts;
  final int outOfStockProducts;
  final int deficitProductsCount;
  final int deficitUncostedCount;

  const AdminOperationalAlerts({
    this.openDriverRegisters = 0,
    this.dueCollectionReminders = 0,
    this.lowStockProducts = 0,
    this.outOfStockProducts = 0,
    this.deficitProductsCount = 0,
    this.deficitUncostedCount = 0,
  });

  factory AdminOperationalAlerts.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AdminOperationalAlerts();
    return AdminOperationalAlerts(
      openDriverRegisters:
          (json['open_driver_registers'] as num?)?.toInt() ?? 0,
      dueCollectionReminders:
          (json['due_collection_reminders'] as num?)?.toInt() ?? 0,
      lowStockProducts: (json['low_stock_products'] as num?)?.toInt() ?? 0,
      outOfStockProducts:
          (json['out_of_stock_products'] as num?)?.toInt() ?? 0,
      deficitProductsCount:
          (json['deficit_products_count'] as num?)?.toInt() ?? 0,
      deficitUncostedCount:
          (json['deficit_uncosted_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class AdminDashboardWorkspace {
  final AdminSalesSummary sales;
  final AdminPurchasesSummary purchases;
  final double stockValue;
  final double customerDebts;
  final double supplierDebts;
  final double expenses;
  final double liquidity;
  final double adminRegisterBalance;
  final bool hasAdminRegister;
  final double netProfit;
  final double fifoNetProfit;
  final AdminPreviousPeriodSummary previousPeriod;
  final AdminOperationalAlerts alerts;
  final bool isFromCache;
  final DateTime? fetchedAt;

  const AdminDashboardWorkspace({
    this.sales = const AdminSalesSummary(),
    this.purchases = const AdminPurchasesSummary(),
    this.stockValue = 0,
    this.customerDebts = 0,
    this.supplierDebts = 0,
    this.expenses = 0,
    this.liquidity = 0,
    this.adminRegisterBalance = 0,
    this.hasAdminRegister = true,
    this.netProfit = 0,
    this.fifoNetProfit = 0,
    this.previousPeriod = const AdminPreviousPeriodSummary(),
    this.alerts = const AdminOperationalAlerts(),
    this.isFromCache = false,
    this.fetchedAt,
  });

  double get driversCashBalance =>
      (liquidity - adminRegisterBalance) > 0
          ? (liquidity - adminRegisterBalance)
          : 0.0;

  factory AdminDashboardWorkspace.fromJson(
    Map<String, dynamic> json, {
    double adminRegisterBalance = 0.0,
    bool hasAdminRegister = true,
    bool isFromCache = false,
    DateTime? fetchedAt,
  }) {
    return AdminDashboardWorkspace(
      sales: AdminSalesSummary.fromJson(
        json['sales'] is Map<String, dynamic>
            ? json['sales'] as Map<String, dynamic>
            : (json['sales'] is Map
                ? Map<String, dynamic>.from(json['sales'] as Map)
                : null),
      ),
      purchases: AdminPurchasesSummary.fromJson(
        json['purchases'] is Map<String, dynamic>
            ? json['purchases'] as Map<String, dynamic>
            : (json['purchases'] is Map
                ? Map<String, dynamic>.from(json['purchases'] as Map)
                : null),
      ),
      stockValue: (json['stock_value'] as num?)?.toDouble() ?? 0.0,
      customerDebts: (json['customer_debts'] as num?)?.toDouble() ?? 0.0,
      supplierDebts: (json['supplier_debts'] as num?)?.toDouble() ?? 0.0,
      expenses: (json['expenses'] as num?)?.toDouble() ?? 0.0,
      liquidity: (json['liquidity'] as num?)?.toDouble() ?? 0.0,
      adminRegisterBalance: adminRegisterBalance,
      hasAdminRegister: hasAdminRegister,
      netProfit: (json['net_profit'] as num?)?.toDouble() ?? 0.0,
      fifoNetProfit: (json['fifo_net_profit'] as num?)?.toDouble() ?? 0.0,
      previousPeriod: AdminPreviousPeriodSummary.fromJson(
        json['previous_period'] is Map<String, dynamic>
            ? json['previous_period'] as Map<String, dynamic>
            : (json['previous_period'] is Map
                ? Map<String, dynamic>.from(json['previous_period'] as Map)
                : null),
      ),
      alerts: AdminOperationalAlerts.fromJson(
        json['alerts'] is Map<String, dynamic>
            ? json['alerts'] as Map<String, dynamic>
            : (json['alerts'] is Map
                ? Map<String, dynamic>.from(json['alerts'] as Map)
                : null),
      ),
      isFromCache: isFromCache,
      fetchedAt: fetchedAt,
    );
  }
}

class AdminDashboardService {
  static final AdminDashboardService _instance =
      AdminDashboardService._internal();
  factory AdminDashboardService() => _instance;
  AdminDashboardService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final CashRegisterService _cashRegisterService = CashRegisterService();
  final ConnectivityService _connectivity = ConnectivityService();
  final PersistentCacheService _cache = PersistentCacheService();

  static String _formatYmd(DateTime d) {
    final local = d.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static String _cacheKey(DateTime start, DateTime end) =>
      'admin_dashboard_master_${_formatYmd(start)}_${_formatYmd(end)}';

  Future<AdminDashboardWorkspace?> getCachedWorkspace(
    DateTime startDate,
    DateTime endDate,
  ) async {
    try {
      final cached = await _cache.getCache(_cacheKey(startDate, endDate));
      if (cached is Map) {
        final map = Map<String, dynamic>.from(cached);
        final payload = map['payload'] is Map
            ? Map<String, dynamic>.from(map['payload'] as Map)
            : map;
        final adminBal = (map['admin_balance'] as num?)?.toDouble() ?? 0.0;
        final hasAdminReg = map['has_admin_register'] as bool? ?? true;
        final fetchedAt = map['fetched_at'] != null
            ? DateTime.tryParse(map['fetched_at'].toString())
            : null;

        return AdminDashboardWorkspace.fromJson(
          payload,
          adminRegisterBalance: adminBal,
          hasAdminRegister: hasAdminReg,
          isFromCache: true,
          fetchedAt: fetchedAt,
        );
      }
    } catch (e) {
      debugPrint('AdminDashboardService cache read failed: $e');
    }
    return null;
  }

  /// Loads entire Admin Dashboard in 2 lightweight calls:
  /// 1) `get_dashboard_master_kpi(p_start_date, p_end_date)` (~915 bytes)
  /// 2) `CashRegisterService.getAdminRegisterSummary()` (~80 bytes, zero transactions pull)
  Future<AdminDashboardWorkspace> getWorkspace(
    DateTime startDate,
    DateTime endDate,
  ) async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      final cached = await getCachedWorkspace(startDate, endDate);
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune donnée en cache pour cette période.');
    }

    try {
      final results = await Future.wait<dynamic>([
        _supabase.rpc(
          'get_dashboard_master_kpi',
          params: {
            'p_start_date': _formatYmd(startDate),
            'p_end_date': _formatYmd(endDate),
          },
        ).timeout(const Duration(seconds: 12)),
        _cashRegisterService
            .getAdminRegisterSummary()
            .timeout(const Duration(seconds: 10))
            .catchError((_) => null),
      ]);

      final rawKpi = results[0];
      if (rawKpi is! Map) {
        throw Exception('Réponse invalide de get_dashboard_master_kpi.');
      }

      final payload = Map<String, dynamic>.from(rawKpi);
      final adminSummary = results[1] as ({String? registerId, double balance})?;
      final adminBal = adminSummary?.balance ?? 0.0;
      final hasAdminReg = adminSummary != null;
      final nowUtc = DateTime.now().toUtc();

      await _cache.setCache(_cacheKey(startDate, endDate), {
        'payload': payload,
        'admin_balance': adminBal,
        'has_admin_register': hasAdminReg,
        'fetched_at': nowUtc.toIso8601String(),
      });

      return AdminDashboardWorkspace.fromJson(
        payload,
        adminRegisterBalance: adminBal,
        hasAdminRegister: hasAdminReg,
        isFromCache: false,
        fetchedAt: nowUtc,
      );
    } catch (e) {
      final cached = await getCachedWorkspace(startDate, endDate);
      if (cached != null) {
        return cached;
      }
      rethrow;
    }
  }
}
