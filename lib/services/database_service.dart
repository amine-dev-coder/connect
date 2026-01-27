import 'dart:async';
import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseService {
  static final DatabaseService _instance = DatabaseService._internal();
  static Database? _database;

  factory DatabaseService() => _instance;

  DatabaseService._internal();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'storeflow_offline.db');

    return await openDatabase(
      path,
      version: 1,
      onCreate: _onCreate,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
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

    // Sync Queue table
    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        table_name TEXT,
        record_id TEXT,
        action TEXT,
        data TEXT,
        timestamp TEXT,
        status TEXT DEFAULT 'PENDING'
      )
    ''');
  }

  // --- Generic helper methods ---

  Future<int> insert(String table, Map<String, dynamic> data) async {
    final db = await database;
    return await db.insert(table, data,
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<int> update(String table, Map<String, dynamic> data, String id) async {
    final db = await database;
    return await db.update(table, data, where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Map<String, dynamic>>> query(String table,
      {String? where, List<dynamic>? whereArgs}) async {
    final db = await database;
    return await db.query(table, where: where, whereArgs: whereArgs);
  }

  Future<int> delete(String table, String id) async {
    final db = await database;
    return await db.delete(table, where: 'id = ?', whereArgs: [id]);
  }

  // Helper for sync queue
  Future<void> addToSyncQueue(String tableName, String recordId, String action,
      Map<String, dynamic> data) async {
    await insert('sync_queue', {
      'table_name': tableName,
      'record_id': recordId,
      'action': action,
      'data': json.encode(data),
      'timestamp': DateTime.now().toIso8601String(),
    });
  }
}
