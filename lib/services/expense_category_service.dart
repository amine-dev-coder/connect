import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:sqflite/sqflite.dart';
import '../models/expense_category.dart';
import 'database_service.dart';

class ExpenseCategoryService {
  final SupabaseClient _supabase = Supabase.instance.client;
  final DatabaseService _dbService = DatabaseService();

  Future<List<ExpenseCategory>> getActiveCategories() async {
    final db = await _dbService.database;

    // Fetch from Supabase first
    try {
      final response = await _supabase
          .from('expense_categories')
          .select()
          .order('name');
          
      final List<ExpenseCategory> categories = [];
      for (var row in response) {
        final cat = ExpenseCategory.fromJson(row);
        if (cat.isActive) {
          categories.add(cat);
        }
      }
      
      // Update local database (offline cache) safely without crashing the live fetch
      try {
        await db.transaction((txn) async {
          await txn.delete('expense_categories');
          for (var cat in categories) {
            await txn.insert(
              'expense_categories',
              cat.toJson(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        });
      } catch (cacheError) {
        debugPrint('Error updating local SQLite cache for expense_categories: $cacheError');
        // Do NOT rethrow; we successfully fetched the live data from Supabase.
      }
      
      return categories;
    } catch (e) {
      try {
        // Offline mode: fetch from local SQLite
        final List<Map<String, dynamic>> maps = await db.query(
          'expense_categories',
          where: 'is_active = ?',
          whereArgs: [1],
          orderBy: 'name ASC',
        );
        
        final localCategories = maps.map((map) => ExpenseCategory.fromJson(map)).toList();
        if (localCategories.isNotEmpty) {
          return localCategories;
        }
        
        return _getFallbackCategories();
      } catch (offlineError) {
        // Ultimate fallback if SQLite also fails
        return _getFallbackCategories();
      }
    }
  }

  List<ExpenseCategory> _getFallbackCategories() {
    return [
      ExpenseCategory(id: '18e67d0f-396d-46b6-a220-73613d94f7d4', name: 'Autres dépenses', isActive: true),
      ExpenseCategory(id: '9055f002-7cad-4a51-989b-280e3c0d4f13', name: 'Carburant/Transport', isActive: true),
      ExpenseCategory(id: '016576b2-1adc-470c-ac7b-bed5a6b613f6', name: 'Fournitures de bureau', isActive: true),
      ExpenseCategory(id: 'd352c627-3cd3-4ae6-b205-5f2488e07f57', name: 'Electricité/Eau', isActive: true),
    ];
  }
}
