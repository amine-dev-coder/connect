import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/category.dart';
import '../models/product.dart';
import '../services/connectivity_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/product_service.dart';
import '../services/storage_service.dart';
import '../widgets/offline_banner.dart';
import 'qr_scanner_screen.dart';

class ProductFormScreen extends StatefulWidget {
  final Product? product;
  final String? initialBarcode;
  final VoidCallback? onAdjustStock;

  const ProductFormScreen({
    super.key,
    this.product,
    this.initialBarcode,
    this.onAdjustStock,
  });

  @override
  State<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends State<ProductFormScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _crimson600 = Color(0xFFDC2626);

  final _formKey = GlobalKey<FormState>();
  final _productService = ProductService();
  final _cacheService = PersistentCacheService();
  final _supabase = Supabase.instance.client;
  final _connectivity = ConnectivityService();

  late TextEditingController _nameController;
  late TextEditingController _retailPriceController;
  late TextEditingController _wholesalePriceController;
  late TextEditingController _piecesPerCartonController;
  late TextEditingController _minStockController;
  late TextEditingController _referenceController;
  late TextEditingController _barcodeController;
  late TextEditingController _initialStockController;
  late TextEditingController _brandController;
  late TextEditingController _buyingPriceController;
  late TextEditingController _imageUrlController;

  List<Category> _categories = [];
  int? _selectedCategoryId;
  bool _isAdmin = false;
  bool _isLoading = false;
  bool _isUploadingImage = false;
  late final String _draftProductId;

  bool get _isEditing => widget.product != null;

  @override
  void initState() {
    super.initState();
    _draftProductId = widget.product?.id.isNotEmpty == true
        ? widget.product!.id
        : const Uuid().v4();

    final uid = _supabase.auth.currentUser?.id ?? '';
    final role = (uid.isNotEmpty
            ? StorageService().getUserRoleForUser(uid)
            : null) ??
        StorageService().getUserRole() ??
        '';
    _isAdmin = role == 'admin';

    final p = widget.product;
    _nameController = TextEditingController(text: p?.name ?? '');
    _retailPriceController = TextEditingController(
      text: p != null ? p.pricePerUnit.toStringAsFixed(2) : '',
    );
    _wholesalePriceController = TextEditingController(
      text: p != null ? p.pricePerCarton.toStringAsFixed(2) : '',
    );
    _piecesPerCartonController = TextEditingController(
      text: p != null ? p.piecesPerCarton.toString() : '1',
    );
    _minStockController = TextEditingController(
      text: p != null ? (p.stockMinimum ?? 10).toString() : '10',
    );
    _referenceController = TextEditingController(text: p?.reference ?? '');
    _barcodeController = TextEditingController(
      text: p?.barcode ?? widget.initialBarcode ?? '',
    );
    _initialStockController = TextEditingController(text: '0');
    _brandController = TextEditingController(text: p?.brand ?? '');
    _buyingPriceController = TextEditingController(
      text: p != null ? (p.buyingPrice ?? 0).toStringAsFixed(2) : '',
    );
    _imageUrlController = TextEditingController(text: p?.imageUrl ?? '');
    _selectedCategoryId = p?.categoryId;

    _loadCategories();
    if (_isEditing && (p?.imageUrl == null || p!.imageUrl!.isEmpty)) {
      _lazyLoadImageUrl(p!.id);
    }
  }

  Future<void> _lazyLoadImageUrl(String productId) async {
    final url = await _productService.fetchProductImageUrl(productId);
    if (url != null && mounted && _imageUrlController.text.isEmpty) {
      setState(() => _imageUrlController.text = url);
    }
  }

  Future<void> _loadCategories() async {
    final cachedData = await _cacheService.getCache('categories_list');
    if (cachedData is List && mounted) {
      setState(() {
        _categories = cachedData
            .whereType<Map>()
            .map((e) => Category.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      });
    }

    if (await _connectivity.isConnected()) {
      try {
        final data = await _supabase
            .from('categories')
            .select('id, name')
            .order('name');
        final fetched = (data as List)
            .whereType<Map>()
            .map((e) => Category.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        await _cacheService.setCache(
          'categories_list',
          fetched.map((e) => e.toJson()).toList(),
        );
        if (mounted) {
          setState(() => _categories = fetched);
        }
      } catch (e) {
        debugPrint('Error fetching categories: $e');
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _retailPriceController.dispose();
    _wholesalePriceController.dispose();
    _piecesPerCartonController.dispose();
    _minStockController.dispose();
    _referenceController.dispose();
    _barcodeController.dispose();
    _initialStockController.dispose();
    _brandController.dispose();
    _buyingPriceController.dispose();
    _imageUrlController.dispose();
    super.dispose();
  }

  double? _parseDecimal(String raw) {
    final clean = raw.trim().replaceAll(' ', '').replaceAll(',', '.');
    if (clean.isEmpty) return null;
    return double.tryParse(clean);
  }

  Future<void> _pickAndUploadImage() async {
    if (!await _connectivity.isConnected()) {
      _showSnack(
        'Connexion Internet requise pour téléverser une image.',
        isError: true,
      );
      return;
    }

    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      _showSnack('Impossible de lire le fichier sélectionné.', isError: true);
      return;
    }

    setState(() => _isUploadingImage = true);
    try {
      final url = await _productService.uploadProductImage(
        bytes: bytes,
        fileName: file.name,
        productId: _draftProductId,
      );
      if (!mounted) return;
      setState(() => _imageUrlController.text = url);
      _showSnack('Image téléversée avec succès.', isError: false);
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        e.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  Future<void> _saveProduct() async {
    if (!_formKey.currentState!.validate()) return;

    if (!await _connectivity.isConnected()) {
      _showSnack(
        'Connexion Internet requise pour enregistrer un produit.',
        isError: true,
      );
      return;
    }

    final retail = _parseDecimal(_retailPriceController.text) ?? 0.0;
    final wholesale = _parseDecimal(_wholesalePriceController.text) ?? 0.0;
    final pieces = int.tryParse(_piecesPerCartonController.text.trim()) ?? 1;
    final minStock = int.tryParse(_minStockController.text.trim()) ?? 10;
    final buying = _parseDecimal(_buyingPriceController.text) ?? 0.0;
    final initialQty = _isEditing
        ? 0
        : (int.tryParse(_initialStockController.text.trim()) ?? 0);

    if (!_isEditing && initialQty > 0 && buying <= 0 && retail <= 0) {
      _showSnack(
        'Saisissez un prix d\'achat positif pour valoriser le stock initial FIFO.',
        isError: true,
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      final imageUrl = _imageUrlController.text.trim();
      final productData = Product(
        id: _draftProductId,
        name: _nameController.text.trim(),
        piecesPerCarton: pieces,
        pricePerUnit: retail,
        pricePerCarton: wholesale,
        categoryId: _selectedCategoryId,
        imageUrl: imageUrl.isEmpty ? null : imageUrl,
        reference: _referenceController.text.trim().isEmpty
            ? null
            : _referenceController.text.trim(),
        brand: _brandController.text.trim().isEmpty
            ? null
            : _brandController.text.trim(),
        barcode: _barcodeController.text.trim().isEmpty
            ? null
            : _barcodeController.text.trim(),
        buyingPrice: buying,
        stockActuel: _isEditing
            ? widget.product!.stockActuel
            : initialQty.toDouble(),
        stockMinimum: minStock,
        isActive: widget.product?.isActive ?? true,
        createdAt: widget.product?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      );

      Product savedProduct;
      if (!_isEditing) {
        savedProduct = await _productService.createProduct(
          productData,
          initialStock: initialQty,
          initialUnitCost: buying > 0 ? buying : retail,
        );
      } else {
        await _productService.updateProduct(widget.product!.id, productData);
        savedProduct = productData;
      }

      if (!mounted) return;
      _showSnack(
        _isEditing
            ? 'Produit mis à jour avec succès.'
            : 'Produit créé avec succès.',
        isError: false,
      );
      Navigator.pop(context, savedProduct);
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        e.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String msg, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? _crimson600 : _emerald600,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        scrolledUnderElevation: 1,
        title: Text(
          _isEditing ? 'Modifier le produit' : 'Nouveau produit',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: _isAdmin),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildSectionCard(
                            isDark: isDark,
                            title: 'Identité & Catalogue',
                            children: [
                              _buildTextField(
                                controller: _nameController,
                                label: 'Nom du produit *',
                                isDark: isDark,
                                validator: (v) =>
                                    (v == null || v.trim().isEmpty)
                                        ? 'Nom du produit requis'
                                        : null,
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _brandController,
                                      label: 'Marque',
                                      isDark: isDark,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _referenceController,
                                      label: 'Référence',
                                      isDark: isDark,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              DropdownButtonFormField<int>(
                                initialValue: _selectedCategoryId,
                                isExpanded: true,
                                decoration: _inputDecoration(
                                  'Catégorie (optionnel)',
                                  isDark,
                                ),
                                items: [
                                  const DropdownMenuItem<int>(
                                    value: null,
                                    child: Text('Aucune catégorie'),
                                  ),
                                  ..._categories.map(
                                    (cat) => DropdownMenuItem<int>(
                                      value: cat.id,
                                      child: Text(cat.name),
                                    ),
                                  ),
                                ],
                                onChanged: (val) =>
                                    setState(() => _selectedCategoryId = val),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _barcodeController,
                                      label: 'Code-barres',
                                      isDark: isDark,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    height: 50,
                                    decoration: BoxDecoration(
                                      color: _indigo600,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: IconButton(
                                      tooltip: 'Scanner',
                                      icon: const Icon(
                                        Icons.qr_code_scanner_rounded,
                                        color: Colors.white,
                                      ),
                                      onPressed: () async {
                                        final scanned = await Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                const QrScannerScreen(
                                              returnCodeOnly: true,
                                            ),
                                          ),
                                        );
                                        if (scanned is String &&
                                            scanned.isNotEmpty) {
                                          setState(
                                            () => _barcodeController.text =
                                                scanned,
                                          );
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          _buildSectionCard(
                            isDark: isDark,
                            title: 'Tarifs & Conditionnement',
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _retailPriceController,
                                      label: 'Prix détail (DA) *',
                                      isDark: isDark,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      validator: (v) {
                                        final n = _parseDecimal(v ?? '');
                                        if (n == null || n <= 0) {
                                          return 'Prix > 0 requis';
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _wholesalePriceController,
                                      label: 'Prix gros (DA) *',
                                      isDark: isDark,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      validator: (v) {
                                        final n = _parseDecimal(v ?? '');
                                        if (n == null || n <= 0) {
                                          return 'Prix > 0 requis';
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _buyingPriceController,
                                      label: 'Prix d\'achat réf. (DA)',
                                      isDark: isDark,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                      validator: (v) {
                                        if (v == null || v.trim().isEmpty) {
                                          return null;
                                        }
                                        final n = _parseDecimal(v);
                                        if (n == null || n < 0) {
                                          return 'Montant invalide';
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _buildTextField(
                                      controller: _piecesPerCartonController,
                                      label: 'Colisage (pcs) *',
                                      isDark: isDark,
                                      keyboardType: TextInputType.number,
                                      validator: (v) {
                                        final n = int.tryParse(v?.trim() ?? '');
                                        if (n == null || n < 1) {
                                          return 'Entier >= 1';
                                        }
                                        return null;
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          _buildSectionCard(
                            isDark: isDark,
                            title: 'Stock FIFO & Seuil d\'alerte',
                            children: [
                              _buildTextField(
                                controller: _minStockController,
                                label: 'Seuil d\'alerte stock bas (unités) *',
                                isDark: isDark,
                                keyboardType: TextInputType.number,
                                validator: (v) {
                                  final n = int.tryParse(v?.trim() ?? '');
                                  if (n == null || n < 0) {
                                    return 'Entier >= 0 requis';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                              if (!_isEditing)
                                _buildTextField(
                                  controller: _initialStockController,
                                  label: 'Stock initial FIFO (entier >= 0)',
                                  isDark: isDark,
                                  keyboardType: TextInputType.number,
                                  validator: (v) {
                                    if (v == null || v.trim().isEmpty) {
                                      return null;
                                    }
                                    final n = int.tryParse(v.trim());
                                    if (n == null || n < 0) {
                                      return 'Entier >= 0 requis';
                                    }
                                    return null;
                                  },
                                )
                              else
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? _slate800
                                        : const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isDark
                                          ? Colors.white12
                                          : const Color(0xFFE2E8F0),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Stock actuel (protégé FIFO) : ${(widget.product!.stockActuel ?? 0).toStringAsFixed(0)} u',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                color: isDark
                                                    ? Colors.white
                                                    : _slate900,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            const Text(
                                              'Modifiable uniquement par achat ou Ajustement FIFO.',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: Color(0xFF64748B),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (widget.onAdjustStock != null)
                                        TextButton.icon(
                                          onPressed: () {
                                            Navigator.pop(context);
                                            widget.onAdjustStock!();
                                          },
                                          icon: const Icon(
                                            Icons.tune_rounded,
                                            size: 16,
                                          ),
                                          label: const Text('Ajuster'),
                                        ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          _buildSectionCard(
                            isDark: isDark,
                            title: 'Visuel Produit',
                            children: [
                              Row(
                                children: [
                                  if (_imageUrlController.text.isNotEmpty) ...[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: Image.network(
                                        _imageUrlController.text,
                                        width: 56,
                                        height: 56,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => Container(
                                          width: 56,
                                          height: 56,
                                          color: const Color(0xFFE2E8F0),
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                  ],
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: _isUploadingImage
                                          ? null
                                          : _pickAndUploadImage,
                                      icon: _isUploadingImage
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.upload_file_rounded,
                                              size: 18,
                                            ),
                                      label: Text(
                                        _isUploadingImage
                                            ? 'Envoi...'
                                            : 'Téléverser une image',
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              _buildTextField(
                                controller: _imageUrlController,
                                label: 'URL image (optionnel)',
                                isDark: isDark,
                                onChanged: (_) => setState(() {}),
                              ),
                            ],
                          ),
                          const SizedBox(height: 22),
                          ElevatedButton.icon(
                            onPressed: _saveProduct,
                            icon: const Icon(Icons.check_circle_outline_rounded),
                            label: Text(
                              _isEditing
                                  ? 'Enregistrer les modifications'
                                  : 'Créer le produit',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _slate900,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 15),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard({
    required bool isDark,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(String label, bool isDark) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: isDark ? _slate800 : const Color(0xFFF8FAFC),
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
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required bool isDark,
    TextInputType? keyboardType,
    String? Function(String?)? validator,
    ValueChanged<String>? onChanged,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      validator: validator,
      onChanged: onChanged,
      decoration: _inputDecoration(label, isDark),
    );
  }
}
