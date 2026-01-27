import 'dart:async';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../models/supplier.dart';
import '../models/purchase.dart';
import '../models/product.dart';
import '../services/supplier_service.dart';
import '../utils/formatters.dart';
import 'driver_purchase_preview_screen.dart';

class DriverPurchaseScreen extends StatefulWidget {
  const DriverPurchaseScreen({super.key});

  @override
  State<DriverPurchaseScreen> createState() => _DriverPurchaseScreenState();
}

class _DriverPurchaseScreenState extends State<DriverPurchaseScreen> {
  final _supplierService = SupplierService();

  // State
  Supplier? _selectedSupplier;
  List<PurchaseItem> _items = [];
  bool _isLoading = false;

  // Controllers for "Add New Supplier"
  final TextEditingController _searchController = TextEditingController();
  List<Supplier> _supplierSuggestions = [];
  Timer? _debounce;

  double get _totalAmount =>
      _items.fold(0, (sum, item) => sum + item.totalPrice);
  int get _totalItems => _items.length;

  @override
  void dispose() {
    _searchController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  // --- Supplier Logic ---

  void _onSearchChanged(String query) {
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () async {
      if (query.isEmpty) {
        setState(() => _supplierSuggestions = []);
        return;
      }
      final results = await _supplierService.searchSuppliers(query);
      setState(() => _supplierSuggestions = results);
    });
  }

  Future<void> _selectSupplier(Supplier supplier) async {
    setState(() {
      _selectedSupplier = supplier;
      _searchController.text = supplier.name;
      _supplierSuggestions = [];
      _isLoading = true;
    });
    FocusScope.of(context).unfocus();

    // Load History
    try {
      final history =
          await _supplierService.getSupplierProductsHistory(supplier.id);

      // Convert history to initial purchase items (qty 0)
      final List<PurchaseItem> loadedItems = history.map((data) {
        final productData = data['products'];
        return PurchaseItem(
          purchaseId: '', // temp
          productId: data['product_id'],
          productName: productData['name'],
          quantity: 0,
          unitPrice: (data['last_purchase_price'] as num).toDouble(),
          totalPrice: 0,
          lastPurchasePrice: (data['last_purchase_price'] as num).toDouble(),
        );
      }).toList();

      setState(() {
        _items = loadedItems;
        _isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
      debugPrint("Error loading history: $e");
    }
  }

  Future<void> _createNewSupplier() async {
    final name = _searchController.text.trim();
    if (name.isEmpty) return;

    setState(() => _isLoading = true);
    try {
      // Check if exists first to be safe
      Supplier? existing = await _supplierService.getSupplierByName(name);
      if (existing != null) {
        await _selectSupplier(existing);
        return;
      }

      final newSupplier = await _supplierService.createSupplier(name);
      await _selectSupplier(newSupplier);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
        setState(() => _isLoading = false);
      }
    }
  }

  // --- Product Logic ---

  void _updateItem(int index, int quantity, double price) {
    final oldItem = _items[index];
    final newItem = PurchaseItem(
      purchaseId: '',
      productId: oldItem.productId,
      productName: oldItem.productName,
      quantity: quantity,
      unitPrice: price,
      totalPrice: quantity * price,
      lastPurchasePrice: oldItem.lastPurchasePrice,
    );

    setState(() {
      _items[index] = newItem;
    });
  }

  Future<void> _addNewProduct() async {
    // Show Product Picker
    final Product? selected = await showModalBottomSheet<Product>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => const _ProductPicker(),
    );

    if (selected != null) {
      // Check if already exists
      final exists = _items.any((i) => i.productId == selected.id);
      if (exists) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Product already in list')));
        }
        return;
      }

      // Add new
      setState(() {
        _items.add(PurchaseItem(
          purchaseId: '',
          productId: selected.id,
          productName: selected.name,
          quantity: 0,
          unitPrice: 0, // Default 0 for completely new
          totalPrice: 0,
          lastPurchasePrice: null,
        ));
      });
    }
  }

  Future<void> _goToPreview() async {
    // Filter out items with quantity 0
    final validItems = _items.where((i) => i.quantity > 0).toList();
    if (validItems.isEmpty) return;
    if (_selectedSupplier == null) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DriverPurchasePreviewScreen(
          supplier: _selectedSupplier!,
          initialItems: validItems,
          initialTotal: _totalAmount,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.newPurchase)),
      body: Column(
        children: [
          // Supplier Search Bar
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    labelText: l10n.searchSupplier,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _selectedSupplier != null
                        ? IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              setState(() {
                                _selectedSupplier = null;
                                _searchController.clear();
                                _items = [];
                                _supplierSuggestions = [];
                              });
                            },
                          )
                        : null,
                  ),
                  onChanged: _onSearchChanged,
                  readOnly: _selectedSupplier != null, // Lock when selected
                ),
                // Suggestions List (Overlay-ish behavior in column)
                if (_selectedSupplier == null &&
                    (_supplierSuggestions.isNotEmpty ||
                        _searchController.text.isNotEmpty))
                  Container(
                    constraints: const BoxConstraints(maxHeight: 200),
                    margin: const EdgeInsets.only(top: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(color: Colors.black12, blurRadius: 4)
                      ],
                    ),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        ..._supplierSuggestions.map((s) => ListTile(
                              title: Text(s.name),
                              onTap: () => _selectSupplier(s),
                            )),
                        if (_searchController.text.isNotEmpty &&
                            !_supplierSuggestions.any((s) =>
                                s.name.toLowerCase() ==
                                _searchController.text.trim().toLowerCase()))
                          ListTile(
                            leading: const Icon(Icons.add, color: Colors.blue),
                            title: Text(
                                l10n.createSupplier(_searchController.text)),
                            onTap: _createNewSupplier,
                          )
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Product List
          if (_isLoading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_selectedSupplier != null)
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                    16, 0, 16, 80), // Space for fab/footer
                itemCount: _items.length + 1, // +1 for Add Button
                itemBuilder: (context, index) {
                  if (index == _items.length) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16.0),
                      child: OutlinedButton.icon(
                        onPressed: _addNewProduct,
                        icon: const Icon(Icons.add),
                        label: Text(l10n.addNewProduct),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.all(16),
                          textStyle: const TextStyle(fontSize: 16),
                        ),
                      ),
                    );
                  }

                  final item = _items[index];
                  return _PurchaseItemRow(
                    item: item,
                    l10n: l10n,
                    onChanged: (qty, price) => _updateItem(index, qty, price),
                  );
                },
              ),
            ),

          if (_selectedSupplier == null && !_isLoading)
            Expanded(
              child: Center(
                child: Text(
                  l10n.selectSupplier,
                  style: TextStyle(color: Colors.grey.shade500),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: _selectedSupplier != null
          ? Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                      color: Colors.black12,
                      blurRadius: 10,
                      offset: const Offset(0, -4))
                ],
              ),
              child: SafeArea(
                child: Row(
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            l10n.itemsCount(
                                _items.where((i) => i.quantity > 0).length),
                            style: const TextStyle(color: Colors.grey)),
                        Text(formatCurrency(_totalAmount),
                            style: const TextStyle(
                                fontSize: 20, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const Spacer(),
                    ElevatedButton(
                      onPressed: _totalAmount > 0 ? _goToPreview : null,
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 12),
                        backgroundColor: Colors.blue,
                        foregroundColor: Colors.white,
                      ),
                      child: Text(l10n.previewReceipt),
                    ),
                  ],
                ),
              ),
            )
          : null,
    );
  }
}

class _PurchaseItemRow extends StatefulWidget {
  final PurchaseItem item;
  final AppLocalizations l10n;
  final Function(int qty, double price) onChanged;

  const _PurchaseItemRow({
    required this.item,
    required this.l10n,
    required this.onChanged,
  });

  @override
  State<_PurchaseItemRow> createState() => _PurchaseItemRowState();
}

class _PurchaseItemRowState extends State<_PurchaseItemRow> {
  late TextEditingController _qtyCtrl;
  late TextEditingController _priceCtrl;

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(
        text: widget.item.quantity > 0 ? widget.item.quantity.toString() : '');
    _priceCtrl = TextEditingController(
        text: widget.item.unitPrice > 0
            ? widget.item.unitPrice.toStringAsFixed(0)
            : ''); // Intentionally removing decimals for easier typing if int
  }

  void _notifyChange() {
    final qty = int.tryParse(_qtyCtrl.text) ?? 0;
    final price = double.tryParse(_priceCtrl.text) ?? 0.0;
    widget.onChanged(qty, price);
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _priceCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Check for price warning
    final currentPrice = double.tryParse(_priceCtrl.text) ?? 0.0;
    final showWarning = widget.item.lastPurchasePrice != null &&
        currentPrice != widget.item.lastPurchasePrice &&
        currentPrice > 0;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.item.productName,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _qtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Qty',
                      isDense: true,
                    ),
                    onChanged: (_) => _notifyChange(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Price (DA)',
                      isDense: true,
                      helperText: widget.item.lastPurchasePrice != null
                          ? widget.l10n.lastPrice(
                              formatCurrency(widget.item.lastPurchasePrice!))
                          : null,
                    ),
                    onChanged: (_) => _notifyChange(),
                  ),
                ),
              ],
            ),
            if (showWarning)
              Padding(
                padding: const EdgeInsets.only(top: 8.0),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        size: 16, color: Colors.orange),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        widget.l10n.priceChangedWarning(
                            formatCurrency(widget.item.lastPurchasePrice!),
                            formatCurrency(currentPrice)),
                        style:
                            const TextStyle(color: Colors.orange, fontSize: 12),
                      ),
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

class _ProductPicker extends StatefulWidget {
  const _ProductPicker();

  @override
  State<_ProductPicker> createState() => _ProductPickerState();
}

class _ProductPickerState extends State<_ProductPicker> {
  final _supplierService = SupplierService();
  final _searchCtrl = TextEditingController();
  List<Product> _allProducts = [];
  List<Product> _filteredProducts = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadProducts();
  }

  Future<void> _loadProducts() async {
    try {
      final products = await _supplierService.getAllProducts();
      if (mounted) {
        setState(() {
          _allProducts = products;
          _filteredProducts = products;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _filter(String query) {
    if (query.isEmpty) {
      setState(() => _filteredProducts = _allProducts);
    } else {
      setState(() {
        _filteredProducts = _allProducts
            .where((p) => p.name.toLowerCase().contains(query.toLowerCase()))
            .toList();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16.0),
          child: TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: 'Search product...',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
            ),
            onChanged: _filter,
          ),
        ),
        if (_isLoading)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else
          Expanded(
            child: ListView.builder(
              itemCount: _filteredProducts.length,
              itemBuilder: (context, index) {
                final product = _filteredProducts[index];
                return ListTile(
                  title: Text(product.name),
                  onTap: () => Navigator.pop(context, product),
                );
              },
            ),
          ),
      ],
    );
  }
}
