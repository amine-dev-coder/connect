import 'package:flutter/foundation.dart';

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
  static String keyCart(String userId) => 'cart_$userId';

  // Roles
  static const String roleAdmin = 'admin';
  static const String roleDriver = 'driver';
  static const String roleCustomer = 'customer';

  // Private constructor
  AppConstants._();
}
