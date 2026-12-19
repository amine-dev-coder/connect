import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import '../services/order_service.dart';
import '../utils/formatters.dart';
import '../l10n/app_localizations.dart';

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

  @override
  void initState() {
    super.initState();
    _items = List<Map<String, dynamic>>.from(widget.order['items'] ?? []);
    // Safety check: ensure all existing items have unit_price
    for (var item in _items) {
      if (item['unit_price'] == null &&
          item['quantity'] != null &&
          item['total_price'] != null) {
        final qty = (item['quantity'] as num).toDouble();
        if (qty > 0) {
          item['unit_price'] = (item['total_price'] as num).toDouble() / qty;
        }
      }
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
      final response = await Supabase.instance.client.from('products').select();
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
    // We allow 0 or empty during editing, so we don't remove the item here.
    // Removal is now explicit via the trash icon.
    final item = _items[index];
    final productName = item['product_name'];
    final product = _allProducts.firstWhere(
      (p) => p.name == productName,
      orElse: () => Product(
        id: '',
        name: productName,
        piecesPerCarton: 0,
        pricePerUnit:
            (item['total_price'] /
            (item['quantity'] == 0 ? 1 : item['quantity'])),
        pricePerCarton: 0,
        categoryId: 0,
        reference: item['reference'],
        brand: item['brand'],
      ),
    );

    double unitPrice = product.pricePerUnit;
    if (product.piecesPerCarton > 0 && newQuantity >= product.piecesPerCarton) {
      unitPrice = product.pricePerCarton; // Wholesale price
    }

    setState(() {
      _items[index]['quantity'] = newQuantity;
      _items[index]['unit_price'] = unitPrice; // Explicitly store unit_price
      _items[index]['total_price'] = unitPrice * newQuantity;
    });
  }

  void _removeItem(int index) {
    setState(() {
      _items.removeAt(index);
    });
  }

  void _addProduct(Product product) {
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
          'unit_price': product.pricePerUnit, // Explicitly include unit_price
          'total_price': product.pricePerUnit,
          'reference': product.reference,
          'brand': product.brand,
        });
      });
    }
    Navigator.pop(context);
    _searchController.clear();
  }

  Future<void> _saveChanges() async {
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
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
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
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => DraggableScrollableSheet(
          initialChildSize: 0.7,
          maxChildSize: 0.9,
          minChildSize: 0.4,
          expand: false,
          builder: (context, scrollController) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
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
                    return ListTile(
                      title: Text(product.name),
                      subtitle: Text(formatCurrency(product.pricePerUnit)),
                      trailing: const Icon(Icons.add_circle_outline),
                      onTap: () => _addProduct(product),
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
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 16.0),
                child: CircularProgressIndicator(color: Colors.white),
              ),
            )
          else
            IconButton(icon: const Icon(Icons.check), onPressed: _saveChanges),
        ],
      ),
      body: Column(
        children: [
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
                    final current = int.tryParse(_controller.text) ?? 0;
                    if (current > 0) widget.onQuantityChanged(current - 1);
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
                      final qty = int.tryParse(val) ?? 0;
                      widget.onQuantityChanged(qty);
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
