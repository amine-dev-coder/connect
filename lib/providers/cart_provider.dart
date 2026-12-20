import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/product.dart';
import '../services/storage_service.dart';
import '../services/auth_service.dart';

class CartItem {
  final Product product;
  final int quantity;
  final double discountPercent;
  final double? customUnitPrice;

  CartItem({
    required this.product, 
    required this.quantity,
    this.discountPercent = 0.0,
    this.customUnitPrice,
  });

  double get effectiveUnitPrice {
    if (customUnitPrice != null) {
      return customUnitPrice!;
    }
    if (product.piecesPerCarton > 0 && quantity >= product.piecesPerCarton) {
      return product.pricePerCarton;
    }
    return product.pricePerUnit;
  }

  double get totalPrice {
    final basePrice = effectiveUnitPrice * quantity;
    if (discountPercent > 0) {
      return ((basePrice * (1 - (discountPercent / 100.0))) * 100).roundToDouble() / 100;
    }
    return (basePrice * 100).roundToDouble() / 100;
  }

  // Breakdown for UI display
  int get cartons =>
      product.piecesPerCarton > 0 ? quantity ~/ product.piecesPerCarton : 0;
  int get units => product.piecesPerCarton > 0
      ? quantity % product.piecesPerCarton
      : quantity;
}

class CartProvider with ChangeNotifier {
  static CartProvider? _activeInstance;

  CartProvider() {
    _activeInstance = this;
  }

  static void resetActive() {
    final inst = _activeInstance;
    if (inst != null) {
      inst._items = {};
      inst.notifyListeners();
    }
  }

  Map<String, CartItem> _items = {};
  final _storage = StorageService();

  Map<String, CartItem> get items => {..._items};
  int get itemCount =>
      _items.values.fold(0, (total, item) => total + item.quantity);

  double get totalAmount {
    var total = 0.0;
    _items.forEach((key, item) {
      total += item.totalPrice;
    });
    return total;
  }

  void addItem(Product product, int quantity) {
    if (quantity <= 0) {
      removeItem(product.id);
      return;
    }

    double currentDiscount = 0.0;
    double? currentCustomUnitPrice;
    if (_items.containsKey(product.id)) {
      currentDiscount = _items[product.id]!.discountPercent;
      currentCustomUnitPrice = _items[product.id]!.customUnitPrice;
    }

    _items[product.id] = CartItem(
      product: product, 
      quantity: quantity,
      discountPercent: currentDiscount,
      customUnitPrice: currentCustomUnitPrice,
    );
    notifyListeners();
    _saveToStorage();
  }

  void addPreOrderItem(dynamic preOrderItem, {Product? catalogProduct}) {
    final String prodId = (preOrderItem.productId ?? '').toString();
    final double savedUnitPrice = (preOrderItem.unitPrice as num).toDouble();
    final int qty = (preOrderItem.quantity as num).toInt().clamp(1, 999999);

    final product = catalogProduct ?? Product(
      id: prodId,
      name: (preOrderItem.name ?? '').toString(),
      brand: preOrderItem.productBrand as String?,
      reference: preOrderItem.productReference as String?,
      pricePerUnit: savedUnitPrice,
      pricePerCarton: savedUnitPrice,
      piecesPerCarton: 0,
    );

    _items[product.id] = CartItem(
      product: product,
      quantity: qty,
      discountPercent: (preOrderItem.discountPercent as num?)?.toDouble() ?? 0.0,
      customUnitPrice: savedUnitPrice,
    );
    notifyListeners();
  }

  void updateItemDiscount(String productId, double discountPercent) {
    if (_items.containsKey(productId)) {
      final currentItem = _items[productId]!;
      // Clamp to ensure valid range
      double validDiscount = discountPercent.clamp(0.0, 100.0);
      _items[productId] = CartItem(
        product: currentItem.product,
        quantity: currentItem.quantity,
        discountPercent: validDiscount,
        customUnitPrice: currentItem.customUnitPrice,
      );
      notifyListeners();
      _saveToStorage();
    }
  }

  void removeItem(String productId) {
    _items.remove(productId);
    notifyListeners();
    _saveToStorage();
  }

  void clear() {
    _items.clear();
    notifyListeners();
    _saveToStorage();
  }

  // --- Storage logic ---
  void _saveToStorage() {
    final user = AuthService().currentUser;
    if (user == null) return;

    final cartData = <String, dynamic>{};
    _items.forEach((id, item) {
      cartData[id] = {
        'productId': item.product.id,
        'productName': item.product.name,
        'piecesPerCarton': item.product.piecesPerCarton,
        'pricePerUnit': item.product.pricePerUnit,
        'pricePerCarton': item.product.pricePerCarton,
        'quantity': item.quantity,
        'discountPercent': item.discountPercent,
        if (item.customUnitPrice != null)
          'customUnitPrice': item.customUnitPrice,
        'category_id': item.product.categoryId,
        // Optional: Add image_url to cache it too
        'image_url': item.product.imageUrl,
        'reference': item.product.reference,
        'brand': item.product.brand,
      };
    });
    _storage.saveCart(cartData, user.id);
  }

  void loadFromPrefs() {
    final user = AuthService().currentUser;
    if (user == null) {
      _items = {};
      notifyListeners();
      return;
    }

    final cartDataStr = _storage.getCart(user.id);
    if (cartDataStr == null) {
      _items = {};
      notifyListeners();
      return;
    }

    try {
      final decoded = jsonDecode(cartDataStr) as Map<String, dynamic>;
      final loadedItems = <String, CartItem>{};

      decoded.forEach((id, itemData) {
        final product = Product(
          id: itemData['productId']?.toString() ?? id,
          name: itemData['productName'] ?? 'Unknown',
          piecesPerCarton: (itemData['piecesPerCarton'] as num?)?.toInt() ?? 0,
          pricePerUnit: (itemData['pricePerUnit'] as num?)?.toDouble() ?? 0.0,
          pricePerCarton:
              (itemData['pricePerCarton'] as num?)?.toDouble() ?? 0.0,
          categoryId: (itemData['category_id'] as num?)?.toInt() ?? 0,
          imageUrl: itemData['image_url'],
          reference: itemData['reference'],
          brand: itemData['brand'],
        );
        loadedItems[id] = CartItem(
          product: product,
          quantity: (itemData['quantity'] as num?)?.toInt() ?? 0,
          discountPercent: (itemData['discountPercent'] as num?)?.toDouble() ?? 0.0,
          customUnitPrice:
              (itemData['customUnitPrice'] as num?)?.toDouble(),
        );
      });

      _items = loadedItems;
      notifyListeners();
    } catch (e) {
      debugPrint("Error loading cart: $e");
    }
  }
}
