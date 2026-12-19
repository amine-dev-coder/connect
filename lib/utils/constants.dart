
class AppConstants {
  // Supabase Tables
  static const String tableCategories = 'categories';
  static const String tableProducts = 'products';
  static const String tableProfiles = 'profiles';
  static const String tableOrders = 'orders';
  static const String tableOrderItems = 'order_items'; // Verify if used

  // Storage Keys
  static const String keyThemeMode = 'theme_mode';
  static const String keyLanguageCode = 'language_code';
  static const String keyUserRole = 'user_role';
  static const String keyUserRoleUid = 'user_role_uid';
  static String keyCart(String userId) => 'cart_$userId';

  // Roles
  static const String roleAdmin = 'admin';
  static const String roleDriver = 'driver';
  static const String roleCustomer = 'customer';

  // Private constructor
  AppConstants._();
}

class DbConstants {
  // Table Names
  static const String profiles = 'profiles';
  static const String orders = 'orders';
  static const String purchases = 'purchases';
  static const String cashRegisters = 'cash_registers';
  static const String cashTransactions = 'cash_transactions';
  static const String suppliers = 'profiles'; // Aliased to profiles for unified schema
  static const String syncQueue = 'sync_queue';
  static const String transactionItems = 'transaction_items';
}
