import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/product.dart';
import '../services/storage_service.dart';
import '../services/auth_service.dart';

class CartItem {
  final Product product;
  final int quantity;

  CartItem({required this.product, required this.quantity});

  double get totalPrice {
    // If quantity reaches piecesPerCarton, use wholesale unit price for the ENTIRE quantity
    if (product.piecesPerCarton > 0 && quantity >= product.piecesPerCarton) {
      return product.pricePerCarton * quantity;
    }
    return product.pricePerUnit * quantity;
  }

  // Breakdown for UI display
  int get cartons =>
      product.piecesPerCarton > 0 ? quantity ~/ product.piecesPerCarton : 0;
  int get units => product.piecesPerCarton > 0
      ? quantity % product.piecesPerCarton
      : quantity;
}

class CartProvider with ChangeNotifier {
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

    _items[product.id] = CartItem(product: product, quantity: quantity);
    notifyListeners();
    _saveToStorage();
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
        'category_id': item.product.categoryId,
        // Optional: Add image_url to cache it too
        'image_url': item.product.imageUrl,
      };
    });
    _storage.saveCart(cartData, user.id);
  }

  void loadFromPrefs() {
    final user = AuthService().currentUser;
    if (user == null) return;

    final cartDataStr = _storage.getCart(user.id);
    if (cartDataStr == null) return;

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
        );
        loadedItems[id] = CartItem(
          product: product,
          quantity: (itemData['quantity'] as num?)?.toInt() ?? 0,
        );
      });

      _items = loadedItems;
      notifyListeners();
    } catch (e) {
      debugPrint("Error loading cart: $e");
    }
  }
}
