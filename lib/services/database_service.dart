import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DatabaseService {
  static final DatabaseService _instance = DatabaseService._internal();
  static Database? _database;
  static Future<Database>? _initDbFuture;

  factory DatabaseService() => _instance;

  DatabaseService._internal();

  Future<Database> get database async {
    if (_database != null) return _database!;

    // Prevent concurrent initialization race conditions on slower devices
    _initDbFuture ??= _initDatabase()
        .then((db) {
          _database = db;
          return db;
        })
        .catchError((e) {
          _initDbFuture = null;
          throw e;
        });

    return await _initDbFuture!;
  }

  Future<Database> _initDatabase() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'storeflow_offline.db');

    return await openDatabase(
      path,
      version: 5,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS expense_categories (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          is_active INTEGER DEFAULT 1,
          created_at TEXT
        )
      ''');

      try {
        await db.execute(
          'ALTER TABLE cash_transactions ADD COLUMN expense_category_id TEXT',
        );
      } catch (e) {
        // Ignore if column already exists
      }
    }

    if (oldVersion < 4) {
      await _ensureTransactionsTables(db);
    }

    if (oldVersion < 5) {
      try {
        await db.execute(
          'ALTER TABLE sync_queue ADD COLUMN owner_user_id TEXT',
        );
      } catch (_) {}
    }

    if (oldVersion < 3) {
      // Ensure the table exists for users who installed exactly at version 2 before this table was added
      await db.execute('''
        CREATE TABLE IF NOT EXISTS expense_categories (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          is_active INTEGER DEFAULT 1,
          created_at TEXT
        )
      ''');

      try {
        await db.execute(
          'ALTER TABLE cash_transactions ADD COLUMN expense_category_id TEXT',
        );
      } catch (e) {
        // Ignore if column already exists
      }
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await _ensureTransactionsTables(db);
    // Orders table
    await db.execute('''
      CREATE TABLE orders (
        id TEXT PRIMARY KEY,
        customer_id TEXT,
        driver_id TEXT,
        total_amount REAL,
        paid_amount REAL,
        status TEXT,
        created_at TEXT,
        delivered_at TEXT,
        delivered_by TEXT,
        delivery_date TEXT,
        items_json TEXT,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Products table
    await db.execute('''
      CREATE TABLE products (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        pieces_per_carton INTEGER DEFAULT 1,
        price_per_unit REAL DEFAULT 0.0,
        price_per_carton REAL DEFAULT 0.0,
        category_id INTEGER,
        image_url TEXT,
        reference TEXT,
        brand TEXT,
        barcode TEXT,
        buying_price REAL,
        stock_actuel INTEGER,
        created_at TEXT,
        updated_at TEXT,
        stock_minimum INTEGER DEFAULT 10,
        is_active INTEGER DEFAULT 1,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Purchases table
    await db.execute('''
      CREATE TABLE purchases (
        id TEXT PRIMARY KEY,
        supplier_id TEXT,
        driver_id TEXT,
        total_amount REAL,
        paid_amount REAL,
        purchase_date TEXT,
        items_json TEXT,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Expense Categories table
    await db.execute('''
      CREATE TABLE expense_categories (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        is_active INTEGER DEFAULT 1,
        created_at TEXT
      )
    ''');

    // Cash Transactions table
    await db.execute('''
      CREATE TABLE cash_transactions (
        id TEXT PRIMARY KEY,
        register_id TEXT,
        title TEXT,
        amount REAL,
        timestamp TEXT,
        is_inflow INTEGER,
        type TEXT,
        expense_category_id TEXT,
        order_id TEXT,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Cash Registers table (to track opening/closing offline)
    await db.execute('''
      CREATE TABLE cash_registers (
        id TEXT PRIMARY KEY,
        driver_id TEXT,
        date TEXT,
        opening_balance REAL,
        actual_closing_balance REAL,
        discrepancy_reason TEXT,
        is_closed INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Profiles table
    await db.execute('''
      CREATE TABLE profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        total_debt REAL DEFAULT 0,
        contact_name TEXT,
        rc TEXT,
        nif TEXT,
        role TEXT,
        email TEXT,
        wilaya_id INTEGER,
        commune_id INTEGER,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Pre-Orders table (Devis & Bons de commande)
    await db.execute('''
      CREATE TABLE pre_orders (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        party_id TEXT NOT NULL,
        party_type TEXT NOT NULL,
        status TEXT NOT NULL,
        total_amount REAL,
        discount REAL,
        notes TEXT,
        valid_until TEXT,
        converted_transaction_id TEXT,
        created_at TEXT,
        created_by TEXT,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    // Pre-Order Items table
    await db.execute('''
      CREATE TABLE pre_order_items (
        id TEXT PRIMARY KEY,
        pre_order_id TEXT NOT NULL,
        product_id TEXT,
        product_name TEXT NOT NULL,
        product_brand TEXT,
        product_reference TEXT,
        quantity REAL NOT NULL,
        unit_price REAL NOT NULL,
        discount_percent REAL,
        total_price REAL NOT NULL
      )
    ''');

    // Sync Queue table
    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        table_name TEXT,
        record_id TEXT,
        action TEXT,
        data TEXT,
        timestamp TEXT,
        status TEXT DEFAULT 'PENDING',
        last_error TEXT,
        owner_user_id TEXT
      )
    ''');
  }

  Future<void> _ensureTransactionsTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS transactions (
        id TEXT PRIMARY KEY,
        category TEXT NOT NULL,
        party_id TEXT,
        party_type TEXT,
        total_amount REAL DEFAULT 0.0,
        amount_paid REAL DEFAULT 0.0,
        debt_before REAL DEFAULT 0.0,
        debt_after REAL DEFAULT 0.0,
        created_by TEXT,
        driver_id TEXT,
        source TEXT,
        notes TEXT,
        discount REAL DEFAULT 0.0,
        order_id TEXT,
        payment_method TEXT DEFAULT 'cash',
        created_at TEXT,
        parent_transaction_id TEXT,
        is_synced INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS transaction_items (
        id TEXT PRIMARY KEY,
        transaction_id TEXT NOT NULL,
        product_id TEXT,
        product_name TEXT,
        quantity REAL NOT NULL,
        unit_price REAL NOT NULL,
        discount_percent REAL DEFAULT 0.0,
        total_price REAL NOT NULL,
        product_brand TEXT,
        product_reference TEXT
      )
    ''');
  }

  // --- Generic helper methods ---

  Future<int> insert(String table, Map<String, dynamic> data) async {
    final db = await database;
    return await db.insert(
      table,
      data,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> update(String table, Map<String, dynamic> data, String id) async {
    final db = await database;
    return await db.update(table, data, where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Map<String, dynamic>>> query(
    String table, {
    String? where,
    List<dynamic>? whereArgs,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    final db = await database;
    return await db.query(
      table,
      where: where,
      whereArgs: whereArgs,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  Future<int> delete(String table, String id) async {
    final db = await database;
    return await db.delete(table, where: 'id = ?', whereArgs: [id]);
  }

  // Helper for sync queue
  Future<void> addToSyncQueue(
    String tableName,
    String recordId,
    String action,
    Map<String, dynamic> data, {
    String? ownerUserId,
  }) async {
    String? resolvedUid = ownerUserId;
    if (resolvedUid == null || resolvedUid.isEmpty) {
      try {
        resolvedUid = Supabase.instance.client.auth.currentUser?.id;
      } catch (_) {}
    }
    await insert('sync_queue', {
      'table_name': tableName,
      'record_id': recordId,
      'action': action,
      'data': json.encode(data),
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'owner_user_id': resolvedUid,
    });
  }

  /// Purges all tenant/user-scoped local SQLite data cleanly on sign-out.
  Future<void> clearUserSessionData() async {
    final db = await database;
    for (final table in const [
      'orders',
      'profiles',
      'transactions',
      'transaction_items',
      'pre_orders',
      'pre_order_items',
      'cash_registers',
      'cash_transactions',
      'purchases',
      'expense_categories',
      'sync_queue',
      'products',
    ]) {
      try {
        await db.delete(table);
      } catch (_) {}
    }
  }

  Future<void> removeFromSyncQueue(String tableName, String recordId) async {
    final db = await database;
    await db.delete(
      'sync_queue',
      where: 'table_name = ? AND record_id = ?',
      whereArgs: [tableName, recordId],
    );
  }

  Future<void> clearSyncQueueForTable(String tableName) async {
    final db = await database;
    await db.delete(
      'sync_queue',
      where: 'table_name = ?',
      whereArgs: [tableName],
    );
  }

  Future<void> clearOrdersForCustomer(String customerId) async {
    final db = await database;
    await db.delete(
      'orders',
      where: 'customer_id = ?',
      whereArgs: [customerId],
    );
  }

  Future<void> clearCashboxData() async {
    final db = await database;
    await db.delete('cash_registers');
    await db.delete('cash_transactions');
  }

  Future<void> ensureSchema() async {
    final db = await database;

    Future<bool> columnExists(String table, String column) async {
      try {
        final result = await db.rawQuery('PRAGMA table_info($table)');
        return result.any((row) => row['name'] == column);
      } catch (_) {
        return false;
      }
    }

    Future<void> addColumnIfMissing(
      String table,
      String column,
      String definition,
    ) async {
      final exists = await columnExists(table, column);
      if (!exists) {
        try {
          await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
        } catch (e) {
          // Fallback if error occurs despite PRAGMA check
        }
      }
    }

    await addColumnIfMissing('sync_queue', 'last_error', 'TEXT');
    await addColumnIfMissing('sync_queue', 'owner_user_id', 'TEXT');
    await addColumnIfMissing('cash_transactions', 'order_id', 'TEXT');
    await _ensureTransactionsTables(db);

    // Ensure products table exists
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS products (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          pieces_per_carton INTEGER DEFAULT 1,
          price_per_unit REAL DEFAULT 0.0,
          price_per_carton REAL DEFAULT 0.0,
          category_id INTEGER,
          image_url TEXT,
          reference TEXT,
          brand TEXT,
          barcode TEXT,
          buying_price REAL,
          stock_actuel INTEGER,
          created_at TEXT,
          updated_at TEXT,
          stock_minimum INTEGER DEFAULT 10,
          is_active INTEGER DEFAULT 1,
          is_synced INTEGER DEFAULT 0
        )
      ''');
    } catch (e) {
      debugPrint("Caught error: $e");
    }

    // Ensure profiles table exists
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS profiles (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          phone TEXT,
          address TEXT,
          total_debt REAL DEFAULT 0,
          contact_name TEXT,
          rc TEXT,
          nif TEXT,
          role TEXT,
          email TEXT,
          wilaya_id INTEGER,
          commune_id INTEGER,
          is_synced INTEGER DEFAULT 0
        )
      ''');
    } catch (e) {
      debugPrint("Caught error: $e");
    }

    // Ensure new columns exist on profiles
    await addColumnIfMissing('profiles', 'contact_name', 'TEXT');
    await addColumnIfMissing('profiles', 'rc', 'TEXT');
    await addColumnIfMissing('profiles', 'nif', 'TEXT');
    await addColumnIfMissing('profiles', 'email', 'TEXT');
    await addColumnIfMissing('profiles', 'wilaya_id', 'INTEGER');
    await addColumnIfMissing('profiles', 'commune_id', 'INTEGER');

    // Ensure pre-orders tables exist if upgrading from older versions
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS pre_orders (
          id TEXT PRIMARY KEY,
          type TEXT NOT NULL,
          party_id TEXT NOT NULL,
          party_type TEXT NOT NULL,
          status TEXT NOT NULL,
          total_amount REAL,
          discount REAL,
          notes TEXT,
          valid_until TEXT,
          converted_transaction_id TEXT,
          created_at TEXT,
          created_by TEXT,
          is_synced INTEGER DEFAULT 0
        )
      ''');
    } catch (e) {
      debugPrint("Caught error: $e");
    }

    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS pre_order_items (
          id TEXT PRIMARY KEY,
          pre_order_id TEXT NOT NULL,
          product_id TEXT,
          product_name TEXT NOT NULL,
          product_brand TEXT,
          product_reference TEXT,
          quantity REAL NOT NULL,
          unit_price REAL NOT NULL,
          discount_percent REAL,
          total_price REAL NOT NULL
        )
      ''');
    } catch (e) {
      debugPrint("Caught error: $e");
    }
  }

  /// Removes cached wholesale buying prices from local SQLite products table.
  Future<void> clearProductBuyingPrices() async {
    final db = await database;
    await db.rawUpdate('UPDATE products SET buying_price = NULL');
  }
}
