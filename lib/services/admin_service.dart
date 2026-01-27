import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';

class AdminService {
  final SupabaseClient _supabase = Supabase.instance.client;

  static final AdminService _instance = AdminService._internal();
  factory AdminService() => _instance;
  AdminService._internal();

  /// Fetches basic dashboard statistics
  Future<Map<String, dynamic>> getDashboardStats() async {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day).toIso8601String();

    // 1. Total Sales Today
    final todayOrdersResponse = await _supabase
        .from(AppConstants.tableOrders)
        .select('total_amount, status')
        .gte('created_at', startOfDay);

    double totalSalesToday = 0;
    int pendingOrders = 0;

    for (var order in todayOrdersResponse as List) {
      if (order['status'] != 'cancelled') {
        totalSalesToday += (order['total_amount'] as num).toDouble();
      }
      if (order['status'] == 'pending') {
        pendingOrders++;
      }
    }

    // 2. Active Drivers (Profiles with role driver)
    // Note: "Active" usually means "Online" status if tracked,
    // for now we count all registered drivers.
    final driversResponse = await _supabase
        .from(AppConstants.tableProfiles)
        .select()
        .eq('role', AppConstants.roleDriver);

    final int activeDrivers = (driversResponse as List).length;

    // 3. Total Customer Debt (Aggregation)
    // This might be expensive if many users. Optimized query would be better directly in SQL view.
    // For now, calculating in Dart as per request reusing existing logic.
    final allOrdersResponse = await _supabase
        .from(AppConstants.tableOrders)
        .select('total_amount, paid_amount, status')
        .eq('status', 'delivered');

    double totalDebt = 0;
    for (var order in allOrdersResponse as List) {
      totalDebt +=
          ((order['total_amount'] as num) - (order['paid_amount'] as num));
    }

    return {
      'totalSalesToday': totalSalesToday,
      'activeDrivers': activeDrivers,
      'pendingOrders': pendingOrders,
      'totalDebt': totalDebt,
    };
  }

  Future<List<Map<String, dynamic>>> getAllDrivers() async {
    final response = await _supabase
        .from(AppConstants.tableProfiles)
        .select()
        .eq('role', AppConstants.roleDriver);
    return List<Map<String, dynamic>>.from(response);
  }

  Future<List<Map<String, dynamic>>> getAllCustomersWithDebt() async {
    final customersResponse = await _supabase
        .from(AppConstants.tableProfiles)
        .select()
        .eq('role', AppConstants.roleCustomer);

    final customers = List<Map<String, dynamic>>.from(customersResponse);

    // Fetch all delivered orders to calc debt
    // Optimization: Fetch only orders with outstanding debt if API supports it,
    // or fetch all and map locally.
    final ordersResponse = await _supabase
        .from(AppConstants.tableOrders)
        .select('customer_id, total_amount, paid_amount')
        .eq('status', 'delivered');

    final orders = ordersResponse as List;

    for (var customer in customers) {
      final customerOrders =
          orders.where((o) => o['customer_id'] == customer['id']);
      double debt = 0;
      for (var o in customerOrders) {
        debt += ((o['total_amount'] as num) - (o['paid_amount'] as num));
      }
      customer['debt'] = debt;
    }

    // Return sorted by debt descending
    customers
        .sort((a, b) => (b['debt'] as double).compareTo(a['debt'] as double));
    return customers;
  }

  Future<List<Map<String, dynamic>>> getAllOrders() async {
    final response = await _supabase
        .from(AppConstants.tableOrders)
        .select(
            '*, customer:profiles!orders_customer_id_fkey(name), driver:profiles!orders_driver_id_fkey(name)')
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(response as List);
  }

  Future<List<Map<String, dynamic>>> getAllProducts() async {
    final response =
        await _supabase.from(AppConstants.tableProducts).select().order('name');
    return List<Map<String, dynamic>>.from(response as List);
  }
}
