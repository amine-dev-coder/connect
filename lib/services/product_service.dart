import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/product.dart';
import '../utils/constants.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'storage_service.dart';

List<Product> _parseProducts(List<dynamic> list) {
  return list.map((json) => Product.fromJson(json)).toList();
}

class ProductService {
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _db = DatabaseService();
  final _uuid = const Uuid();

  static const String publicColumns =
      'id, name, pieces_per_carton, price_per_unit, price_per_carton, category_id, image_url, reference, brand, barcode, stock_actuel, stock_minimum, is_active, created_at, updated_at';
  static const String _staffColumns =
      'id, name, pieces_per_carton, price_per_unit, price_per_carton, category_id, image_url, reference, brand, barcode, buying_price, stock_actuel, stock_minimum, is_active, created_at, updated_at';

  bool get _isStaffCaller {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return false;
    final role = StorageService().getUserRoleForUser(uid);
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  Product _sanitizeForCustomer(Product p) {
    return Product(
      id: p.id,
      name: p.name,
      piecesPerCarton: p.piecesPerCarton,
      pricePerUnit: p.pricePerUnit,
      pricePerCarton: p.pricePerCarton,
      categoryId: p.categoryId,
      imageUrl: p.imageUrl,
      reference: p.reference,
      brand: p.brand,
      barcode: p.barcode,
      buyingPrice: null,
      stockActuel: null,
      stockMinimum: p.stockMinimum,
      isActive: p.isActive,
      createdAt: p.createdAt,
      updatedAt: p.updatedAt,
    );
  }

  Map<String, dynamic> _toLocalProductMap(Product p, {required bool isStaff}) {
    final map = p.toJson();
    if (!isStaff) {
      map['buying_price'] = null;
      map['stock_actuel'] = null;
    }
    map['is_synced'] = 1;
    return map;
  }

  Future<void> _cacheProductsLocally(
    List<Product> products, {
    required bool isStaff,
  }) async {
    if (products.isEmpty) return;
    final db = await _db.database;
    final batch = db.batch();
    for (final p in products) {
      batch.insert(
        'products',
        _toLocalProductMap(p, isStaff: isStaff),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<Product>> getProducts({
    int? limit,
    int? offset,
    int? categoryId,
  }) async {
    final connected = await _connectivity.isConnected();
    final isStaff = _isStaffCaller;

    if (connected) {
      try {
        List<dynamic> response;
        if (isStaff) {
          var query = _supabase
              .from(AppConstants.tableProducts)
              .select(_staffColumns)
              .eq('is_active', true);

          if (categoryId != null) {
            query = query.eq('category_id', categoryId);
          }

          var transformQuery = query.order('name');

          if (limit != null) {
            transformQuery = transformQuery.limit(limit);
          }
          if (offset != null && limit != null) {
            transformQuery = transformQuery.range(offset, offset + limit - 1);
          }

          response = await transformQuery as List;
        } else {
          final rpcRes = await _supabase.rpc(
            'catalog_products',
            params: {
              'p_category_id': categoryId,
              'p_limit': limit,
              'p_offset': offset ?? 0,
            },
          );
          response = rpcRes is List ? rpcRes : const [];
        }

        final List<Product> rawProducts = await compute(_parseProducts, response);
        final List<Product> products = isStaff
            ? rawProducts
            : rawProducts.map(_sanitizeForCustomer).toList();

        await _cacheProductsLocally(products, isStaff: isStaff);
        return products;
      } catch (e) {
        debugPrint('Error fetching products from remote: $e');
      }
    }

    const orderBy = 'name ASC';
    String where = 'is_active = 1';
    final List<dynamic> whereArgs = [];
    if (categoryId != null) {
      where += ' AND category_id = ?';
      whereArgs.add(categoryId);
    }

    final localData = await _db.query(
      'products',
      where: where,
      whereArgs: whereArgs,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );

    final list = localData.map((json) => Product.fromJson(json)).toList();
    return isStaff ? list : list.map(_sanitizeForCustomer).toList();
  }

  Future<List<Product>> searchProducts(
    String query, {
    int? categoryId,
    int limit = 50,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    final isStaff = _isStaffCaller;
    final connected = await _connectivity.isConnected();

    if (connected) {
      try {
        List<dynamic> response;
        if (isStaff) {
          final safeQuery = trimmed.replaceAll(',', ' ');
          var req = _supabase
              .from(AppConstants.tableProducts)
              .select(_staffColumns)
              .eq('is_active', true);
          if (categoryId != null) {
            req = req.eq('category_id', categoryId);
          }
          response = await req
              .or(
                'name.ilike.%$safeQuery%,brand.ilike.%$safeQuery%,reference.ilike.%$safeQuery%,barcode.ilike.%$safeQuery%',
              )
              .order('name')
              .limit(limit) as List;
        } else {
          final rpcRes = await _supabase.rpc(
            'catalog_products',
            params: {
              'p_category_id': categoryId,
              'p_search': trimmed,
              'p_limit': limit,
              'p_offset': 0,
            },
          );
          response = rpcRes is List ? rpcRes : const [];
        }

        final rawProducts = await compute(_parseProducts, response);
        final products = isStaff
            ? rawProducts
            : rawProducts.map(_sanitizeForCustomer).toList();
        await _cacheProductsLocally(products, isStaff: isStaff);
        return products;
      } catch (e) {
        debugPrint('Error searching products from remote: $e');
      }
    }

    final like = '%${trimmed.toLowerCase()}%';
    String where =
        'is_active = 1 AND (LOWER(name) LIKE ? OR LOWER(COALESCE(brand, \'\')) LIKE ? OR LOWER(COALESCE(reference, \'\')) LIKE ? OR LOWER(COALESCE(barcode, \'\')) LIKE ?)';
    final List<dynamic> whereArgs = [like, like, like, like];
    if (categoryId != null) {
      where = 'category_id = ? AND ($where)';
      whereArgs.insert(0, categoryId);
    }
    final localData = await _db.query(
      'products',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'name ASC',
      limit: limit,
    );
    final list = localData.map((json) => Product.fromJson(json)).toList();
    return isStaff ? list : list.map(_sanitizeForCustomer).toList();
  }

  Future<Product?> getProductById(String id) async {
    final connected = await _connectivity.isConnected();
    final isStaff = _isStaffCaller;

    if (connected) {
      try {
        Map<String, dynamic>? response;
        if (isStaff) {
          response = await _supabase
              .from(AppConstants.tableProducts)
              .select(_staffColumns)
              .eq('id', id)
              .maybeSingle();
        } else {
          final rpcRes = await _supabase.rpc(
            'catalog_products',
            params: {'p_product_id': id, 'p_limit': 1},
          );
          if (rpcRes is List && rpcRes.isNotEmpty && rpcRes.first is Map) {
            response = Map<String, dynamic>.from(rpcRes.first as Map);
          }
        }

        if (response != null) {
          final raw = Product.fromJson(response);
          final product = isStaff ? raw : _sanitizeForCustomer(raw);
          await _db.insert('products', _toLocalProductMap(product, isStaff: isStaff));
          return product;
        }
      } catch (e) {
        debugPrint('Error fetching product by id from remote: $e');
      }
    }

    final localData = await _db.query(
      'products',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (localData.isNotEmpty) {
      final p = Product.fromJson(localData.first);
      return isStaff ? p : _sanitizeForCustomer(p);
    }
    return null;
  }

  Future<Product?> getProductByBarcode(String code) async {
    final connected = await _connectivity.isConnected();
    final isStaff = _isStaffCaller;

    if (connected) {
      try {
        Map<String, dynamic>? response;
        if (isStaff) {
          response = await _supabase
              .from(AppConstants.tableProducts)
              .select(_staffColumns)
              .eq('barcode', code)
              .eq('is_active', true)
              .maybeSingle();
        } else {
          final rpcRes = await _supabase.rpc(
            'catalog_products',
            params: {'p_barcode': code, 'p_limit': 1},
          );
          if (rpcRes is List && rpcRes.isNotEmpty && rpcRes.first is Map) {
            response = Map<String, dynamic>.from(rpcRes.first as Map);
          }
        }

        if (response != null) {
          final raw = Product.fromJson(response);
          final product = isStaff ? raw : _sanitizeForCustomer(raw);
          await _db.insert('products', _toLocalProductMap(product, isStaff: isStaff));
          return product;
        }
      } catch (e) {
        debugPrint('Error fetching product by barcode from remote: $e');
      }
    }

    final localData = await _db.query(
      'products',
      where: 'barcode = ? AND is_active = 1',
      whereArgs: [code],
    );
    if (localData.isNotEmpty) {
      final p = Product.fromJson(localData.first);
      return isStaff ? p : _sanitizeForCustomer(p);
    }
    return null;
  }

  Future<String?> fetchProductImageUrl(String id) async {
    if (!await _connectivity.isConnected()) return null;
    try {
      Map<String, dynamic>? res;
      if (_isStaffCaller) {
        res = await _supabase
            .from(AppConstants.tableProducts)
            .select('image_url')
            .eq('id', id)
            .maybeSingle();
      } else {
        final rpcRes = await _supabase.rpc(
          'catalog_products',
          params: {'p_product_id': id, 'p_limit': 1},
        );
        if (rpcRes is List && rpcRes.isNotEmpty && rpcRes.first is Map) {
          res = Map<String, dynamic>.from(rpcRes.first as Map);
        }
      }
      final url = res?['image_url']?.toString().trim();
      return (url == null || url.isEmpty) ? null : url;
    } catch (_) {
      return null;
    }
  }

  Future<String> uploadProductImage({
    required Uint8List bytes,
    required String fileName,
    required String productId,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion Internet requise pour envoyer une image.');
    }
    final ext = fileName.contains('.')
        ? fileName.split('.').last.toLowerCase()
        : 'jpg';
    final safeExt =
        ['png', 'jpg', 'jpeg', 'webp'].contains(ext) ? ext : 'jpg';
    final mime = switch (safeExt) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };
    final path =
        'products/${productId}_${DateTime.now().millisecondsSinceEpoch}.$safeExt';

    await _supabase.storage.from('company-assets').uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(contentType: mime, upsert: true),
        );
    return _supabase.storage.from('company-assets').getPublicUrl(path);
  }

  /// Creates a product online and routes any initial positive stock atomically
  /// via `process_stock_adjustment` so FIFO batches remain reconciled.
  Future<Product> createProduct(
    Product product, {
    int initialStock = 0,
    double? initialUnitCost,
  }) async {
    final isOnline = await _connectivity.isConnected();
    if (!isOnline) {
      throw Exception('Connexion Internet requise pour créer un produit.');
    }
    final actorId = _supabase.auth.currentUser?.id;
    if (actorId == null || actorId.isEmpty) {
      throw Exception('Session utilisateur expirée.');
    }

    final now = DateTime.now();
    final productId = product.id.isEmpty ? _uuid.v4() : product.id;

    final baseProduct = Product(
      id: productId,
      name: product.name,
      piecesPerCarton: product.piecesPerCarton,
      pricePerUnit: product.pricePerUnit,
      pricePerCarton: product.pricePerCarton,
      categoryId: product.categoryId,
      imageUrl: product.imageUrl,
      reference: product.reference,
      brand: product.brand,
      barcode: product.barcode,
      buyingPrice: product.buyingPrice,
      stockActuel: 0,
      stockMinimum: product.stockMinimum ?? 10,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    );

    await _supabase
        .from(AppConstants.tableProducts)
        .insert(baseProduct.toSupabaseMap(includeInitialZeroStock: true));

    int finalStock = 0;
    if (initialStock > 0) {
      final double cost = (initialUnitCost != null && initialUnitCost > 0)
          ? initialUnitCost
          : ((product.buyingPrice ?? 0) > 0
              ? product.buyingPrice!
              : product.pricePerUnit);
      await _supabase.rpc('process_stock_adjustment', params: {
        'p_product_id': productId,
        'p_adjustment_qty': initialStock,
        'p_unit_cost': cost,
        'p_reason': 'Stock initial création produit',
        'p_driver_id': actorId,
        'p_register_id': null,
      });
      finalStock = initialStock;
    }

    final savedProduct = Product(
      id: baseProduct.id,
      name: baseProduct.name,
      piecesPerCarton: baseProduct.piecesPerCarton,
      pricePerUnit: baseProduct.pricePerUnit,
      pricePerCarton: baseProduct.pricePerCarton,
      categoryId: baseProduct.categoryId,
      imageUrl: baseProduct.imageUrl,
      reference: baseProduct.reference,
      brand: baseProduct.brand,
      barcode: baseProduct.barcode,
      buyingPrice: baseProduct.buyingPrice,
      stockActuel: finalStock.toDouble(),
      stockMinimum: baseProduct.stockMinimum,
      isActive: true,
      createdAt: now,
      updatedAt: DateTime.now(),
    );

    final localMap = savedProduct.toJson();
    localMap['is_synced'] = 1;
    await _db.insert('products', localMap);
    return savedProduct;
  }

  /// Updates catalog metadata & threshold online ONLY (never modifies `stock_actuel`).
  Future<void> updateProduct(String id, Product product) async {
    final isOnline = await _connectivity.isConnected();
    if (!isOnline) {
      throw Exception('Connexion Internet requise pour modifier un produit.');
    }

    final updatedProduct = Product(
      id: id,
      name: product.name,
      piecesPerCarton: product.piecesPerCarton,
      pricePerUnit: product.pricePerUnit,
      pricePerCarton: product.pricePerCarton,
      categoryId: product.categoryId,
      imageUrl: product.imageUrl,
      reference: product.reference,
      brand: product.brand,
      barcode: product.barcode,
      buyingPrice: product.buyingPrice,
      stockActuel: product.stockActuel,
      stockMinimum: product.stockMinimum ?? 10,
      isActive: product.isActive ?? true,
      createdAt: product.createdAt,
      updatedAt: DateTime.now(),
    );

    await _supabase
        .from(AppConstants.tableProducts)
        .update(updatedProduct.toSupabaseMap(includeInitialZeroStock: false))
        .eq('id', id);

    final localMap = updatedProduct.toJson();
    localMap['is_synced'] = 1;
    await _db.update('products', localMap, id);
  }

  /// Archives or safely hard-deletes via `safe_delete_or_archive_product`.
  Future<String> safeDeleteOrArchiveProduct(
    String id, {
    bool hardDelete = false,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception(
        'Connexion Internet requise pour archiver ou supprimer un produit.',
      );
    }

    final res = await _supabase.rpc('safe_delete_or_archive_product', params: {
      'p_product_id': id,
      'p_hard_delete': hardDelete,
    });

    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    if (map['success'] == false) {
      throw Exception(
        map['message']?.toString() ?? 'Suppression ou archivage refusé.',
      );
    }

    final action = map['action']?.toString() ?? '';
    if (action == 'deleted') {
      await _db.delete('products', id);
    } else {
      final db = await _db.database;
      await db.update(
        'products',
        {'is_active': 0, 'updated_at': DateTime.now().toUtc().toIso8601String()},
        where: 'id = ?',
        whereArgs: [id],
      );
    }

    return map['message']?.toString() ?? 'Produit archivé avec succès.';
  }

  Future<void> reactivateProduct(String id) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion Internet requise pour réactiver un produit.');
    }

    final res = await _supabase.rpc('reactivate_product', params: {
      'p_product_id': id,
    });
    if (res is Map && res['success'] == false) {
      throw Exception(
        res['message']?.toString() ?? 'Réactivation refusée.',
      );
    }

    final db = await _db.database;
    await db.update(
      'products',
      {'is_active': 1, 'updated_at': DateTime.now().toUtc().toIso8601String()},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteProduct(String id) async {
    await safeDeleteOrArchiveProduct(id);
  }
}
