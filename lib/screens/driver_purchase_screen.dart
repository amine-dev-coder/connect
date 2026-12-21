import 'package:uuid/uuid.dart'; // Added
import 'dart:async';
import 'package:flutter/material.dart';

import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../models/supplier.dart';
import '../models/purchase.dart';
import '../models/product.dart';
import '../services/storage_service.dart';
import '../services/supplier_service.dart';
import '../models/transaction_item.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../services/transaction_service.dart';
import '../services/pre_order_service.dart';
import '../services/receipt_service.dart';
import '../services/cash_register_service.dart';
import '../services/connectivity_service.dart';
import '../services/driver_permission_service.dart';
import '../services/stock_service.dart';

import '../utils/formatters.dart';
import '../widgets/supplier_purchase_payment_dialog.dart';
import '../widgets/supplier_creation_dialog.dart';
import '../widgets/hardware_barcode_listener.dart';
import '../widgets/offline_banner.dart';
import '../widgets/pre_order_save_dialog.dart';
import '../services/product_service.dart' as import_product_service;
import 'product_form_screen.dart';
import 'qr_scanner_screen.dart';

const _uuid = Uuid();

class DriverPurchaseScreen extends StatefulWidget {
  final bool isPreOrder;
  final String? preOrderType;
  final String? existingPreOrderId;
  final String? sourcePreOrderId; // Pour la conversion
  final DateTime? existingPreOrderValidUntil;

  const DriverPurchaseScreen({
    super.key,
    this.isPreOrder = false,
    this.preOrderType,
    this.existingPreOrderId,
    this.sourcePreOrderId,
    this.existingPreOrderValidUntil,
  });

  @override
  State<DriverPurchaseScreen> createState() => _DriverPurchaseScreenState();
}

class _DriverPurchaseScreenState extends State<DriverPurchaseScreen> {
  final _supplierService = SupplierService();

  // State
  Supplier? _selectedSupplier;
  List<PurchaseItem> _items = [];
  bool _isLoading = false;
  DateTime? _validUntil;
  double _preOrderDiscount = 0.0;
  String _preOrderStatus = 'Brouillon';
  String _preOrderNotes = '';

  // Controllers for "Add New Supplier"
  final TextEditingController _searchController = TextEditingController();
  List<Supplier> _supplierSuggestions = [];
  Timer? _debounce;

  double get _totalAmount =>
      _items.fold(0, (sum, item) => sum + item.totalPrice);

  @override
  void initState() {
    super.initState();
    _validUntil = widget.existingPreOrderValidUntil;
    if (widget.isPreOrder && widget.existingPreOrderValidUntil == null) {
      _validUntil = DateTime.now().add(const Duration(days: 30));
    }
    
    if (widget.existingPreOrderId != null || widget.sourcePreOrderId != null) {
      _loadExistingPreOrder();
    }
  }

  Future<void> _loadExistingPreOrder() async {
    final id = widget.existingPreOrderId ?? widget.sourcePreOrderId!;
    setState(() => _isLoading = true);
    try {
      final data = await PreOrderService().getPreOrderById(id);
      if (data != null && mounted) {
        final preOrder = data['order'] as PreOrder;
        final catalogMap = (data['catalogProducts'] as Map<String, Product>?) ?? {};
        _validUntil = preOrder.validUntil;
        _preOrderDiscount = preOrder.discount;
        _preOrderStatus = preOrder.status;
        _preOrderNotes = preOrder.notes ?? '';
        
        // Load Supplier
        final supplierId = preOrder.partyId;
        if (supplierId.isNotEmpty) {
          final supplier = await _supplierService.getSupplierById(supplierId);
          if (supplier != null) {
            _selectedSupplier = supplier;
            _searchController.text = supplier.name;
          }
        }
        
        // Load Items
        final List<PreOrderItem> preItems = data['items'] as List<PreOrderItem>? ?? [];

        final items = preItems.map((preItem) {
          final catalogProd = preItem.productId != null ? catalogMap[preItem.productId!] : null;
          final showCost = DriverPermissionService().canViewBuyingPrice;
          return PurchaseItem(
            purchaseId: _uuid.v4(),
            productId: preItem.productId ?? '',
            productName: preItem.name,
            quantity: preItem.quantity.toInt(),
            unitPrice: preItem.unitPrice,
            discount: preItem.discountPercent > 0 ? (preItem.unitPrice * (1 - preItem.discountPercent / 100)) : preItem.unitPrice,
            discountPercent: preItem.discountPercent,
            resalePrice: catalogProd?.pricePerUnit ?? 0,
            totalPrice: preItem.totalPrice,
            lastPurchasePrice: showCost ? catalogProd?.buyingPrice : null,
            reference: catalogProd?.reference ?? preItem.productReference,
            brand: catalogProd?.brand ?? preItem.productBrand,
          );
        }).toList();

        setState(() {
          _items = items;
          _isLoading = false;
        });
      } else {
        if (mounted) setState(() => _isLoading = false);
      }
    } catch (e) {
      debugPrint('Error loading preorder: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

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
    final bool keepItems = widget.isPreOrder ||
        widget.existingPreOrderId != null ||
        widget.sourcePreOrderId != null ||
        (_selectedSupplier != null && _selectedSupplier!.id == supplier.id);
    setState(() {
      _selectedSupplier = supplier;
      _searchController.text = supplier.name;
      _supplierSuggestions = [];
      if (!keepItems) {
        _items = []; // Only clear cart on fresh direct-purchase supplier switch
      }
      _isLoading = false;
    });
    FocusScope.of(context).unfocus();
  }

  Future<void> _createNewSupplier() async {
    final name = _searchController.text.trim();
    
    final newSupplier = await showDialog<Supplier>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SupplierCreationDialog(initialName: name),
    );

    if (newSupplier != null) {
      await _selectSupplier(newSupplier);
    }
  }

  // --- Product Logic ---

  void _updateItem(int index, int quantity, double unitPrice, double discount) {
    final oldItem = _items[index];

    // Auto-switch Resale Price based on Carton Logic (if implemented in Product model)
    // For now, we keep existing resale price unless we fetch product details again or store them.
    // Ideally, we check: if quantity >= oldItem.piecesPerCarton (if stored) -> use carton price.
    // Since we don't have Product object here, we assume resalePrice is static or handled elsewhere.
    // If we want dynamic carton pricing, we need to store 'pieces_per_carton' and 'price_per_carton' in PurchaseItem or look it up.
    // Plan Option A says: "Use explicit quantity-based detection".
    // For now, preservation is safer than guessing.

    final realPrice = unitPrice * (1 - discount / 100);

    final newItem = PurchaseItem(
      purchaseId: _uuid.v4(),
      productId: oldItem.productId,
      productName: oldItem.productName,
      quantity: quantity,
      unitPrice: unitPrice, // Gross
      discount: realPrice, // Real (Item Level)
      resalePrice: oldItem.resalePrice,
      discountPercent: discount,
      totalPrice: quantity * realPrice,
      lastPurchasePrice: oldItem.lastPurchasePrice,
      reference: oldItem.reference,
      brand: oldItem.brand,
    );

    setState(() {
      _items[index] = newItem;
    });
  }

  Future<void> _selectExistingProduct() async {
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
            SnackBar(
              content: Text(AppLocalizations.of(context)!.productAlreadyInList),
            ),
          );
        }
        return;
      }

      // Add new
      setState(() {
        _items.add(
          PurchaseItem(
            purchaseId: _uuid.v4(),
            productId: selected.id,
            productName: selected.name,
            quantity: 0,
            unitPrice: 0,
            discount: 0, // Real price starts at 0
            resalePrice: selected.pricePerUnit,
            discountPercent: 0,
            totalPrice: 0,
            lastPurchasePrice: null,
            reference: selected.reference,
            brand: selected.brand,
          ),
        );
      });
    }
  }

  bool get _isAdmin {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    return uid != null && StorageService().getUserRoleForUser(uid) == 'admin';
  }

  Future<void> _createNewProduct() async {
    if (!_isAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Création produit réservée à l\'administrateur.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    final Product? newProduct = await Navigator.push(
      context,
      MaterialPageRoute(builder: (ctx) => const ProductFormScreen()),
    );

    if (newProduct != null) {
      // Add the newly created product directly to the list
      final showCost = DriverPermissionService().canViewBuyingPrice;
      final defaultCost = showCost ? (newProduct.buyingPrice ?? 0.0) : 0.0;
      setState(() {
        _items.add(
          PurchaseItem(
            purchaseId: _uuid.v4(),
            productId: newProduct.id,
            productName: newProduct.name,
            quantity: 1, // Default to 1 since they just created it for this purchase
            unitPrice: defaultCost,
            discount: defaultCost,
            resalePrice: newProduct.pricePerUnit,
            discountPercent: 0,
            totalPrice: defaultCost,
            lastPurchasePrice: showCost ? newProduct.buyingPrice : null,
            reference: newProduct.reference,
            brand: newProduct.brand,
          ),
        );
      });
    }
  }

  Future<void> _completePurchase() async {
    final user = Supabase.instance.client.auth.currentUser;
    // Context Validation
    final validItems = _items.where((i) => i.quantity > 0).toList();
    if (validItems.isEmpty || _selectedSupplier == null || user == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context)!.selectSupplierAndItems),
          ),
        );
      }
      return;
    }

    // Online guard for financial purchase mutations
    if (!widget.isPreOrder && !await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Connexion internet requise pour enregistrer un achat.',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    // 1. Fetch previous debt if not pre-order
    double previousDebt = 0;
    try {
      previousDebt = await SupplierService().getDebt(_selectedSupplier!.id);
    } catch (e) {
      debugPrint('Error fetching debt: $e');
    }

    // 2. Show Payment Dialog OR Skip for PreOrder
    double paidAmount = 0.0;
    double discount = 0.0;

    if (!widget.isPreOrder) {
      if (!mounted) return;
      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SupplierPurchasePaymentDialog(
          totalAmount: _totalAmount,
          supplierName: _selectedSupplier!.name,
          supplierDebt: previousDebt,
        ),
      );

      if (result == null) return;
      paidAmount = (result['paid'] ?? 0.0).toDouble();
      discount = (result['discount'] ?? 0.0).toDouble();

      // CASH REGISTER OPEN + BALANCE VALIDATION FOR PURCHASE
      if (paidAmount > 0) {
        try {
          final cashService = CashRegisterService();
          final summary = await cashService.getCurrentCashSummary();
          if (!summary.exists || summary.isClosed) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Aucune caisse ouverte trouvée. Veuillez ouvrir votre caisse avant de payer en espèces.',
                  ),
                  backgroundColor: Colors.red,
                ),
              );
            }
            return;
          }
          if (summary.balance < paidAmount) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Solde insuffisant dans la caisse. Solde actuel: ${formatCurrency(summary.balance)}',
                  ),
                  backgroundColor: Colors.red,
                ),
              );
            }
            return; // BLOCKS THE PURCHASE
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Erreur vérification caisse: $e'),
                backgroundColor: Colors.red,
              ),
            );
          }
          return;
        }
      }
    }

    if (mounted) setState(() => _isLoading = true);

    try {
      final finalItems = validItems;

      if (widget.isPreOrder) {
        if (!mounted) return;
        // --- LOGIQUE BON DE COMMANDE (FOURNISSEUR) ---
        final saveResult = await showDialog<Map<String, dynamic>>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PreOrderSaveDialog(
            preOrderType: 'bon_commande',
            isEdit: widget.existingPreOrderId != null,
            subtotalAmount: _totalAmount,
            initialDiscount: _preOrderDiscount,
            initialValidUntil: _validUntil,
            initialStatus: _preOrderStatus,
            initialNotes: _preOrderNotes,
            initialPartyId: _selectedSupplier!.id,
            initialPartyName: _selectedSupplier!.name,
            initialPartyPhone: _selectedSupplier!.phone,
          ),
        );

        if (saveResult == null) {
          if (mounted) setState(() => _isLoading = false);
          return;
        }

        final double globalDiscount = (saveResult['discount'] as num?)?.toDouble() ?? 0.0;
        final DateTime? chosenValidUntil = saveResult['validUntil'] as DateTime?;
        final String chosenStatus = (saveResult['status'] ?? 'Brouillon').toString();
        final String chosenNotes = (saveResult['notes'] ?? '').toString();

        final double subtotal = ((_totalAmount) * 100).roundToDouble() / 100.0;
        final double clampedDiscount = globalDiscount.clamp(0.0, subtotal);
        final double netTotal = ((subtotal - clampedDiscount) * 100).roundToDouble() / 100.0;

        final preOrderService = PreOrderService();
        final String existingOrEmpty = widget.existingPreOrderId ?? '';

        final preOrderItems = finalItems.map((i) => PreOrderItem(
          preOrderId: existingOrEmpty,
          productId: i.productId,
          name: i.productName,
          quantity: i.quantity.toDouble(),
          unitPrice: i.unitPrice,
          totalPrice: i.totalPrice,
          discountPercent: i.discountPercent,
          productReference: i.reference,
          productBrand: i.brand,
        )).toList();

        final preOrder = PreOrder(
          id: existingOrEmpty,
          type: 'bon_commande', // Strict supplier isolation
          partyId: _selectedSupplier!.id,
          partyType: 'supplier',
          status: chosenStatus,
          totalAmount: netTotal,
          discount: clampedDiscount,
          notes: chosenNotes.isEmpty ? null : chosenNotes,
          validUntil: chosenValidUntil,
          createdAt: DateTime.now().toUtc(),
          createdBy: user.id,
        );

        final savedId = await preOrderService.savePreOrderAtomic(
          preOrder,
          preOrderItems,
          isEdit: widget.existingPreOrderId != null,
        );

        // --- AUTOMATIC PDF GENERATION (#BC-XXXXXXXX) ---
        String? generatedPdfPath;
        try {
          final pdfFile = await ReceiptService.generateReceipt(
            orderId: savedId,
            profile: {
              'name': _selectedSupplier!.name,
              'phone': _selectedSupplier!.phone ?? '',
            },
            items: preOrderItems.map((item) => {
                  'product_name': item.name,
                  'quantity': item.quantity,
                  'total_price': item.totalPrice,
                  'unit_price': item.unitPrice,
                  'discount_percent': item.discountPercent,
                  'reference': item.productReference,
                  'brand': item.productBrand,
                }).toList(),
            totalAmount: subtotal,
            discount: clampedDiscount,
            isPreOrder: true,
            preOrderType: 'bon_commande',
            isSupplierReceipt: true,
            validUntil: chosenValidUntil,
          );
          generatedPdfPath = pdfFile.path;
        } catch (e) {
          debugPrint('Error generating automatic PreOrder PDF: $e');
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Bon de commande enregistré avec succès'),
              backgroundColor: Colors.green,
            ),
          );
        }

        if (generatedPdfPath != null) {
          final cleanPoHex = savedId.replaceAll('-', '');
          final shortPoHex =
              (cleanPoHex.length > 8 ? cleanPoHex.substring(0, 8) : cleanPoHex)
                  .toUpperCase();
          try {
            await Share.shareXFiles(
              [XFile(generatedPdfPath)],
              text: 'Bon de Commande #BC-$shortPoHex',
            );
          } catch (e) {
            debugPrint('Error sharing PreOrder PDF: $e');
          }
        }

        if (mounted) {
          Navigator.popUntil(context, (route) => route.settings.name == '/driver_home' || route.isFirst);
        }
        return;
      }

      // --- LOGIQUE ACHAT NORMAL (ou CONVERSION ATOMIQUE) ---
      final clampedDiscount = discount < 0 ? 0.0 : (discount > _totalAmount ? _totalAmount : discount);
      final netTotal = ((_totalAmount - clampedDiscount) * 100).roundToDouble() / 100;
      final cleanPaid = ((paidAmount < 0 ? 0.0 : paidAmount) * 100).roundToDouble() / 100;
      final debtAfter = ((previousDebt + (netTotal - cleanPaid)) * 100).roundToDouble() / 100;

      String? transactionId;
      String? receiptRef;
      double receiptSubtotal = _totalAmount;
      double receiptDiscount = clampedDiscount;
      double receiptPaid = cleanPaid;
      double receiptDebtBefore = previousDebt;
      double receiptDebtAfter = debtAfter;

      if (widget.sourcePreOrderId != null) {
        // Persist edited items and discount BEFORE atomic conversion
        final preOrderService = PreOrderService();
        final poItems = finalItems
            .map((i) => PreOrderItem(
                  preOrderId: widget.sourcePreOrderId!,
                  productId: i.productId,
                  name: i.productName,
                  quantity: i.quantity.toDouble(),
                  unitPrice: i.unitPrice,
                  totalPrice: i.totalPrice,
                  discountPercent: i.discountPercent,
                  productReference: i.reference,
                  productBrand: i.brand,
                ))
            .toList();
        final updatedPo = PreOrder(
          id: widget.sourcePreOrderId!,
          type: 'bon_commande',
          partyId: _selectedSupplier!.id,
          partyType: 'supplier',
          status: _preOrderStatus,
          totalAmount: netTotal,
          discount: clampedDiscount,
          notes: _preOrderNotes,
          validUntil: _validUntil,
          createdAt: DateTime.now().toUtc(),
          createdBy: user.id,
        );
        await preOrderService.savePreOrderAtomic(
          updatedPo,
          poItems,
          isEdit: true,
        );

        final convRes = await preOrderService.convertPreOrderAtomic(
          preOrderId: widget.sourcePreOrderId!,
          amountPaid: cleanPaid,
          paymentMethod: 'Espèces',
          allowRefusedOrCancelled: true,
        );
        transactionId = convRes['transaction_id']?.toString();
        receiptRef = convRes['tx_doc_ref']?.toString();
        final rpcNet = (convRes['total_amount'] as num?)?.toDouble();
        receiptDiscount = (convRes['discount'] as num?)?.toDouble() ?? clampedDiscount;
        if (rpcNet != null) {
          receiptSubtotal = ((rpcNet + receiptDiscount) * 100).roundToDouble() / 100;
        }
        receiptPaid = (convRes['amount_paid'] as num?)?.toDouble() ?? cleanPaid;
        receiptDebtBefore = (convRes['debt_before'] as num?)?.toDouble() ?? previousDebt;
        receiptDebtAfter = (convRes['debt_after'] as num?)?.toDouble() ?? debtAfter;
      } else {
        final transactionItems = finalItems.map((item) {
          return TransactionItem(
            transactionId: _uuid.v4(),
            productId: item.productId,
            name: item.productName,
            quantity: item.quantity,
            unitPrice: item.unitPrice,
            totalPrice: item.totalPrice,
            discount: item.discountPercent,
          );
        }).toList();

        transactionId = await TransactionService().recordTransaction(
          type: 'purchase',
          partyId: _selectedSupplier!.id,
          partyType: 'supplier',
          amount: netTotal,
          amountPaid: cleanPaid,
          debtBefore: previousDebt,
          debtAfter: debtAfter,
          sellerId: user.id,
          items: transactionItems,
          discount: clampedDiscount,
        );
      }

      if (transactionId == null) {
        throw Exception('Échec de la création de la transaction.');
      }

      final displayId = receiptRef ??
          (transactionId.length > 8
              ? transactionId.substring(0, 8).toUpperCase()
              : transactionId.toUpperCase());

      // 5. Generate Receipt PDF
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: displayId,
        profile: {
          'name': _selectedSupplier!.name,
          'phone': _selectedSupplier!.phone ?? '',
          'address': _selectedSupplier!.address ?? '',
        },
        items: finalItems.map((item) {
          return {
            'product_name': item.productName,
            'quantity': item.quantity,
            'total_price': item.totalPrice,
            'unit_price': item.unitPrice, // Receipt shows Gross
            'discount_price': item.discount, // Real price shown as discounted
            'discount_percent': item.discountPercent,
            'reference': item.reference,
            'brand': item.brand,
          };
        }).toList(),
        totalAmount: receiptSubtotal,
        paidAmount: receiptPaid,
        previousDebt: receiptDebtBefore,
        discount: receiptDiscount,
        exactDebtAfter: receiptDebtAfter,
        isSupplierReceipt: true,
      );

      // 6. Success Dialog (Confirmation)
      if (mounted) {
        await showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(AppLocalizations.of(context)!.purchaseCompleted),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppLocalizations.of(context)!.purchaseIdLabel(displayId),
                ),
                Text('Supplier: ${_selectedSupplier!.name}'),
                Text(
                  AppLocalizations.of(
                    context,
                  )!.totalPurchaseLabel(formatCurrency(_totalAmount)),
                ),
                const SizedBox(height: 10),
                Text(
                  AppLocalizations.of(context)!.costTrackingEnabled,
                  style: const TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(AppLocalizations.of(context)!.inventoryUpdated),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }

      // 7. Share PDF (MUST AWAIT)
      if (!mounted) return;
      final receiptText = AppLocalizations.of(
        context,
      )!.purchaseReceipt(_selectedSupplier!.name);
      final xFile = XFile(pdfFile.path);
      await Share.shareXFiles(
        [xFile],
        text: receiptText,
      );

      // 8. Update WhatsApp status
      // 8. Update WhatsApp status (Removed - Table Deleted)
      /*
      try {
        await Supabase.instance.client
            .from('transaction_receipts')
            .update({
              'whatsapp_sent': true,
              'whatsapp_timestamp': DateTime.now().toIso8601String(),
            })
            .eq('transaction_id', transactionId);
      } catch (e) {
        debugPrint('Error updating whatsapp status: $e');
      }
      */

      if (mounted) {
        Navigator.popUntil(
          context,
          (route) => route.settings.name == '/driver_home' || route.isFirst,
        );
      }
    } catch (e) {
      debugPrint('PURCHASE PROCESS ERROR: $e');
      if (mounted) {
        String errorMsg = 'Erreur : $e';
        if (e.toString().contains('Cost tracking not configured')) {
          errorMsg = AppLocalizations.of(context)!.dbErrorCostTracking;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorMsg), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleBarcodeScan(String barcode) async {
    if (_isLoading) return;
    try {
      if (mounted) setState(() => _isLoading = true);
      final product = await import_product_service.ProductService().getProductByBarcode(barcode);
      if (product != null && mounted) {
        // Automatically add to the purchase list
        final existingItemIndex = _items.indexWhere((i) => i.productId == product.id);
        if (existingItemIndex >= 0) {
          setState(() {
            final old = _items[existingItemIndex];
            _items[existingItemIndex] = old.copyWith(
              quantity: old.quantity + 1,
              totalPrice: (old.quantity + 1) * old.discount,
            );
          });
        } else {
          final showCost = DriverPermissionService().canViewBuyingPrice;
          final defaultCost = showCost ? (product.buyingPrice ?? 0.0) : 0.0;
          setState(() {
            _items.add(PurchaseItem(
              purchaseId: '',
              productId: product.id,
              productName: product.name,
              quantity: 1,
              unitPrice: defaultCost,
              discount: defaultCost,
              totalPrice: defaultCost,
              resalePrice: product.pricePerUnit,
              reference: product.reference,
              brand: product.brand,
            ));
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${product.name} ajouté aux achats'),
            duration: const Duration(seconds: 1),
          ),
        );
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Produit introuvable pour ce code-barres'),
            backgroundColor: Colors.red,
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur de scan: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final perms = DriverPermissionService();
    final requiredPerm = widget.isPreOrder
        ? DriverPermissionKeys.purchasesBonCommande
        : DriverPermissionKeys.purchasesCreate;
    if (!perms.hasPermission(requiredPerm)) {
      return Scaffold(
        appBar: AppBar(
          title: Text(
            widget.isPreOrder ? 'Bon de Commande' : l10n.newPurchase,
          ),
        ),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Accès refusé : vous n\'avez pas l\'autorisation pour cette opération.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    return HardwareBarcodeListener(
      onBarcodeScanned: _handleBarcodeScan,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.isPreOrder
              ? (widget.existingPreOrderId != null ? 'Modifier Bon de Commande' : 'Nouveau Bon de Commande')
              : l10n.newPurchase),
        ),
        body: Column(
          children: [
            const OfflineBanner(isAdmin: false),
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
                      color: Theme.of(context).colorScheme.surface,
                      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 4),
                      ],
                    ),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        ..._supplierSuggestions.map(
                          (s) => ListTile(
                            title: Text(s.name),
                            onTap: () => _selectSupplier(s),
                          ),
                        ),
                        if (_searchController.text.isNotEmpty &&
                            DriverPermissionService().hasPermission(
                              DriverPermissionKeys.suppliersManage,
                            ) &&
                            !_supplierSuggestions.any(
                              (s) =>
                                  s.name.toLowerCase() ==
                                  _searchController.text.trim().toLowerCase(),
                            ))
                          ListTile(
                            leading: const Icon(Icons.add, color: Colors.blue),
                            title: Text(
                              l10n.createSupplier(_searchController.text),
                            ),
                            onTap: _createNewSupplier,
                          ),
                      ],
                    ),
                  ),
                  
                // Valid Until Date Picker for PreOrder
                if (widget.isPreOrder) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: _validUntil ?? DateTime.now().add(const Duration(days: 30)),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (date != null) {
                        setState(() => _validUntil = date);
                      }
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Valable jusqu\'au',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.event),
                      ),
                      child: Text(() {
                        if (_validUntil == null) {
                          return 'Sélectionner une date';
                        }
                        final iso = _validUntil!.toLocal().toString();
                        return iso.length >= 10 ? iso.substring(0, 10) : iso;
                      }()),
                    ),
                  ),
                ],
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
                  16,
                  0,
                  16,
                  80,
                ), // Space for fab/footer
                itemCount: _items.length + 1, // +1 for Add Button
                itemBuilder: (context, index) {
                  if (index == _items.length) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _selectExistingProduct,
                            icon: const Icon(Icons.search),
                            label: const Text('Select Existing Product'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.all(16),
                              textStyle: const TextStyle(fontSize: 16),
                            ),
                          ),
                          if (_isAdmin) ...[
                            const SizedBox(height: 12),
                            ElevatedButton.icon(
                              onPressed: _createNewProduct,
                              icon: const Icon(Icons.add),
                              label: const Text('Add New Product'),
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.all(16),
                                textStyle: const TextStyle(fontSize: 16),
                                backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
                                foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }

                  final item = _items[index];
                  return _PurchaseItemRow(
                    key: ValueKey(item.productId),
                    item: item,
                    l10n: l10n,
                    onChanged: (qty, price, discount) =>
                        _updateItem(index, qty, price, discount),
                  );
                },
              ),
            ),

          if (_selectedSupplier == null && !_isLoading)
            Expanded(
              child: Center(
                child: Text(
                  l10n.selectSupplier,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: _selectedSupplier != null
          ? Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 10,
                    offset: const Offset(0, -4),
                  ),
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
                            _items.where((i) => i.quantity > 0).length,
                          ),
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
                    const Spacer(),
                    ElevatedButton(
                      onPressed: _totalAmount > 0 ? _completePurchase : null,
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                        backgroundColor: Theme.of(context).colorScheme.primary,
                        foregroundColor: Theme.of(context).colorScheme.onPrimary,
                      ),
                      child: Text(
                        widget.isPreOrder 
                            ? (widget.existingPreOrderId != null ? 'Modifier le Bon de Commande' : 'Enregistrer le Bon de Commande')
                            : l10n.confirmPurchase
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
    ));
  }
}

class _PurchaseItemRow extends StatefulWidget {
  final PurchaseItem item;
  final AppLocalizations l10n;
  final Function(int qty, double price, double discount) onChanged;

  const _PurchaseItemRow({
    super.key,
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
  late TextEditingController _discountCtrl;

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(
      text: widget.item.quantity > 0 ? widget.item.quantity.toString() : '',
    );
    _priceCtrl = TextEditingController(
      text: widget.item.unitPrice > 0
          ? widget.item.unitPrice.toStringAsFixed(0)
          : '',
    ); // Bind to Net Purchase Price
    _discountCtrl = TextEditingController(
      text: widget.item.discountPercent > 0
          ? widget.item.discountPercent.toStringAsFixed(0)
          : '',
    );
  }

  @override
  void didUpdateWidget(_PurchaseItemRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.quantity.toString() != _qtyCtrl.text.trim() && widget.item.quantity > 0) {
      _qtyCtrl.text = widget.item.quantity.toString();
    } else if (widget.item.quantity == 0 && _qtyCtrl.text.trim().isNotEmpty && int.tryParse(_qtyCtrl.text.trim()) != null) {
      // Don't overwrite if user is actively typing empty
    }
    
    if (widget.item.unitPrice.toStringAsFixed(0) != _priceCtrl.text.trim() && widget.item.unitPrice > 0) {
      _priceCtrl.text = widget.item.unitPrice.toStringAsFixed(0);
    }
    
    if (widget.item.discountPercent.toStringAsFixed(0) != _discountCtrl.text.trim() && widget.item.discountPercent > 0) {
      _discountCtrl.text = widget.item.discountPercent.toStringAsFixed(0);
    }
  }

  void _notifyChange() {
    final qtyStr = _qtyCtrl.text.trim();
    final priceStr = _priceCtrl.text.replaceAll(',', '.').trim();
    final discStr = _discountCtrl.text.replaceAll('%', '').replaceAll(',', '.').trim();

    final qty = int.tryParse(qtyStr) ?? 0;
    final price = double.tryParse(priceStr) ?? 0.0;
    final discount = double.tryParse(discStr) ?? 0.0;
    widget.onChanged(qty, price, discount);
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _priceCtrl.dispose();
    _discountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canViewBuying = DriverPermissionService().canViewBuyingPrice;
    // Check for price warning only when buying_price visibility is granted
    final currentPrice = double.tryParse(_priceCtrl.text) ?? 0.0;
    final showWarning =
        canViewBuying &&
        widget.item.lastPurchasePrice != null &&
        currentPrice != widget.item.lastPurchasePrice &&
        currentPrice > 0;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.item.productName,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            if (widget.item.reference != null &&
                widget.item.reference!.isNotEmpty)
              Text(
                widget.item.reference!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                ),
              ),
            if (widget.item.brand != null && widget.item.brand!.isNotEmpty)
              Text(
                widget.item.brand!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontStyle: FontStyle.italic,
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _qtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: widget.l10n.qty,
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
                      labelText: widget.l10n.unitPrice,
                      isDense: true,
                      helperText: canViewBuying &&
                              widget.item.lastPurchasePrice != null
                          ? widget.l10n.lastPrice(
                              formatCurrency(widget.item.lastPurchasePrice!),
                            )
                          : null,
                    ),
                    onChanged: (_) => _notifyChange(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _discountCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: widget.l10n.discountPercentShort,
                      isDense: true,
                      suffixText: '%',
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
                    const Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: Colors.orange,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        widget.l10n.priceChangedWarning(
                          formatCurrency(widget.item.lastPurchasePrice!),
                          formatCurrency(currentPrice),
                        ),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontSize: 12,
                        ),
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
  final _stockService = StockService();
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
      final uid = Supabase.instance.client.auth.currentUser?.id;
      final isAdmin =
          uid != null && StorageService().getUserRoleForUser(uid) == 'admin';
      final cached = await _stockService.getCachedProducts(isAdmin: isAdmin);
      if (cached.isNotEmpty && mounted) {
        setState(() {
          _allProducts = cached;
          _filteredProducts = cached;
          _isLoading = false;
        });
      }
      final ws = await _stockService.getStockProducts(isAdmin: isAdmin);
      if (mounted) {
        setState(() {
          _allProducts = ws.products;
          _filteredProducts = ws.products;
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

  Future<void> _scanBarcode() async {
    final scannedCode = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const QrScannerScreen(returnCodeOnly: true),
      ),
    );

    if (scannedCode != null && scannedCode is String) {
      // Find product in _allProducts
      final product = _allProducts.firstWhere(
        (p) => p.barcode == scannedCode,
        orElse: () => Product(id: 'NOT_FOUND', name: '', pricePerUnit: 0, piecesPerCarton: 1, pricePerCarton: 0),
      );

      if (product.id != 'NOT_FOUND') {
        // Product exists, return it to DriverPurchaseScreen
        if (mounted) Navigator.pop(context, product);
      } else {
        final uid = Supabase.instance.client.auth.currentUser?.id;
        final isAdmin =
            uid != null && StorageService().getUserRoleForUser(uid) == 'admin';
        if (!mounted) return;
        if (!isAdmin) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Produit introuvable ($scannedCode). Demandez à l\'administrateur de le créer.',
              ),
              backgroundColor: Colors.orange,
            ),
          );
          return;
        }
        // Admin only: show option to create
        final create = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Produit Introuvable'),
            content: Text('Aucun produit trouvé avec le code $scannedCode. Voulez-vous le créer ?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Créer')),
            ],
          ),
        );

        if (create == true) {
          if (!mounted) return;
          final newProduct = await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (ctx) => ProductFormScreen(initialBarcode: scannedCode),
            ),
          );

          if (newProduct != null && mounted) {
            // Return the newly created product to the purchase screen
            Navigator.pop(context, newProduct);
          }
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16.0),
          child: Row(
            children: [
              Expanded(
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
              const SizedBox(width: 12),
              Container(
                height: 56, // Match TextField height
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: IconButton(
                  icon: const Icon(Icons.qr_code_scanner, color: Colors.white),
                  onPressed: _scanBarcode,
                ),
              ),
            ],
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
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (product.reference != null &&
                          product.reference!.isNotEmpty)
                        Text(
                          product.reference!,
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 12,
                          ),
                        ),
                      if (product.brand != null && product.brand!.isNotEmpty)
                        Text(
                          product.brand!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.primary,
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                  onTap: () => Navigator.pop(context, product),
                );
              },
            ),
          ),
      ],
    );
  }
}
