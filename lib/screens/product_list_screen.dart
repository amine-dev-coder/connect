import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import '../providers/cart_provider.dart';
import '../utils/formatters.dart';
import 'cart_screen.dart';
import '../l10n/app_localizations.dart';
import '../providers/locale_provider.dart';
import '../widgets/branded_app_bar.dart';
import '../services/connectivity_service.dart';
import '../services/persistent_cache_service.dart';
import 'package:cached_network_image/cached_network_image.dart';

class ProductListScreen extends StatefulWidget {
  final int? categoryId;
  final bool isDriverSale;

  const ProductListScreen(
      {super.key, this.categoryId, this.isDriverSale = false});

  @override
  State<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends State<ProductListScreen> {
  final _connectivity = ConnectivityService();
  final _cacheService = PersistentCacheService();
  String get _cacheKey => 'products_list_${widget.categoryId ?? 'all'}';
  List<Product> _products = [];
  List<Product> _filteredProducts = [];
  bool _loading = true;
  bool _isOffline = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadFromCacheAndFetch();
  }

  Future<void> _loadFromCacheAndFetch() async {
    // 1. Load from cache
    final cachedData = await _cacheService.getCache(_cacheKey);
    if (cachedData != null && mounted) {
      setState(() {
        _products = (cachedData as List)
            .map((e) => Product.fromJson(e as Map<String, dynamic>))
            .toList();
        _filteredProducts = _products;
        _loading = false;
      });
    }

    // 2. Fetch from network
    await _checkConnectivityAndFetch();
  }

  Future<void> _checkConnectivityAndFetch() async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      if (mounted) {
        setState(() {
          _isOffline = true;
          _loading = false;
        });
      }
      return;
    }
    _fetchProducts();
  }

  void _filterProducts(String query) {
    if (_products.isEmpty) return;
    final filtered = _products.where((product) {
      final name = product.name.toLowerCase();
      return name.contains(query.toLowerCase());
    }).toList();

    setState(() {
      _filteredProducts = filtered;
    });
  }

  Future<void> _fetchProducts() async {
    try {
      if (mounted) {
        setState(() {
          _loading = true;
          _isOffline = false;
        });
      }
      var query = Supabase.instance.client.from('products').select();

      if (widget.categoryId != null) {
        query = query.eq('category_id', widget.categoryId!);
      }

      final data = await query.order('created_at', ascending: false);

      final List<Product> fetchedProducts =
          List<Map<String, dynamic>>.from(data)
              .map((item) => Product.fromJson(item))
              .toList();

      // Save to cache
      await _cacheService.setCache(
          _cacheKey, fetchedProducts.map((e) => e.toJson()).toList());

      if (mounted) {
        setState(() {
          _products = fetchedProducts;
          _filteredProducts = _products;
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching products: $e');
      if (mounted) {
        setState(() => _loading = false);
        String message = e.toString();
        if (message.contains('permission denied') || message.contains('403')) {
          message =
              'Security Policy Error: Please ensure database access is permitted.';
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('${AppLocalizations.of(context)!.error}: $message')));
      }
    }
  }

  Future<void> _signOut() async {
    await Supabase.instance.client.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrandedAppBar(
        showBackButton: true,
        showToggles: false,
        centerTitle: false,
        title: TextField(
          controller: _searchController,
          decoration: InputDecoration(
            hintText: AppLocalizations.of(context)!.searchProduct,
            border: InputBorder.none,
            hintStyle: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          onChanged: _filterProducts,
        ),
        actions: [
          Consumer<CartProvider>(
            builder: (ctx, cart, ch) => Badge(
              label: Text(cart.itemCount.toString()),
              isLabelVisible: cart.itemCount > 0,
              child: IconButton(
                icon: const Icon(Icons.shopping_cart),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                        builder: (ctx) =>
                            CartScreen(isDriverSale: widget.isDriverSale)),
                  );
                },
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: _fetchProducts,
              child: _loading && _products.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : _isOffline && _products.isEmpty
                      ? _buildOfflineUI()
                      : _filteredProducts.isEmpty
                          ? Center(
                              child: Text(
                                  AppLocalizations.of(context)!.noProducts))
                          : ListView.builder(
                              itemCount: _filteredProducts.length,
                              itemBuilder: (context, index) {
                                return ProductItem(
                                    product: _filteredProducts[index]);
                              },
                            ),
            ),
          ),
          CartTotalBar(isDriverSale: widget.isDriverSale),
        ],
      ),
    );
  }

  Widget _buildOfflineUI() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.wifi_off, size: 64, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            AppLocalizations.of(context)!.error,
            style: const TextStyle(fontSize: 18, color: Colors.grey),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: _checkConnectivityAndFetch,
            child: Text(AppLocalizations.of(context)!.retry),
          ),
        ],
      ),
    );
  }
}

class ProductItem extends StatefulWidget {
  final Product product;

  const ProductItem({super.key, required this.product});

  @override
  State<ProductItem> createState() => _ProductItemState();
}

class _ProductItemState extends State<ProductItem> {
  final _quantityController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final cart = Provider.of<CartProvider>(context, listen: false);
      if (cart.items.containsKey(widget.product.id)) {
        _quantityController.text =
            cart.items[widget.product.id]!.quantity.toString();
      }
    });
  }

  @override
  void dispose() {
    _quantityController.dispose();
    super.dispose();
  }

  void _updateQuantity(String value) {
    if (value.isEmpty) return;
    final qty = int.tryParse(value);
    if (qty != null && qty >= 0) {
      Provider.of<CartProvider>(context, listen: false)
          .addItem(widget.product, qty);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = Provider.of<CartProvider>(context);
    final inCart = cart.items.containsKey(widget.product.id);
    if (inCart &&
        _quantityController.text !=
            cart.items[widget.product.id]!.quantity.toString()) {
      _quantityController.text =
          cart.items[widget.product.id]!.quantity.toString();
    } else if (!inCart &&
        _quantityController.text.isNotEmpty &&
        _quantityController.text != "0") {
      _quantityController.clear();
    }

    return Card(
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant.withOpacity(0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 60,
                  height: 60,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: widget.product.imageUrl != null &&
                          widget.product.imageUrl!.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: widget.product.imageUrl!,
                          fit: BoxFit.cover,
                          placeholder: (context, url) => const Center(
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          errorWidget: (context, url, error) => const Icon(
                              Icons.inventory_2_outlined,
                              color: Colors.grey),
                        )
                      : Icon(
                          Icons.inventory_2_outlined,
                          color: Theme.of(context).colorScheme.primary,
                          size: 32,
                        ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.product.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        AppLocalizations.of(context)!
                            .coulissage(widget.product.piecesPerCarton),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        AppLocalizations.of(context)!.retailPrice(
                          formatCurrency(widget.product.pricePerUnit),
                        ),
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        AppLocalizations.of(context)!.wholesalePrice(
                          formatCurrency(widget.product.pricePerCarton),
                        ),
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 120,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceVariant
                        .withOpacity(0.3),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: TextField(
                    controller: _quantityController,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                    decoration: InputDecoration(
                      hintText: '0',
                      border: InputBorder.none,
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onChanged: _updateQuantity,
                  ),
                ),
              ],
            ),
            if (widget.product.piecesPerCarton > 0 &&
                widget.product.pricePerCarton <
                    (widget.product.pricePerUnit *
                        widget.product.piecesPerCarton))
              Padding(
                padding: const EdgeInsets.only(top: 12.0),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.stars, color: Colors.orange, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          AppLocalizations.of(context)!
                              .bestPriceAlert(widget.product.piecesPerCarton),
                          style: const TextStyle(
                            color: Colors.orange,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
          ],
        ),
      ),
    );
  }
}

class CartTotalBar extends StatelessWidget {
  final bool isDriverSale;

  const CartTotalBar({super.key, this.isDriverSale = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 20,
            offset: const Offset(0, -10),
          ),
        ],
      ),
      child: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppLocalizations.of(context)!.total,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Consumer<CartProvider>(
                    builder: (ctx, cart, _) => Text(
                      formatCurrency(cart.totalAmount),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                      builder: (ctx) => CartScreen(isDriverSale: isDriverSale)),
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
              ),
              child: Row(
                children: [
                  const Icon(Icons.shopping_cart_outlined),
                  const SizedBox(width: 8),
                  Text(
                    AppLocalizations.of(context)!.cart,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
