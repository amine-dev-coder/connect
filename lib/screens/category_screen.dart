import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/category.dart';
import '../l10n/app_localizations.dart';
import 'product_list_screen.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../services/connectivity_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/product_service.dart';
import '../widgets/cart_total_bar.dart';
import '../models/product.dart';
import '../widgets/product_item.dart';
import 'qr_scanner_screen.dart';

class CategoryScreen extends StatefulWidget {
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

  const CategoryScreen({
    super.key, 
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
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _cacheService = PersistentCacheService();
  final String _cacheKey = 'categories_list';
  static const String _cacheTsKey = 'categories_list_fetched_at';
  static const Duration _cacheTtl = Duration(minutes: 15);
  List<Category> _categories = [];
  List<Product> _searchedProducts = [];
  bool _isLoading = true;
  bool _isSearching = false;
  bool _searchLoading = false;
  bool _isOffline = false;
  String? _errorMessage;
  final _searchController = TextEditingController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _loadFromCacheAndFetch();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _loadFromCacheAndFetch() async {
    bool isCacheFresh = false;
    // 1. Load from cache first
    final cachedData = await _cacheService.getCache(_cacheKey);
    final cachedTsRaw = await _cacheService.getCache(_cacheTsKey);
    if (cachedTsRaw != null) {
      final fetchedAt = DateTime.tryParse(cachedTsRaw.toString());
      if (fetchedAt != null &&
          DateTime.now().toUtc().difference(fetchedAt.toUtc()) < _cacheTtl) {
        isCacheFresh = true;
      }
    }
    if (cachedData != null && mounted) {
      setState(() {
        _categories = (cachedData as List)
            .map((e) => Category.fromJson(e as Map<String, dynamic>))
            .toList();
        _isLoading = false;
      });
    }

    if (isCacheFresh && _categories.isNotEmpty) {
      return;
    }

    // 2. Then check connectivity and fetch from network
    await _checkConnectivityAndFetch();
  }

  Future<void> _checkConnectivityAndFetch() async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      if (mounted) {
        setState(() {
          _isOffline = true;
          _isLoading = false;
        });
      }
      return;
    }
    _fetchCategories();
  }

  Future<void> _fetchCategories({bool force = false}) async {
    try {
      if (mounted && (force || _categories.isEmpty)) {
        setState(() {
          _isLoading = true;
          _errorMessage = null;
          _isOffline = false;
        });
      }
      final data = await _supabase
          .from('categories')
          .select('id, name, image_url')
          .order('id');
      final List<Category> fetchedCategories = (data as List)
          .map((e) => Category.fromJson(e))
          .toList();

      // Save to cache with TTL timestamp
      await _cacheService.setCache(
        _cacheKey,
        fetchedCategories.map((e) => e.toJson()).toList(),
      );
      await _cacheService.setCache(
        _cacheTsKey,
        DateTime.now().toUtc().toIso8601String(),
      );

      if (mounted) {
        setState(() {
          _categories = fetchedCategories;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching categories: $e');
      if (mounted) {
        String message = e.toString();
        if (message.contains('permission denied') || message.contains('403')) {
          message =
              'Security Policy Error: Please ensure database access is permitted.';
        }
        setState(() {
          _errorMessage = message;
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const BrandedAppBar(showBackButton: false, showToggles: false),
      body: Column(
        children: [
          OfflineBanner(
            isCustomer: !widget.isDriverSale && !widget.isPreOrder,
            onReconnect: () => _fetchCategories(force: true),
          ),
          _buildProductSearchUI(),
          Expanded(
            child: _isSearching
                ? _buildSearchResultsUI()
                : RefreshIndicator(
                    onRefresh: () => _fetchCategories(force: true),
                    child: _isLoading && _categories.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : _isOffline && _categories.isEmpty
                        ? _buildOfflineUI()
                        : _errorMessage != null && _categories.isEmpty
                        ? _buildErrorUI()
                        : _categories.isEmpty
                        ? _buildEmptyUI()
                        : _buildGridUI(),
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

  Widget _buildProductSearchUI() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              decoration: InputDecoration(
                hintText: AppLocalizations.of(context)!.searchProductHint,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          _onSearchChanged('');
                        },
                      )
                    : null,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(15)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                filled: true,
                fillColor: Theme.of(
                  context,
                ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(15),
            ),
            child: IconButton(
              icon: const Icon(Icons.qr_code_scanner, color: Colors.white),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => QrScannerScreen(isDriverSale: widget.isDriverSale),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _onSearchChanged(String query) {
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      if (query.isEmpty) {
        if (mounted) {
          setState(() {
            _isSearching = false;
            _searchedProducts = [];
          });
        }
        return;
      }

      if (mounted) {
        setState(() {
          _isSearching = true;
          _searchLoading = true;
        });
      }

      try {
        final results = await ProductService().searchProducts(query, limit: 50);

        if (mounted) {
          setState(() {
            _searchedProducts = results;
            _searchLoading = false;
          });
        }
      } catch (e) {
        debugPrint('Error searching products: $e');
        if (mounted) {
          setState(() => _searchLoading = false);
        }
      }
    });
  }

  Widget _buildSearchResultsUI() {
    if (_searchLoading && _searchedProducts.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_searchedProducts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.search_off, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              Text(
                AppLocalizations.of(context)!.noProducts,
                style: const TextStyle(fontSize: 18, color: Colors.grey),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(top: 8, bottom: 20),
      itemCount: _searchedProducts.length,
      itemBuilder: (context, index) {
        return ProductItem(product: _searchedProducts[index]);
      },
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
            'Mode hors ligne — aucune donnée en cache',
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

  Widget _buildErrorUI() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 60,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              '${AppLocalizations.of(context)!.error}: $_errorMessage',
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: _fetchCategories,
              icon: const Icon(Icons.refresh),
              label: Text(AppLocalizations.of(context)!.retry),
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyUI() {
    return Center(child: Text(AppLocalizations.of(context)!.noCategories));
  }

  Widget _buildGridUI() {
    return Padding(
      padding: const EdgeInsets.all(20.0),
      child: GridView.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 20,
          mainAxisSpacing: 20,
          childAspectRatio: 0.9,
        ),
        itemCount: _categories.length,
        itemBuilder: (context, index) {
          final category = _categories[index];
          return Card(
            clipBehavior: Clip.antiAlias,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: InkWell(
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => ProductListScreen(
                      categoryId: category.id,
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
              child: Stack(
                fit: StackFit.expand,
                children: [
                  category.imageUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: category.imageUrl,
                          fit: BoxFit.cover,
                          placeholder: (context, url) => Container(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            child: const Center(
                              child: CircularProgressIndicator(),
                            ),
                          ),
                          errorWidget: (context, url, error) => Container(
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: 0.05),
                            child: Icon(
                              Icons.category_outlined,
                              color: Theme.of(context).colorScheme.primary,
                              size: 40,
                            ),
                          ),
                        )
                      : Container(
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.05),
                          child: Icon(
                            Icons.category_outlined,
                            color: Theme.of(context).colorScheme.primary,
                            size: 40,
                          ),
                        ),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.7),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 16,
                    left: 12,
                    right: 12,
                    child: Text(
                      category.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
