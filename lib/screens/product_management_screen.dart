import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../models/product.dart';
import '../widgets/hardware_barcode_listener.dart';
import 'qr_scanner_screen.dart';

class ProductManagementScreen extends StatefulWidget {
  const ProductManagementScreen({super.key});

  @override
  State<ProductManagementScreen> createState() => _ProductManagementScreenState();
}

class _ProductManagementScreenState extends State<ProductManagementScreen> {
  final _supabase = Supabase.instance.client;
  List<Product> _products = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _fetchProducts();
  }

  Future<void> _fetchProducts() async {
    setState(() => _isLoading = true);
    try {
      final response = await _supabase.from('products').select().order('name');
      setState(() {
        _products = (response as List).map((e) => Product.fromJson(e)).toList();
        _isLoading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error fetching products: $e')),
        );
      }
    }
  }

  Future<void> _updateBarcode(Product product, String newBarcode) async {
    try {
      await _supabase
          .from('products')
          .update({'barcode': newBarcode.isEmpty ? null : newBarcode})
          .eq('id', product.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Barcode updated successfully!')),
        );
        _fetchProducts(); // Refresh list
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error updating barcode: $e')),
        );
      }
    }
  }

  void _showBarcodeDialog(Product product) {
    final TextEditingController barcodeCtrl =
        TextEditingController(text: product.barcode ?? '');

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text('Manage Barcode: ${product.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: barcodeCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Barcode',
                        hintText: 'Enter or scan barcode',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.qr_code_scanner),
                    color: Theme.of(context).colorScheme.primary,
                    onPressed: () async {
                      final code = await Navigator.push<String>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const QrScannerScreen(returnCodeOnly: true),
                        ),
                      );
                      if (code != null && code.isNotEmpty) {
                        barcodeCtrl.text = code;
                      }
                    },
                  )
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(AppLocalizations.of(context)!.cancel),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(context);
                _updateBarcode(product, barcodeCtrl.text.trim());
              },
              child: Text(AppLocalizations.of(context)!.save),
            ),
          ],
        );
      },
    ).then((_) => barcodeCtrl.dispose());
  }

  void _handleBarcodeScan(String barcode) {
    // Find if the barcode exists
    final index = _products.indexWhere((p) => p.barcode == barcode);
    if (index >= 0) {
      final product = _products[index];
      _showBarcodeDialog(product);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Produit trouvé: ${product.name}')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Aucun produit n\'a ce code-barres.'),
          backgroundColor: Colors.orange,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return HardwareBarcodeListener(
      onBarcodeScanned: _handleBarcodeScan,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Product Management (Barcodes)'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _fetchProducts,
            )
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : ListView.builder(
                itemCount: _products.length,
                itemBuilder: (context, index) {
                  final product = _products[index];
                  return ListTile(
                    leading: const Icon(Icons.inventory_2),
                    title: Text(product.name),
                    subtitle: Text(
                      product.barcode != null && product.barcode!.isNotEmpty
                          ? 'Barcode: ${product.barcode}'
                          : 'No barcode assigned',
                      style: TextStyle(
                        color: product.barcode != null && product.barcode!.isNotEmpty
                            ? Colors.green
                            : Colors.grey,
                      ),
                    ),
                    trailing: const Icon(Icons.edit),
                    onTap: () => _showBarcodeDialog(product),
                  );
                },
              ),
      ),
    );
  }
}
