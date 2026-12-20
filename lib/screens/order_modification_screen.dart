import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import '../services/order_service.dart';
import '../utils/formatters.dart';
import '../services/product_service.dart';
import '../l10n/app_localizations.dart';
import '../widgets/offline_banner.dart';

class OrderModificationScreen extends StatefulWidget {
  final Map<String, dynamic> order;

  const OrderModificationScreen({super.key, required this.order});

  @override
  State<OrderModificationScreen> createState() =>
      _OrderModificationScreenState();
}

class _OrderModificationScreenState extends State<OrderModificationScreen> {
  final OrderService _orderService = OrderService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = false;
  List<Product> _allProducts = [];
  List<Product> _filteredProducts = [];
  final TextEditingController _searchController = TextEditingController();

  bool get _isFinalizedOrder {
    final s = widget.order['status']?.toString().toLowerCase() ?? 'pending';
    return s == 'delivered' || s == 'cancelled';
  }

  @override
  void initState() {
    super.initState();
    _items = List<Map<String, dynamic>>.from(widget.order['items'] ?? []);
    // Safety check: ensure all existing items have unit_price and discount_percent
    for (var item in _items) {
      if (item['unit_price'] == null &&
          item['quantity'] != null &&
          item['total_price'] != null) {
        final qty = (item['quantity'] as num).toDouble();
        final disc = (item['discount_percent'] as num?)?.toDouble() ?? 0.0;
        final factor = 1.0 - (disc.clamp(0.0, 100.0) / 100.0);
        if (qty > 0 && factor > 0) {
          item['unit_price'] =
              ((item['total_price'] as num).toDouble() / qty) / factor;
        }
      }
      item['discount_percent'] ??= 0.0;
    }
    _fetchProducts();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _fetchProducts() async {
    try {
      final response = await Supabase.instance.client
          .from('products')
          .select(ProductService.publicColumns)
          .eq('is_active', true);
      setState(() {
        _allProducts = (response as List)
            .map((json) => Product.fromJson(json))
            .toList();
        _filteredProducts = _allProducts;
      });
    } catch (e) {
      debugPrint('Error fetching products: $e');
    }
  }

  void _filterProducts(String query) {
    setState(() {
      _filteredProducts = _allProducts
          .where((p) => p.name.toLowerCase().contains(query.toLowerCase()))
          .toList();
    });
  }

  double get _totalAmount {
    return _items.fold(
      0,
      (sum, item) => sum + (item['total_price'] as num).toDouble(),
    );
  }

  void _updateQuantity(int index, int newQuantity) {
    if (_isFinalizedOrder) return;
    final cleanQty = newQuantity < 1 ? 1 : newQuantity;
    final item = _items[index];
    final productName = item['product_name'];
    final existingQty = (item['quantity'] as num?)?.toDouble() ?? 1.0;
    final existingTotal = (item['total_price'] as num?)?.toDouble() ?? 0.0;
    final fallbackUnit = existingQty > 0 ? existingTotal / existingQty : 0.0;
    final product = _allProducts.firstWhere(
      (p) => p.name == productName,
      orElse: () => Product(
        id: '',
        name: productName,
        piecesPerCarton: 0,
        pricePerUnit: fallbackUnit,
        pricePerCarton: 0,
        categoryId: 0,
        reference: item['reference'],
        brand: item['brand'],
      ),
    );

    double unitPrice = product.pricePerUnit;
    if (product.piecesPerCarton > 0 && cleanQty >= product.piecesPerCarton) {
      unitPrice = product.pricePerCarton; // Wholesale price
    }
    final discPct = ((item['discount_percent'] as num?)?.toDouble() ?? 0.0)
        .clamp(0.0, 100.0);
    final total =
        ((unitPrice * cleanQty * (1.0 - discPct / 100.0)) * 100).roundToDouble() /
            100.0;

    setState(() {
      _items[index]['quantity'] = cleanQty;
      _items[index]['unit_price'] = unitPrice;
      _items[index]['discount_percent'] = discPct;
      _items[index]['total_price'] = total;
    });
  }

  void _removeItem(int index) {
    if (_isFinalizedOrder) return;
    setState(() {
      _items.removeAt(index);
    });
  }

  void _addProduct(Product product, {bool popSheet = true}) {
    if (_isFinalizedOrder) return;
    final existingIndex = _items.indexWhere(
      (item) => item['product_name'] == product.name,
    );

    if (existingIndex != -1) {
      _updateQuantity(existingIndex, _items[existingIndex]['quantity'] + 1);
    } else {
      setState(() {
        _items.add({
          'product_id': product.id,
          'product_name': product.name,
          'quantity': 1,
          'unit_price': product.pricePerUnit,
          'discount_percent': 0.0,
          'total_price': product.pricePerUnit,
          'reference': product.reference,
          'brand': product.brand,
        });
      });
    }
    if (popSheet) {
      Navigator.pop(context);
      _searchController.clear();
    }
  }

  Future<void> _saveChanges() async {
    if (_isFinalizedOrder) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Modification impossible : commande déjà livrée ou annulée.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (_items.isEmpty ||
        _items.any((it) => ((it['quantity'] as num?)?.toInt() ?? 0) < 1)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Chaque article doit avoir une quantité supérieure ou égale à 1.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _isLoading = true);
    try {
      await _orderService.updateOrderItems(
        widget.order['id'],
        _items,
        _totalAmount,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.orderUpdated)),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erreur : $e')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showAddProductSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setModalState) => DraggableScrollableSheet(
          initialChildSize: 0.72,
          maxChildSize: 0.92,
          minChildSize: 0.45,
          expand: false,
          builder: (_, scrollController) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Ajouter des articles',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        _searchController.clear();
                        Navigator.pop(sheetCtx);
                      },
                      icon: const Icon(Icons.check),
                      label: Text('Terminer (${_items.length})'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: AppLocalizations.of(context)!.searchProduct,
                    prefixIcon: const Icon(Icons.search),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onChanged: (val) {
                    setModalState(() {
                      _filterProducts(val);
                    });
                  },
                ),
              ),
              Expanded(
                child: ListView.builder(
                  controller: scrollController,
                  itemCount: _filteredProducts.length,
                  itemBuilder: (context, index) {
                    final product = _filteredProducts[index];
                    final existing = _items.cast<Map<String, dynamic>?>().firstWhere(
                          (it) => it?['product_name'] == product.name,
                          orElse: () => null,
                        );
                    final qtyInOrder =
                        (existing?['quantity'] as num?)?.toInt() ?? 0;
                    return ListTile(
                      title: Text(product.name),
                      subtitle: Text(formatCurrency(product.pricePerUnit)),
                      trailing: qtyInOrder > 0
                          ? Chip(
                              label: Text('×$qtyInOrder'),
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .primaryContainer,
                            )
                          : const Icon(Icons.add_circle_outline),
                      onTap: () {
                        _addProduct(product, popSheet: false);
                        setModalState(() {});
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.modifyOrder),
        actions: [
          if (_isLoading)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0),
                child: CircularProgressIndicator(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            )
          else if (!_isFinalizedOrder)
            IconButton(icon: const Icon(Icons.check), onPressed: _saveChanges),
        ],
      ),
      body: Column(
        children: [
          const OfflineBanner(isAdmin: false),
          if (_isFinalizedOrder)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: Theme.of(context).colorScheme.errorContainer,
              child: Text(
                'Commande finalisée (${widget.order['status']}) : modification interdite.',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onErrorContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          Expanded(
            child: _items.isEmpty
                ? Center(child: Text(l10n.noProducts))
                : ListView.builder(
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      return OrderItemRow(
                        item: _items[index],
                        onQuantityChanged: (newQty) =>
                            _updateQuantity(index, newQty),
                        onRemove: () => _removeItem(index),
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: const [
                BoxShadow(
                  color: Colors.black12,
                  blurRadius: 10,
                  spreadRadius: 1,
                ),
              ],
            ),
            child: SafeArea(
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.total,
                          style: const TextStyle(color: Colors.grey),
                        ),
                        Text(
                          formatCurrency(_totalAmount),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_isFinalizedOrder)
                    ElevatedButton.icon(
                      onPressed: _showAddProductSheet,
                      icon: const Icon(Icons.add),
                      label: Text(l10n.addItem),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class OrderItemRow extends StatefulWidget {
  final Map<String, dynamic> item;
  final Function(int) onQuantityChanged;
  final VoidCallback onRemove;

  const OrderItemRow({
    super.key,
    required this.item,
    required this.onQuantityChanged,
    required this.onRemove,
  });

  @override
  State<OrderItemRow> createState() => _OrderItemRowState();
}

class _OrderItemRowState extends State<OrderItemRow> {
  late TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.item['quantity'].toString(),
    );
  }

  @override
  void didUpdateWidget(OrderItemRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only update controller if the value actually changed and it's not being edited (empty)
    if (widget.item['quantity'].toString() != _controller.text &&
        _controller.text.isNotEmpty) {
      _controller.text = widget.item['quantity'].toString();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            IconButton(
              onPressed: widget.onRemove,
              icon: const Icon(Icons.delete_outline, color: Colors.grey),
              tooltip: 'Remove item',
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.item['product_name'],
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (widget.item['reference'] != null &&
                      widget.item['reference'].toString().isNotEmpty)
                    Text(
                      widget.item['reference'].toString(),
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  if (widget.item['brand'] != null &&
                      widget.item['brand'].toString().isNotEmpty)
                    Text(
                      widget.item['brand'].toString(),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  Text(
                    formatCurrency(widget.item['total_price']),
                    style: TextStyle(color: Theme.of(context).primaryColor),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: () {
                    final current = int.tryParse(_controller.text) ?? 1;
                    if (current > 1) widget.onQuantityChanged(current - 1);
                  },
                  icon: const Icon(
                    Icons.remove_circle_outline,
                    color: Colors.blue,
                  ),
                ),
                Container(
                  width: 60,
                  height: 48,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  child: TextField(
                    controller: _controller,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      contentPadding: EdgeInsets.zero,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      filled: true,
                      fillColor: Colors.blue.withValues(alpha: 0.05),
                    ),
                    onChanged: (val) {
                      final parsed = int.tryParse(val);
                      if (parsed != null && parsed >= 1) {
                        widget.onQuantityChanged(parsed);
                      }
                    },
                  ),
                ),
                IconButton(
                  onPressed: () {
                    final current = int.tryParse(_controller.text) ?? 0;
                    widget.onQuantityChanged(current + 1);
                  },
                  icon: const Icon(
                    Icons.add_circle_outline,
                    color: Colors.blue,
                  ),
                ),
                const Icon(Icons.edit, size: 14, color: Colors.blue),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
