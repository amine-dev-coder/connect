import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../models/product.dart';
import '../services/product_service.dart';
import '../services/stock_service.dart';
import '../services/connectivity_service.dart';
import '../utils/formatters.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import 'product_form_screen.dart';

enum _StockFilter { all, inStock, lowStock, outOfStock, deficit, archived }

class StockScreen extends StatefulWidget {
  final bool isAdmin;

  const StockScreen({super.key, required this.isAdmin});

  @override
  State<StockScreen> createState() => _StockScreenState();
}

class _StockScreenState extends State<StockScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);
  static const Color _deficitRed = Color(0xFF991B1B);

  final StockService _stockService = StockService();
  final ProductService _productService = ProductService();
  final TextEditingController _searchController = TextEditingController();

  List<Product> _products = [];
  List<Product> _filteredProducts = [];
  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  bool _isFromCache = false;
  String? _errorMessage;
  String _searchQuery = '';
  _StockFilter _activeFilter = _StockFilter.all;

  int _activeCount = 0;
  int _inStockCount = 0;
  int _lowStockCount = 0;
  int _outOfStockCount = 0;
  int _deficitCount = 0;
  int _archivedCount = 0;
  double _totalValuation = 0.0;

  @override
  void initState() {
    super.initState();
    _fetchStock();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _formatQty(num value) {
    if (value == value.toInt()) {
      return value.toInt().toString();
    }
    return value.toStringAsFixed(2);
  }

  void _recomputeSummary(List<Product> source) {
    int active = 0;
    int inStock = 0;
    int low = 0;
    int out = 0;
    int deficit = 0;
    int archived = 0;
    double valuation = 0.0;

    for (final p in source) {
      if (!(p.isActive ?? true)) {
        archived++;
        continue;
      }
      active++;
      final qty = p.effectiveStock;
      final min = p.effectiveMinStock;
      if (qty < 0) {
        deficit++;
      } else if (qty == 0) {
        out++;
      } else {
        inStock++;
        if (qty <= min) {
          low++;
        }
        if (widget.isAdmin) {
          valuation += qty * (p.buyingPrice ?? 0.0);
        }
      }
    }

    _activeCount = active;
    _inStockCount = inStock;
    _lowStockCount = low;
    _outOfStockCount = out;
    _deficitCount = deficit;
    _archivedCount = archived;
    _totalValuation = valuation;
  }

  void _applyFilters() {
    Iterable<Product> list = _products;

    switch (_activeFilter) {
      case _StockFilter.archived:
        list = list.where((p) => !(p.isActive ?? true));
        break;
      case _StockFilter.inStock:
        list = list.where((p) => (p.isActive ?? true) && p.effectiveStock > 0);
        break;
      case _StockFilter.lowStock:
        list = list.where((p) => (p.isActive ?? true) && p.isLowStock);
        break;
      case _StockFilter.outOfStock:
        list = list.where((p) => (p.isActive ?? true) && p.effectiveStock == 0);
        break;
      case _StockFilter.deficit:
        list = list.where((p) => (p.isActive ?? true) && p.effectiveStock < 0);
        break;
      case _StockFilter.all:
        list = list.where((p) => p.isActive ?? true);
        break;
    }

    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      list = list.where((p) {
        final nameMatch = p.name.toLowerCase().contains(q);
        final refMatch = p.reference?.toLowerCase().contains(q) ?? false;
        final brandMatch = p.brand?.toLowerCase().contains(q) ?? false;
        final barcodeMatch = p.barcode?.toLowerCase().contains(q) ?? false;
        return nameMatch || refMatch || brandMatch || barcodeMatch;
      });
    }

    _filteredProducts = list.toList();
  }

  Future<void> _fetchStock({bool forceFull = false}) async {
    final cached = await _stockService.getCachedProducts(
      isAdmin: widget.isAdmin,
      includeArchived: widget.isAdmin,
    );
    if (cached.isNotEmpty && mounted) {
      setState(() {
        _products = cached;
        _recomputeSummary(cached);
        _applyFilters();
        _hasLoadedOnce = true;
        _isFromCache = true;
        _isLoading = false;
        _errorMessage = null;
      });
    } else if (mounted) {
      setState(() {
        _isLoading = !_hasLoadedOnce;
        _errorMessage = null;
      });
    }

    try {
      final result = await _stockService.getStockProducts(
        isAdmin: widget.isAdmin,
        includeArchived: widget.isAdmin,
        forceFull: forceFull,
      );
      if (!mounted) return;
      setState(() {
        _products = result.products;
        _recomputeSummary(result.products);
        _applyFilters();
        _isFromCache = result.isFromCache;
        _hasLoadedOnce = true;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        if (!_hasLoadedOnce) {
          _errorMessage = e.toString().replaceFirst('Exception: ', '');
        }
      });
    }
  }

  Future<void> _showAdjustmentSheet(Product product) async {
    if (!widget.isAdmin) return;

    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connexion internet requise pour ajuster le stock.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;

    final bool? adjusted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _StockAdjustmentSheet(
        product: product,
        stockService: _stockService,
      ),
    );

    if (adjusted == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Stock ajusté avec succès.'),
          backgroundColor: _emerald600,
        ),
      );
      await _fetchStock();
    }
  }

  Future<void> _openProductForm([Product? product]) async {
    if (!widget.isAdmin) return;
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connexion Internet requise pour gérer les produits.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;

    final res = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProductFormScreen(
          product: product,
          onAdjustStock:
              product != null ? () => _showAdjustmentSheet(product) : null,
        ),
      ),
    );

    if (res != null && mounted) {
      await _fetchStock(forceFull: true);
    }
  }

  Future<void> _archiveOrDeleteProduct(Product product) async {
    if (!widget.isAdmin) return;
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connexion Internet requise pour archiver/supprimer.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Archiver ou supprimer ?'),
        content: Text(
          'Voulez-vous archiver "${product.name}" (ou supprimer définitivement s\'il n\'a aucun historique) ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _crimson600,
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final msg = await _productService.safeDeleteOrArchiveProduct(
        product.id,
        hardDelete: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: _emerald600),
      );
      await _fetchStock(forceFull: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: _crimson600,
        ),
      );
    }
  }

  Future<void> _reactivateProduct(Product product) async {
    if (!widget.isAdmin) return;
    try {
      await _productService.reactivateProduct(product.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('"${product.name}" réactivé avec succès.'),
          backgroundColor: _emerald600,
        ),
      );
      await _fetchStock(forceFull: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: _crimson600,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: BrandedAppBar(
        title: Text(
          widget.isAdmin ? 'Stock & Produits' : l10n.stockAndInventory,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        showToggles: false,
      ),
      floatingActionButton: widget.isAdmin
          ? FloatingActionButton.extended(
              onPressed: () => _openProductForm(),
              backgroundColor: _slate900,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_rounded),
              label: const Text(
                'Nouveau produit',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            )
          : null,
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: widget.isAdmin,
            onReconnect: () => _fetchStock(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: _buildSummaryBanner(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: _buildSearchBar(isDark),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: _buildFilterChips(isDark),
          ),
          if (_errorMessage != null && !_hasLoadedOnce)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFECACA)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline, color: _crimson600, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(
                            color: _crimson600, fontSize: 12.5),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _fetchStock(forceFull: true),
                      child: const Text('Réessayer'),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: _isLoading && !_hasLoadedOnce
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: () => _fetchStock(),
                    child: _filteredProducts.isEmpty
                        ? ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              const SizedBox(height: 64),
                              Center(
                                child: Column(
                                  children: [
                                    Icon(Icons.inventory_2_outlined,
                                        size: 56, color: Colors.grey[400]),
                                    const SizedBox(height: 12),
                                    Text(
                                      'Aucun produit correspondant',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: isDark
                                            ? Colors.white60
                                            : const Color(0xFF64748B),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
                            itemCount: _filteredProducts.length,
                            itemBuilder: (context, index) => _buildProductCard(
                              _filteredProducts[index],
                              isDark,
                            ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryBanner() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_slate900, _slate800],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.inventory_2_rounded,
                  color: Color(0xFF93C5FD), size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.isAdmin
                      ? 'ÉTAT DU STOCK • VALORISATION CATALOGUE'
                      : 'DISPONIBILITÉ DU STOCK',
                  style: const TextStyle(
                    color: Color(0xFFCBD5E1),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: (_isFromCache ? Colors.amber : _emerald600)
                      .withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  _isFromCache ? 'Cache' : 'Synchronisé',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: _isFromCache
                        ? const Color(0xFFFCD34D)
                        : const Color(0xFF6EE7B7),
                  ),
                ),
              ),
            ],
          ),
          if (widget.isAdmin) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                formatCurrency(_totalValuation),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              _buildStatPill('Total', _products.length, Colors.white),
              const SizedBox(width: 6),
              _buildStatPill('Dispo', _inStockCount, const Color(0xFF6EE7B7)),
              const SizedBox(width: 6),
              _buildStatPill('Rupture', _outOfStockCount, const Color(0xFFFCA5A5)),
              const SizedBox(width: 6),
              _buildStatPill('Déficit', _deficitCount, const Color(0xFFFCD34D)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatPill(String label, int count, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: TextStyle(
                color: color,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar(bool isDark) {
    return TextField(
      controller: _searchController,
      decoration: InputDecoration(
        hintText: 'Rechercher nom, réf., marque ou code-barres...',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _searchQuery.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () {
                  _searchController.clear();
                  setState(() {
                    _searchQuery = '';
                    _applyFilters();
                  });
                },
              )
            : null,
        filled: true,
        fillColor: isDark ? const Color(0xFF1E293B) : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
          ),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      onChanged: (val) {
        setState(() {
          _searchQuery = val;
          _applyFilters();
        });
      },
    );
  }

  Widget _buildFilterChips(bool isDark) {
    final items = [
      (_StockFilter.all, 'Tous ($_activeCount)'),
      (_StockFilter.inStock, 'En stock ($_inStockCount)'),
      (_StockFilter.lowStock, 'Faible ($_lowStockCount)'),
      (_StockFilter.outOfStock, 'Ruptures ($_outOfStockCount)'),
      (_StockFilter.deficit, 'Déficits ($_deficitCount)'),
      if (widget.isAdmin) (_StockFilter.archived, 'Archivés ($_archivedCount)'),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: items.map((entry) {
          final filter = entry.$1;
          final label = entry.$2;
          final selected = _activeFilter == filter;
          final isDeficitChip = filter == _StockFilter.deficit && _deficitCount > 0;
          final activeBg = isDeficitChip ? _crimson600 : _indigo600;

          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected
                      ? Colors.white
                      : (isDeficitChip
                          ? _crimson600
                          : (isDark ? Colors.white70 : _slate800)),
                ),
              ),
              selected: selected,
              selectedColor: activeBg,
              backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
              showCheckmark: false,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: selected
                      ? activeBg
                      : (isDeficitChip
                          ? _crimson600.withValues(alpha: 0.45)
                          : (isDark
                              ? Colors.white12
                              : const Color(0xFFE2E8F0))),
                ),
              ),
              onSelected: (_) {
                setState(() {
                  _activeFilter = filter;
                  _applyFilters();
                });
              },
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildProductCard(Product product, bool isDark) {
    final isArchived = !(product.isActive ?? true);
    final stock = product.effectiveStock;
    final minStock = product.effectiveMinStock;

    final Color accent;
    final String statusLabel;
    if (isArchived) {
      accent = const Color(0xFF64748B);
      statusLabel = 'Archivé';
    } else if (stock < 0) {
      accent = _deficitRed;
      statusLabel = 'Déficit';
    } else if (stock == 0) {
      accent = _crimson600;
      statusLabel = 'Rupture';
    } else if (stock <= minStock) {
      accent = _amber600;
      statusLabel = 'Faible';
    } else {
      accent = _emerald600;
      statusLabel = 'Dispo';
    }

    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final borderColor = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final mutedColor = isDark ? Colors.white60 : const Color(0xFF64748B);

    final metaParts = <String>[
      if (product.brand != null && product.brand!.trim().isNotEmpty)
        product.brand!.trim(),
      if (product.reference != null && product.reference!.trim().isNotEmpty)
        'Réf: ${product.reference!.trim()}',
      if (product.barcode != null && product.barcode!.trim().isNotEmpty)
        product.barcode!.trim(),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Row(
          children: [
            Container(width: 4, color: accent),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Container(
                      width: 68,
                      padding: const EdgeInsets.symmetric(
                          vertical: 8, horizontal: 6),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _formatQty(stock),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: accent,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            product.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: isDark ? Colors.white : _slate900,
                            ),
                          ),
                          if (metaParts.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              metaParts.join('  •  '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: mutedColor),
                            ),
                          ],
                          const SizedBox(height: 5),
                          if (widget.isAdmin)
                            Text(
                              'Achat: ${formatCurrency(product.buyingPrice ?? 0)}  |  Détail: ${formatCurrency(product.pricePerUnit)}  |  Seuil: $minStock',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: mutedColor,
                              ),
                            )
                          else
                            Text(
                              'Détail: ${formatCurrency(product.pricePerUnit)}  |  Gros: ${formatCurrency(product.pricePerCarton)} (${product.piecesPerCarton} pcs)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: mutedColor,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (widget.isAdmin) ...[
                      const SizedBox(width: 6),
                      if (isArchived) ...[
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Réactiver',
                              onPressed: () => _reactivateProduct(product),
                              icon: const Icon(
                                Icons.restore_rounded,
                                color: _emerald600,
                                size: 20,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                            IconButton(
                              tooltip: 'Modifier',
                              onPressed: () => _openProductForm(product),
                              icon: const Icon(
                                Icons.edit_outlined,
                                color: _indigo600,
                                size: 19,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ] else ...[
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkWell(
                              onTap: () => _showAdjustmentSheet(product),
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: _indigo600.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.tune_rounded,
                                      color: _indigo600,
                                      size: 14,
                                    ),
                                    SizedBox(width: 3),
                                    Text(
                                      'FIFO',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: _indigo600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Modifier',
                                  onPressed: () => _openProductForm(product),
                                  icon: Icon(
                                    Icons.edit_outlined,
                                    color: isDark ? Colors.white70 : _slate800,
                                    size: 18,
                                  ),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Archiver / Supprimer',
                                  onPressed: () =>
                                      _archiveOrDeleteProduct(product),
                                  icon: const Icon(
                                    Icons.archive_outlined,
                                    color: _crimson600,
                                    size: 18,
                                  ),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StockAdjustmentSheet extends StatefulWidget {
  final Product product;
  final StockService stockService;

  const _StockAdjustmentSheet({
    required this.product,
    required this.stockService,
  });

  @override
  State<_StockAdjustmentSheet> createState() => _StockAdjustmentSheetState();
}

class _StockAdjustmentSheetState extends State<_StockAdjustmentSheet> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  static const List<String> _quickReasons = [
    'Comptage inventaire',
    'Casse / Perte',
    'Surplus trouvé',
    'Régularisation FIFO',
  ];

  late final TextEditingController _qtyController;
  late final TextEditingController _reasonController;
  late final TextEditingController _costController;

  bool _isPositive = true;
  bool _isSubmitting = false;
  bool _costEdited = false;
  bool _isHistoryTab = false;
  bool _isLoadingContext = true;
  bool _didCancelAny = false;
  String? _inlineError;
  List<StockAdjustmentHistoryItem> _historyItems = const [];

  @override
  void initState() {
    super.initState();
    _qtyController = TextEditingController();
    _reasonController = TextEditingController();
    final double bp = widget.product.buyingPrice ?? 0;
    _costController = TextEditingController(
      text: bp > 0 ? bp.toStringAsFixed(2) : '',
    );
    _loadFifoContext();
  }

  Future<void> _loadFifoContext() async {
    final double bp = widget.product.buyingPrice ?? 0;
    final ctx = await widget.stockService.getAdjustmentContext(
      productId: widget.product.id,
      fallbackBuyingPrice: bp,
    );
    if (!mounted) return;
    setState(() {
      _isLoadingContext = false;
      _historyItems = ctx.recentAdjustments;
      if (!_costEdited && ctx.fifoAvgCost > 0) {
        _costController.text = ctx.fifoAvgCost.toStringAsFixed(2);
      }
    });
  }

  Future<void> _cancelHistoryItem(StockAdjustmentHistoryItem item) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        title: Text('Annuler ${item.docRef} ?'),
        content: const Text(
          'Les lots FIFO et le stock physique seront restaurés (bloqué si les unités ajoutées ont déjà été vendues).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Non'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _crimson600,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dlgCtx, true),
            child: const Text('Annuler l\'ajustement'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isSubmitting = true;
      _inlineError = null;
    });

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) {
        throw Exception('Session expirée. Veuillez vous reconnecter.');
      }
      await widget.stockService.cancelStockAdjustment(
        transactionId: item.txId,
        userId: user.id,
      );
      _didCancelAny = true;
      await _loadFifoContext();
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _inlineError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  void dispose() {
    _qtyController.dispose();
    _reasonController.dispose();
    _costController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final int currentStock = widget.product.effectiveStock.toInt();
    final int qty = int.tryParse(_qtyController.text.trim()) ?? 0;
    final String reason = _reasonController.text.trim();
    final double? parsedCost = double.tryParse(
      _costController.text.trim().replaceAll(',', '.'),
    );

    if (qty <= 0) {
      setState(() => _inlineError = 'La quantité doit être supérieure à zéro.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _inlineError = 'Le motif est obligatoire.');
      return;
    }
    if (!_isPositive && qty > currentStock) {
      setState(
        () => _inlineError =
            'Impossible de déduire $qty u (stock disponible : $currentStock u).',
      );
      return;
    }

    final double cleanCost = _isPositive ? (parsedCost ?? 0.0) : 0.0;
    if (_isPositive && cleanCost < 0) {
      setState(
          () => _inlineError = 'Le coût unitaire ne peut pas être négatif.');
      return;
    }

    if (_isPositive && cleanCost == 0) {
      final bool? zeroConfirmed = await showDialog<bool>(
        context: context,
        builder: (dlgCtx) => AlertDialog(
          title: const Text('Coût unitaire à 0 DA'),
          content: const Text(
            'Cela enregistrera un lot gratuit et faussera la valorisation FIFO. Continuer quand même ?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dlgCtx, false),
              child: const Text('Corriger'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _amber600,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dlgCtx, true),
              child: const Text('Continuer'),
            ),
          ],
        ),
      );
      if (zeroConfirmed != true || !mounted) return;
    }

    setState(() {
      _isSubmitting = true;
      _inlineError = null;
    });

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) {
        throw Exception('Session expirée. Veuillez vous reconnecter.');
      }

      await widget.stockService.adjustStock(
        productId: widget.product.id,
        adjustmentQty: _isPositive ? qty.toDouble() : -qty.toDouble(),
        unitCost: cleanCost,
        reason: reason,
        driverId: user.id,
      );

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _inlineError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF161B22) : Colors.white;
    final int currentStock = widget.product.effectiveStock.toInt();
    final int qty = int.tryParse(_qtyController.text.trim()) ?? 0;
    final int delta = _isPositive ? qty : -qty;
    final int newStock = currentStock + delta;
    final double? unitCost = double.tryParse(
      _costController.text.trim().replaceAll(',', '.'),
    );
    final bool isZeroCostWarning =
        _isPositive && qty > 0 && (unitCost == null || unitCost <= 0);
    final bool hasDeficitAbsorbWarning =
        _isPositive && currentStock < 0 && qty > 0;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Ajuster le Stock (FIFO)',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: isDark ? Colors.white : _slate900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.product.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _indigo600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () =>
                        setState(() => _isHistoryTab = !_isHistoryTab),
                    child: Text(
                      _isHistoryTab
                          ? '← Ajuster'
                          : 'Historique (${_historyItems.length})',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _indigo600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              if (_isHistoryTab) ...[
                if (_isLoadingContext)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_historyItems.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        'Aucun ajustement #AJU enregistré pour ce produit.',
                        style: TextStyle(
                          fontSize: 13,
                          color: isDark ? Colors.white60 : const Color(0xFF64748B),
                        ),
                      ),
                    ),
                  )
                else
                  ..._historyItems.map((item) {
                    final bool isIn = item.direction == 'IN';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF1E293B)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${item.docRef}  •  ${isIn ? '+' : '-'}${item.rawQty} u  (${formatCurrency(item.fifoCost)})${item.isCancelled ? ' [Annulé]' : ''}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    decoration: item.isCancelled
                                        ? TextDecoration.lineThrough
                                        : null,
                                    color: item.isCancelled
                                        ? Colors.grey
                                        : (isIn ? _emerald600 : _crimson600),
                                  ),
                                ),
                                if (item.notes.isNotEmpty)
                                  Text(
                                    item.notes,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark
                                          ? Colors.white70
                                          : const Color(0xFF475569),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (!item.isCancelled)
                            TextButton(
                              onPressed: _isSubmitting
                                  ? null
                                  : () => _cancelHistoryItem(item),
                              child: const Text(
                                'Annuler',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: _crimson600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                if (_inlineError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _inlineError!,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _crimson600,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: _isSubmitting
                        ? null
                        : () => Navigator.pop(context, _didCancelAny),
                    child: const Text('Fermer'),
                  ),
                ),
              ] else ...[

              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E293B)
                      : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Stock actuel',
                          style: TextStyle(
                              fontSize: 11, color: Color(0xFF64748B)),
                        ),
                        Text(
                          '$currentStock u',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: currentStock <= 0
                                ? _crimson600
                                : _emerald600,
                          ),
                        ),
                      ],
                    ),
                    const Icon(Icons.arrow_forward_rounded,
                        color: Color(0xFF94A3B8)),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Text(
                          'Nouveau stock',
                          style: TextStyle(
                              fontSize: 11, color: Color(0xFF64748B)),
                        ),
                        Text(
                          '$newStock u',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color:
                                newStock <= 0 ? _crimson600 : _indigo600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              Row(
                children: [
                  Expanded(
                    child: _buildDirectionPill(
                      label: 'Entrée (+)',
                      icon: Icons.add_circle_outline,
                      selected: _isPositive,
                      activeColor: _emerald600,
                      isDark: isDark,
                      onTap: () => setState(() {
                        _isPositive = true;
                        _inlineError = null;
                      }),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildDirectionPill(
                      label: 'Sortie (−)',
                      icon: Icons.remove_circle_outline,
                      selected: !_isPositive,
                      activeColor: _crimson600,
                      isDark: isDark,
                      onTap: () => setState(() {
                        _isPositive = false;
                        _inlineError = null;
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _qtyController,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      decoration: InputDecoration(
                        labelText: 'Quantité (entier)',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onChanged: (_) => setState(() => _inlineError = null),
                    ),
                  ),
                  if (_isPositive) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _costController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(
                          labelText: 'Coût unitaire (DA)',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onChanged: (_) => setState(() {
                          _costEdited = true;
                          _inlineError = null;
                        }),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),

              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _quickReasons.map((r) {
                  return ActionChip(
                    label: Text(r, style: const TextStyle(fontSize: 11)),
                    onPressed: () {
                      _reasonController.text = r;
                      setState(() => _inlineError = null);
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),

              TextField(
                controller: _reasonController,
                decoration: InputDecoration(
                  labelText: 'Motif obligatoire',
                  hintText: 'Ex: Comptage inventaire, Casse...',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onChanged: (_) => setState(() => _inlineError = null),
              ),

              if (hasDeficitAbsorbWarning) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFBEB),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFDE68A)),
                  ),
                  child: Text(
                    'Déficit FIFO actif (${currentStock.abs()} u) : cet ajout comblera d\'abord le déficit et enregistrera l\'ajustement COGS.',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _amber600,
                    ),
                  ),
                ),
              ],
              if (isZeroCostWarning) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: const Text(
                    'Attention : coût unitaire à 0 DA (saisissez le coût réel pour préserver la valorisation FIFO).',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _crimson600,
                    ),
                  ),
                ),
              ],
              if (_inlineError != null) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Text(
                    _inlineError!,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _crimson600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isSubmitting
                          ? null
                          : () => Navigator.pop(context, _didCancelAny),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Annuler'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isPositive ? _emerald600 : _crimson600,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _isSubmitting ? null : _submit,
                      child: _isSubmitting
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : Text(
                              _isPositive
                                  ? 'Valider l\'Entrée (+)'
                                  : 'Valider la Sortie (−)',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                  ),
                ],
              ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDirectionPill({
    required String label,
    required IconData icon,
    required bool selected,
    required Color activeColor,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? activeColor.withValues(alpha: 0.14)
          : (isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC)),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? activeColor
                  : (isDark ? Colors.white12 : const Color(0xFFE2E8F0)),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: selected ? activeColor : const Color(0xFF64748B),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? activeColor
                      : (isDark ? Colors.white70 : _slate800),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
