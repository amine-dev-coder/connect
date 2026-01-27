import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/category.dart';
import '../l10n/app_localizations.dart';
import 'product_list_screen.dart';
import '../widgets/branded_app_bar.dart';
import '../services/connectivity_service.dart';
import '../services/persistent_cache_service.dart';

class CategoryScreen extends StatefulWidget {
  final bool isDriverSale;

  const CategoryScreen({super.key, this.isDriverSale = false});

  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();
  final _cacheService = PersistentCacheService();
  final String _cacheKey = 'categories_list';
  List<Category> _categories = [];
  bool _isLoading = true;
  bool _isOffline = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadFromCacheAndFetch();
  }

  Future<void> _loadFromCacheAndFetch() async {
    // 1. Load from cache first
    final cachedData = await _cacheService.getCache(_cacheKey);
    if (cachedData != null && mounted) {
      setState(() {
        _categories = (cachedData as List)
            .map((e) => Category.fromJson(e as Map<String, dynamic>))
            .toList();
        _isLoading = false;
      });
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

  Future<void> _fetchCategories() async {
    try {
      if (mounted) {
        setState(() {
          _isLoading = true;
          _errorMessage = null;
          _isOffline = false;
        });
      }
      final data = await _supabase.from('categories').select().order('id');
      final List<Category> fetchedCategories =
          (data as List).map((e) => Category.fromJson(e)).toList();

      // Save to cache
      await _cacheService.setCache(
          _cacheKey, fetchedCategories.map((e) => e.toJson()).toList());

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
      appBar: const BrandedAppBar(
        showBackButton: false,
        showToggles: false,
      ),
      body: RefreshIndicator(
        onRefresh: _fetchCategories,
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

  Widget _buildErrorUI() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline,
                size: 60, color: Theme.of(context).colorScheme.error),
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
                color: Theme.of(context)
                    .colorScheme
                    .outlineVariant
                    .withOpacity(0.5),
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
                            color: Theme.of(context).colorScheme.surfaceVariant,
                            child: const Center(
                                child: CircularProgressIndicator()),
                          ),
                          errorWidget: (context, url, error) =>
                              const Icon(Icons.error),
                        )
                      : Container(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.05),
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
                          Colors.black.withOpacity(0.7),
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
