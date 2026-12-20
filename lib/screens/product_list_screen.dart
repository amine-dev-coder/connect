import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/product.dart';
import '../providers/cart_provider.dart';
import 'cart_screen.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../services/connectivity_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/product_service.dart';
import '../widgets/cart_total_bar.dart';
import '../widgets/product_item.dart';

class ProductListScreen extends StatefulWidget {
  final int? categoryId;
  final bool isDriverSale;
  final bool isPreOrder;
  final String? preOrderType;
  final String? existingPreOrderId;
  final DateTime? existingPreOrderValidUntil;
  final String? initialCustomerId;
  final String? initialCustomerName;
  final String? initialCustomerPhone;
  final double? existingPreOrderDiscount;
  final String? existingPreOrderNotes;
  final String? existingPreOrderStatus;

  const ProductListScreen({
    super.key, 
    this.categoryId, 
    this.isDriverSale = false,
    this.isPreOrder = false,
    this.preOrderType,
    this.existingPreOrderId,
    this.existingPreOrderValidUntil,
    this.initialCustomerId,
    this.initialCustomerName,
    this.initialCustomerPhone,
    this.existingPreOrderDiscount,
    this.existingPreOrderNotes,
    this.existingPreOrderStatus,
  });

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
  final ScrollController _scrollController = ScrollController();
  
  int _offset = 0;
  final int _limit = 20;
  bool _hasMore = true;
  bool _isFetchingMore = false;
  bool _isSearching = false;
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadFromCacheAndFetch();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
      if (!_loading && !_isFetchingMore && _hasMore) {
        _fetchMoreProducts();
      }
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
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
    _searchDebounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      if (mounted) {
        setState(() {
          _isSearching = false;
          _filteredProducts = _products;
        });
      }
      return;
    }

    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      setState(() => _isSearching = true);
      try {
        final results = await ProductService().searchProducts(
          trimmed,
          categoryId: widget.categoryId,
          limit: 50,
        );
        if (!mounted) return;
        setState(() {
          _filteredProducts = results;
          _isSearching = false;
        });
      } catch (e) {
        debugPrint('ProductList search error: $e');
        if (mounted) {
          setState(() => _isSearching = false);
        }
      }
    });
  }

  Future<void> _fetchProducts() async {
    try {
      if (mounted) {
        setState(() {
          _loading = true;
          _isOffline = false;
          _offset = 0;
        });
      }
      
      final fetchedProducts = await ProductService().getProducts(
        categoryId: widget.categoryId,
        limit: _limit,
        offset: _offset,
      );

      // Save to cache (only first page usually)
      await _cacheService.setCache(
          _cacheKey, fetchedProducts.map((e) => e.toJson()).toList());

      if (mounted) {
        setState(() {
          _products = fetchedProducts;
          _filteredProducts = _products;
          _offset += fetchedProducts.length;
          _hasMore = fetchedProducts.length == _limit;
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

  Future<void> _fetchMoreProducts() async {
    if (!mounted) return;
    setState(() => _isFetchingMore = true);
    try {
      final fetchedProducts = await ProductService().getProducts(
        categoryId: widget.categoryId,
        limit: _limit,
        offset: _offset,
      );

      if (mounted) {
        setState(() {
          _products.addAll(fetchedProducts);
          // If search is active, we should re-filter, but for simplicity, we just assign.
          _filteredProducts = _products;
          _offset += fetchedProducts.length;
          _hasMore = fetchedProducts.length == _limit;
          _isFetchingMore = false;
        });
        
        // Re-apply search filter
        if (_searchController.text.isNotEmpty && !_isSearching) {
          _filterProducts(_searchController.text);
        }
      }
    } catch (e) {
      if (mounted) setState(() => _isFetchingMore = false);
    }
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
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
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
                        builder: (ctx) => CartScreen(
                          isDriverSale: widget.isDriverSale,
                          isPreOrder: widget.isPreOrder,
                          preOrderType: widget.preOrderType,
                          existingPreOrderId: widget.existingPreOrderId,
                          existingPreOrderValidUntil: widget.existingPreOrderValidUntil,
                          initialCustomerId: widget.initialCustomerId,
                          initialCustomerName: widget.initialCustomerName,
                          initialCustomerPhone: widget.initialCustomerPhone,
                          existingPreOrderDiscount: widget.existingPreOrderDiscount,
                          existingPreOrderNotes: widget.existingPreOrderNotes,
                          existingPreOrderStatus: widget.existingPreOrderStatus,
                        ),
                      ),
                    );
                  },
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(
            isCustomer: !widget.isDriverSale && !widget.isPreOrder,
            onReconnect: _checkConnectivityAndFetch,
          ),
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
                              controller: _scrollController,
                              itemCount: _filteredProducts.length + (_isFetchingMore ? 1 : 0),
                              itemBuilder: (context, index) {
                                if (index == _filteredProducts.length) {
                                  return const Padding(
                                    padding: EdgeInsets.all(16.0),
                                    child: Center(child: CircularProgressIndicator()),
                                  );
                                }
                                return ProductItem(
                                    product: _filteredProducts[index]);
                              },
                            ),
            ),
          ),
          CartTotalBar(
            isDriverSale: widget.isDriverSale,
            isPreOrder: widget.isPreOrder,
            preOrderType: widget.preOrderType,
            existingPreOrderId: widget.existingPreOrderId,
            existingPreOrderValidUntil: widget.existingPreOrderValidUntil,
            initialCustomerId: widget.initialCustomerId,
            initialCustomerName: widget.initialCustomerName,
            initialCustomerPhone: widget.initialCustomerPhone,
            existingPreOrderDiscount: widget.existingPreOrderDiscount,
            existingPreOrderNotes: widget.existingPreOrderNotes,
            existingPreOrderStatus: widget.existingPreOrderStatus,
          ),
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
          const Text(
            'Mode hors ligne — aucun produit en cache',
            style: TextStyle(fontSize: 16, color: Colors.grey),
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

