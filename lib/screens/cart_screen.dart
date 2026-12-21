import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:share_plus/share_plus.dart';
import '../providers/cart_provider.dart';
import '../utils/formatters.dart';
import '../l10n/app_localizations.dart';
import '../services/receipt_service.dart';
import '../services/order_service.dart' as import_order_service;
import '../services/product_service.dart';
import '../widgets/payment_confirmation_dialog.dart';
import '../services/profile_service.dart';
import '../services/transaction_service.dart';
import '../models/transaction_item.dart';
import '../widgets/hardware_barcode_listener.dart';
import '../widgets/offline_banner.dart';
import '../widgets/pre_order_save_dialog.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../services/pre_order_service.dart' as import_pre_order_service;
import '../services/driver_permission_service.dart';
import '../services/storage_service.dart';
import '../utils/constants.dart';

class CartScreen extends StatefulWidget {
  final bool isDriverSale;
  final bool isPreOrder;
  final String? preOrderType;
  final String? sourcePreOrderId;
  final String? initialCustomerId;
  final String? initialCustomerName;
  final String? initialCustomerPhone;
  final String? existingPreOrderId;
  final DateTime? existingPreOrderValidUntil;
  final DateTime? sourcePreOrderValidUntil;
  final double? existingPreOrderDiscount;
  final String? existingPreOrderNotes;
  final String? existingPreOrderStatus;

  const CartScreen({
    super.key,
    this.isDriverSale = false,
    this.isPreOrder = false,
    this.preOrderType,
    this.sourcePreOrderId,
    this.initialCustomerId,
    this.initialCustomerName,
    this.initialCustomerPhone,
    this.existingPreOrderId,
    this.existingPreOrderValidUntil,
    this.sourcePreOrderValidUntil,
    this.existingPreOrderDiscount,
    this.existingPreOrderNotes,
    this.existingPreOrderStatus,
  });

  @override
  State<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends State<CartScreen> {
  bool _isLoading = false;
  bool _isStaffCaller = false;
  final _amountController = TextEditingController();
  DateTime? _validUntil;

  bool get _effectiveIsDriverSale => widget.isDriverSale && _isStaffCaller;
  bool get _effectiveIsPreOrder => widget.isPreOrder && _isStaffCaller;

  @override
  void initState() {
    super.initState();
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    _isStaffCaller =
        role == AppConstants.roleAdmin || role == AppConstants.roleDriver;

    if (_effectiveIsPreOrder) {
      if (widget.existingPreOrderValidUntil != null) {
        _validUntil = widget.existingPreOrderValidUntil;
      } else if (widget.existingPreOrderId == null) {
        _validUntil = DateTime.now().add(const Duration(days: 30));
      }
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _processOrderAndShare() async {
    if (_isLoading) return; // Prevent double-tap recursion
    if (_effectiveIsPreOrder &&
        !DriverPermissionService().hasPermission(
          DriverPermissionKeys.salesDevis,
        )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Accès refusé : création de devis non autorisée.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (_effectiveIsDriverSale &&
        !_effectiveIsPreOrder &&
        !DriverPermissionService().hasPermission(
          DriverPermissionKeys.salesPos,
        )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Accès refusé : vente directe non autorisée.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (mounted) setState(() => _isLoading = true);

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    final cart = Provider.of<CartProvider>(context, listen: false);

    // SAFETY: Prevent dialog crash if total is invalid
    if (cart.totalAmount.isNaN ||
        cart.totalAmount.isInfinite ||
        cart.totalAmount < 0) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Erreur: Montant total invalide (${cart.totalAmount})',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    // =========================================================================
    // PROFORMA (CLIENT) DEDICATED FLOW: Uses PreOrderSaveDialog & save_pre_order_atomic
    // =========================================================================
    if (_effectiveIsPreOrder) {
      try {
        final saveDialogResult = await showDialog<Map<String, dynamic>>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PreOrderSaveDialog(
            preOrderType: 'devis',
            isEdit: widget.existingPreOrderId != null,
            subtotalAmount: cart.totalAmount,
            initialDiscount: widget.existingPreOrderDiscount ?? 0.0,
            initialValidUntil: _validUntil ?? widget.existingPreOrderValidUntil,
            initialStatus: widget.existingPreOrderStatus ?? 'Brouillon',
            initialNotes: widget.existingPreOrderNotes,
            initialPartyId: widget.initialCustomerId,
            initialPartyName: widget.initialCustomerName,
            initialPartyPhone: widget.initialCustomerPhone,
          ),
        );

        if (saveDialogResult == null) {
          if (mounted) setState(() => _isLoading = false);
          return;
        }

        final String targetPartyId = (saveDialogResult['partyId'] ?? '')
            .toString();
        final String targetName = (saveDialogResult['name'] ?? 'Client')
            .toString();
        final String targetPhone = (saveDialogResult['phone'] ?? '').toString();
        final double globalDiscount =
            (saveDialogResult['discount'] as num?)?.toDouble() ?? 0.0;
        final DateTime? validUntil =
            saveDialogResult['validUntil'] as DateTime?;
        final String status = (saveDialogResult['status'] ?? 'Brouillon')
            .toString();
        final String notes = (saveDialogResult['notes'] ?? '').toString();

        final double subtotal =
            ((cart.totalAmount) * 100).roundToDouble() / 100.0;
        final double clampedDiscount = globalDiscount.clamp(0.0, subtotal);
        final double netTotal =
            ((subtotal - clampedDiscount) * 100).roundToDouble() / 100.0;

        final preOrder = PreOrder(
          id: widget.existingPreOrderId ?? '',
          partyId: targetPartyId,
          partyType: 'customer',
          type: 'devis', // Strict customer proforma isolation
          totalAmount: netTotal,
          discount: clampedDiscount,
          notes: notes.isEmpty ? null : notes,
          createdAt: DateTime.now().toUtc(),
          createdBy: user.id,
          status: status,
          validUntil: validUntil,
        );

        final items = cart.items.values.map((item) {
          return PreOrderItem(
            id: '',
            preOrderId: widget.existingPreOrderId ?? '',
            productId: item.product.id,
            name: item.product.name,
            quantity: item.quantity.toDouble(),
            unitPrice: item.effectiveUnitPrice,
            totalPrice: item.totalPrice,
            discountPercent: item.discountPercent,
            productBrand: item.product.brand,
            productReference: item.product.reference,
          );
        }).toList();

        final savedId = await import_pre_order_service.PreOrderService()
            .savePreOrderAtomic(
              preOrder,
              items,
              isEdit: widget.existingPreOrderId != null,
            );

        // Generate & share #PRO-XXXXXXXX Proforma PDF
        try {
          final pdfFile = await ReceiptService.generateReceipt(
            orderId: savedId,
            profile: {'name': targetName, 'phone': targetPhone},
            items: items
                .map(
                  (item) => {
                    'product_name': item.name,
                    'quantity': item.quantity,
                    'unit_price': item.unitPrice,
                    'total_price': item.totalPrice,
                    'discount': item.discountPercent > 0
                        ? (item.unitPrice *
                              (item.discountPercent / 100.0) *
                              item.quantity)
                        : 0.0,
                    'reference': item.productReference,
                    'brand': item.productBrand,
                  },
                )
                .toList(),
            totalAmount: subtotal,
            discount: clampedDiscount,
            isPreOrder: true,
            preOrderType: 'devis',
            validUntil: validUntil,
          );
          await Share.shareXFiles(
            [XFile(pdfFile.path)],
            text:
                'Facture Proforma #PRO-${savedId.replaceAll('-', '').substring(0, 8).toUpperCase()}',
          );
        } catch (e) {
          debugPrint('⚠️ Erreur PDF Proforma: $e');
        }

        cart.clear();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Facture Proforma enregistrée avec succès !'),
              backgroundColor: Colors.green,
            ),
          );
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Erreur Proforma: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
      return;
    }

    late Map<String, dynamic> profileData;
    String customerId;
    double previousDebt = 0;
    double discount = 0;
    double paidAmount = 0;

    // Calculate amounts first
    if (_effectiveIsDriverSale) {
      // Show payment dialog
      Map<String, dynamic>? result;
      try {
        result = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (context) => PaymentConfirmationDialog(
            totalAmount: cart.totalAmount,
            isDirectSale: true,
            isPreOrder: _effectiveIsPreOrder,
            initialCustomerId: widget.initialCustomerId,
            initialName: widget.initialCustomerName,
            initialPhone: widget.initialCustomerPhone,
            sourcePreOrderValidUntil: widget.sourcePreOrderValidUntil,
          ),
        );
      } catch (e) {
        debugPrint('DIALOG CRASH: $e');
        return;
      }
      if (result == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      paidAmount = (result['paid'] ?? 0.0).toDouble();
      discount = (result['discount'] ?? 0.0).toDouble();
      final customerName = result['name'] ?? 'Walk-in Customer';
      final customerPhone = result['phone'] ?? '';
      final customerAddress = result['address'] ?? '';
      final selectedCustomerId = result['customerId'];
      final wilayaId = result['wilayaId'];
      final communeId = result['communeId'];

      try {
        customerId =
            selectedCustomerId ??
            await ProfileService()
                .getOrCreateCustomer(
                  name: customerName,
                  phone: customerPhone,
                  address: customerAddress,
                  wilayaId: wilayaId,
                  communeId: communeId,
                )
                .timeout(const Duration(seconds: 8));

        if (!mounted) return;
      } catch (e) {
        customerId = const Uuid().v4();
      }

      try {
        previousDebt = await import_order_service.OrderService()
            .getDebt(customerId)
            .timeout(const Duration(seconds: 8), onTimeout: () => 0.0);

        if (!mounted) return;
      } catch (e) {
        previousDebt = 0.0;
      }

      profileData = {
        'name': customerName,
        'phone': customerPhone,
        'address': customerAddress,
      };
    } else {
      // Customer Mode
      customerId = user.id;
      Map<String, dynamic>? profileSelection;
      try {
        profileSelection = await Supabase.instance.client
            .from('profiles')
            .select('name, address, phone')
            .eq('id', user.id)
            .maybeSingle()
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        profileSelection = null;
      }

      if (!mounted) return;

      profileData =
          profileSelection ?? {'name': 'User', 'address': '', 'phone': ''};

      try {
        previousDebt = await import_order_service.OrderService()
            .getDebt(customerId)
            .timeout(const Duration(seconds: 8), onTimeout: () => 0.0);

        if (!mounted) return;
      } catch (e) {
        previousDebt = 0.0;
      }
    }

    final orderService = import_order_service.OrderService();

    try {
      String transactionIdOrOrderId;
      double effectiveReceiptTotal = cart.totalAmount;
      List<Map<String, dynamic>>? serverReceiptItems;

      if (_effectiveIsDriverSale) {
        final double clampedDiscount = discount < 0
            ? 0.0
            : (discount > cart.totalAmount ? cart.totalAmount : discount);
        final double netSaleAmount =
            ((cart.totalAmount - clampedDiscount) * 100).roundToDouble() / 100;
        final double cleanPaidAmount =
            ((paidAmount < 0 ? 0.0 : paidAmount) * 100).roundToDouble() / 100;

        if (widget.sourcePreOrderId != null) {
          // Atomic server-side conversion path (prevents double conversion & keeps source='devis', discount, logs)
          final convRes = await import_pre_order_service.PreOrderService()
              .convertPreOrderAtomic(
                preOrderId: widget.sourcePreOrderId!,
                amountPaid: cleanPaidAmount,
                paymentMethod: 'Espèces',
                allowRefusedOrCancelled: true,
              );
          if (!mounted) return;
          transactionIdOrOrderId =
              (convRes['transaction_id'] ?? const Uuid().v4()).toString();
        } else {
          // Find grand total including debt (products + debt - discount)
          final grandTotal = netSaleAmount + previousDebt;

          // Debt After = Grand Total - Paid Amount
          final debtAfter =
              ((grandTotal - cleanPaidAmount) * 100).roundToDouble() / 100;

          // Map cart items to TransactionItem to record them in transaction_items
          final txItems = cart.items.values.map((item) {
            return TransactionItem(
              transactionId: '', // Will be assigned by service
              productId: item.product.id,
              name: item.product.name,
              quantity: item.quantity,
              unitPrice: item.effectiveUnitPrice,
              totalPrice: item.totalPrice,
              discount: item.discountPercent,
              productBrand: item.product.brand,
              productReference: item.product.reference,
            );
          }).toList();

          final realTxId = await TransactionService().recordTransaction(
            type: 'sale',
            partyId: customerId,
            partyType: 'customer',
            amount: netSaleAmount,
            amountPaid: cleanPaidAmount,
            debtBefore: previousDebt,
            debtAfter: debtAfter,
            sellerId: user.id, // Auth ID
            status: 'delivered', // Required by safety guard for direct sales
            discount: clampedDiscount,
            notes: 'Direct Sale: ${profileData['name']}',
            items: txItems,
          );

          if (!mounted) return;

          debugPrint(
            '✅ [CartScreen] Vrai UUID de transaction capturé : $realTxId',
          );
          transactionIdOrOrderId =
              realTxId ?? const Uuid().v4(); // TRUE UUID for DB relations
        }
      } else {
        // Customer Mode: Place Order strictly through server-priced create_customer_order RPC
        final orderItems = cart.items.values.map((item) {
          final catalogUnitPrice =
              (item.product.piecesPerCarton > 0 &&
                      item.quantity >= item.product.piecesPerCarton
                  ? item.product.pricePerCarton
                  : item.product.pricePerUnit)
                  .toDouble();
          return {
            'product_id': item.product.id,
            'product_name': item.product.name,
            'quantity': item.quantity,
            'unit_price': catalogUnitPrice,
            'total_price':
                ((catalogUnitPrice * item.quantity) * 100).roundToDouble() /
                100,
            'discount_percent': 0.0,
            'brand': item.product.brand ?? '',
            'reference': item.product.reference ?? '',
          };
        }).toList();

        final orderRes = await orderService.createCustomerOrder(
          orderItems,
          customerId: customerId,
          fallbackTotal: orderItems.fold<double>(
            0.0,
            (sum, it) => sum + ((it['total_price'] as num?)?.toDouble() ?? 0.0),
          ),
        );
        transactionIdOrOrderId = orderRes['id'].toString();
        effectiveReceiptTotal =
            (orderRes['total_amount'] as num?)?.toDouble() ??
            effectiveReceiptTotal;
        if (orderRes['items'] is List) {
          serverReceiptItems = List<Map<String, dynamic>>.from(
            (orderRes['items'] as List).whereType<Map>(),
          );
        }

        // ✅ Wait for Sync if ID is offline
        if (transactionIdOrOrderId.startsWith('offline_')) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Synchronisation avec le serveur...'),
                duration: Duration(seconds: 2),
              ),
            );
          }

          final syncedId = await orderService.waitForSync(
            transactionIdOrOrderId,
            timeoutSeconds: 20,
          );

          if (syncedId.startsWith('offline_')) {
            if (mounted) {
              final proceed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Mode Hors-ligne'),
                  content: const Text(
                    'Impossible de synchroniser avec le serveur pour le moment. Le reçu sera marqué "Offline". Voulez-vous continuer ?',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('ATTENDRE'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('PARTAGER QUAND MÊME'),
                    ),
                  ],
                ),
              );
              if (proceed != true) {
                if (mounted) setState(() => _isLoading = false);
                return;
              }
            }
          } else {
            transactionIdOrOrderId = syncedId;
          }
        }
      }

      // --- PHASE 3: Staff-only PreOrder conversion status check ---
      if (_isStaffCaller &&
          widget.sourcePreOrderId != null &&
          !_effectiveIsDriverSale) {
        try {
          await import_pre_order_service.PreOrderService()
              .convertPreOrderToSale(
                widget.sourcePreOrderId!,
                transactionIdOrOrderId,
              );
        } catch (e) {
          debugPrint('Erreur conversion statut Devis: $e');
        }
      } else if (widget.sourcePreOrderId != null && _effectiveIsDriverSale) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Vente enregistrée. Facture Proforma convertie atomiquement !',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
      // ----------------------------------------------------

      // 3. Generate PDF
      // Use a custom string for display if Driver Sale, else use order UUID prefix
      final rawIdLen = transactionIdOrOrderId.length;
      final shortOrderId = (rawIdLen > 8
              ? transactionIdOrOrderId.substring(0, 8)
              : transactionIdOrOrderId)
          .toUpperCase();
      final tsStr = DateTime.now().millisecondsSinceEpoch.toString();
      final displayId = _effectiveIsDriverSale
          ? 'SALE_${tsStr.length > 4 ? tsStr.substring(4) : tsStr}'
          : shortOrderId;

      debugPrint(
        '🖨️ [CartScreen] Génération du PDF avec Display ID : $displayId',
      );

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: displayId,
        profile: profileData,
        items:
            serverReceiptItems ??
            cart.items.values
                .map(
                  (item) => {
                    'product_name': item.product.name,
                    'quantity': item.quantity,
                    'total_price': item.totalPrice,
                    'reference': item.product.reference,
                    'brand': item.product.brand,
                  },
                )
                .toList(),
        totalAmount: effectiveReceiptTotal,
        paidAmount: paidAmount,
        previousDebt: previousDebt,
        discount: discount,
        isPendingOrder: !_effectiveIsDriverSale && !_effectiveIsPreOrder,
        createdAt: DateTime.now(),
      );

      // 4. Debt and cashbox updates for direct driver sales are handled atomically
      // by Postgres triggers on transactions insert (no duplicate client writes).
      cart.clear();

      // 5. Non-blocking confirmation + quick receipt share action
      final xFile = XFile(pdfFile.path);
      final successText =
          _effectiveIsDriverSale ? 'Vente terminée' : 'Commande envoyée';

      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              backgroundColor: Colors.green.shade700,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 6),
              content: Text('$successText • Reçu #$displayId prêt'),
              action: SnackBarAction(
                label: 'Partager',
                textColor: Colors.white,
                onPressed: () {
                  Share.shareXFiles(
                    [xFile],
                    text: 'Reçu #$displayId — ${profileData['name']}',
                  );
                },
              ),
            ),
          );
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (e) {
      debugPrint('PROCESS ERROR: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur: $e'), backgroundColor: Colors.red),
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
      final product = await ProductService().getProductByBarcode(barcode);
      if (product != null && mounted) {
        Provider.of<CartProvider>(context, listen: false).addItem(product, 1);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${product.name} ajouté au panier'),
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
          SnackBar(
            content: Text('Erreur de scan: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return HardwareBarcodeListener(
      onBarcodeScanned: _handleBarcodeScan,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _effectiveIsPreOrder
                ? (widget.existingPreOrderId != null
                      ? 'Modifier Facture Proforma'
                      : 'Nouvelle Facture Proforma')
                : AppLocalizations.of(context)!.cart,
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.delete_sweep),
              onPressed: () {
                showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(AppLocalizations.of(context)!.clearCart),
                    content: Text(
                      AppLocalizations.of(context)!.clearCartConfirm,
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(AppLocalizations.of(context)!.no),
                      ),
                      TextButton(
                        onPressed: () {
                          Provider.of<CartProvider>(
                            context,
                            listen: false,
                          ).clear();
                          Navigator.of(ctx).pop();
                        },
                        child: Text(AppLocalizations.of(context)!.yes),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
        body: Consumer<CartProvider>(
          builder: (ctx, cart, child) {
            if (cart.itemCount == 0) {
              return Center(
                child: Text(AppLocalizations.of(context)!.cartEmpty),
              );
            }
            return Column(
              children: [
                const OfflineBanner(isAdmin: false),
                Expanded(
                  child: ListView.builder(
                    itemCount: cart.items.length,
                    itemBuilder: (ctx, i) {
                      final item = cart.items.values.toList()[i];
                      return _CartItemRow(
                        key: ValueKey(item.product.id),
                        item: item,
                        showDiscount:
                            (_effectiveIsDriverSale || _effectiveIsPreOrder) &&
                            DriverPermissionService().hasPermission(
                              DriverPermissionKeys.salesCustomDiscount,
                            ),
                        onRemove: () => cart.removeItem(item.product.id),
                        onUpdateQuantity: (qty) =>
                            cart.addItem(item.product, qty),
                        onUpdateDiscount: (discount) =>
                            cart.updateItemDiscount(item.product.id, discount),
                      );
                    },
                  ),
                ),
                SafeArea(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          MediaQuery.of(context).size.height *
                          0.5, // Prevent overflow on small POS screens
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(30),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 20,
                            offset: const Offset(0, -10),
                          ),
                        ],
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_effectiveIsPreOrder) ...[
                              Row(
                                children: [
                                  const Icon(Icons.event, color: Colors.grey),
                                  const SizedBox(width: 8),
                                  const Text(
                                    'Valable jusqu\'au : ',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Expanded(
                                    child: InkWell(
                                      onTap: () async {
                                        final selectedDate =
                                            await showDatePicker(
                                              context: context,
                                              initialDate:
                                                  _validUntil ??
                                                  DateTime.now().add(
                                                    const Duration(days: 30),
                                                  ),
                                              firstDate: DateTime.now(),
                                              lastDate: DateTime.now().add(
                                                const Duration(days: 365 * 5),
                                              ),
                                            );
                                        if (selectedDate != null && mounted) {
                                          setState(() {
                                            _validUntil = selectedDate;
                                          });
                                        }
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 8,
                                          horizontal: 12,
                                        ),
                                        decoration: BoxDecoration(
                                          border: Border.all(
                                            color: Colors.grey.shade300,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Text(
                                          _validUntil != null
                                              ? _validUntil!
                                                    .toLocal()
                                                    .toString()
                                                    .substring(0, 10)
                                              : 'Sélectionner une date',
                                          style: const TextStyle(fontSize: 16),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                            ],
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    AppLocalizations.of(context)!.total,
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Text(
                                  formatCurrency(cart.totalAmount),
                                  style: TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w900,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(
                              width: double
                                  .infinity, // Fixed height issue by removing height: 60 and letting it wrap or be flexible
                              child: _isLoading
                                  ? const Center(
                                      child: CircularProgressIndicator(),
                                    )
                                  : ElevatedButton(
                                      onPressed: _processOrderAndShare,
                                      style: ElevatedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 16,
                                        ),
                                        backgroundColor: Theme.of(
                                          context,
                                        ).colorScheme.primary,
                                        foregroundColor: Colors.white,
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            18,
                                          ),
                                        ),
                                      ),
                                      child: Text(
                                        _effectiveIsPreOrder
                                            ? 'Enregistrer le ${widget.preOrderType == 'devis' ? 'Devis' : 'Bon de Commande'}'
                                            : (_effectiveIsDriverSale
                                                  ? AppLocalizations.of(
                                                      context,
                                                    )!.completeSale
                                                  : AppLocalizations.of(
                                                      context,
                                                    )!.confirmOrder),
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 1,
                                        ),
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CartItemRow extends StatefulWidget {
  final CartItem item;
  final bool showDiscount;
  final VoidCallback onRemove;
  final Function(int) onUpdateQuantity;
  final Function(double) onUpdateDiscount;

  const _CartItemRow({
    super.key,
    required this.item,
    this.showDiscount = false,
    required this.onRemove,
    required this.onUpdateQuantity,
    required this.onUpdateDiscount,
  });

  @override
  State<_CartItemRow> createState() => _CartItemRowState();
}

class _CartItemRowState extends State<_CartItemRow> {
  late TextEditingController _controller;
  late TextEditingController _discountController;
  Timer? _debounce;
  Timer? _discountDebounce;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.item.quantity.toString());
    final initialDiscountStr = widget.item.discountPercent == 0
        ? ''
        : widget.item.discountPercent
              .toStringAsFixed(1)
              .replaceAll(RegExp(r'\.0$'), '');
    _discountController = TextEditingController(text: initialDiscountStr);
  }

  @override
  void didUpdateWidget(_CartItemRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Sync controller if external change (e.g. from buttons) happens
    if (widget.item.quantity.toString() != _controller.text &&
        (_debounce == null || !_debounce!.isActive)) {
      _controller.text = widget.item.quantity.toString();
    }

    final discountStr = widget.item.discountPercent == 0
        ? ''
        : widget.item.discountPercent
              .toStringAsFixed(1)
              .replaceAll(RegExp(r'\.0$'), '');
    if (discountStr != _discountController.text &&
        (_discountDebounce == null || !_discountDebounce!.isActive)) {
      _discountController.text = discountStr;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _discountController.dispose();
    _debounce?.cancel();
    _discountDebounce?.cancel();
    super.dispose();
  }

  void _onQtyChanged(String value) {
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (value.isEmpty) return;
      final qty = int.tryParse(value);
      if (qty != null) {
        if (qty <= 0) {
          widget.onUpdateQuantity(1);
          _controller.text = '1';
        } else {
          widget.onUpdateQuantity(qty);
        }
      }
    });
  }

  void _onDiscountChanged(String value) {
    if (_discountDebounce?.isActive ?? false) _discountDebounce!.cancel();
    _discountDebounce = Timer(const Duration(milliseconds: 300), () {
      if (value.isEmpty) {
        widget.onUpdateDiscount(0.0);
        return;
      }
      final parsed = double.tryParse(value.replaceAll(',', '.'));
      if (parsed != null && parsed >= 0 && parsed <= 100) {
        widget.onUpdateDiscount(parsed);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final product = widget.item.product;
    final cartons = widget.item.cartons;
    final units = widget.item.units;

    return Dismissible(
      key: ValueKey(product.id),
      direction: DismissDirection.endToStart,
      background: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.error,
          borderRadius: BorderRadius.circular(20),
        ),
        alignment: Alignment.centerRight,
        child: const Icon(Icons.delete_outline, color: Colors.white, size: 32),
      ),
      onDismissed: (_) => widget.onRemove(),
      child: Card(
        elevation: 0,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: Theme.of(
              context,
            ).colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Product Icon
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.inventory_2_outlined,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              const SizedBox(width: 12),

              // Product Info (Flexible to prevent overlap)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      "${product.name}${product.brand != null && product.brand!.isNotEmpty ? ' ${product.brand}' : ''}",
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (product.reference != null &&
                        product.reference!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4.0),
                        child: Text(
                          product.reference!,
                          style: const TextStyle(
                            color: Colors.blueGrey,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    const SizedBox(height: 4),
                    Text(
                      AppLocalizations.of(
                        context,
                      )!.cartonUnitFormat(cartons, units),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 4),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${AppLocalizations.of(context)!.unitPrice}: ${formatCurrency(widget.item.totalPrice / widget.item.quantity)}',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      formatCurrency(widget.item.totalPrice),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 8),

              // Quantity Controls
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildQtyButton(Icons.remove, () {
                          if (widget.item.quantity > 1) {
                            final newQty = widget.item.quantity - 1;
                            widget.onUpdateQuantity(newQty);
                            _controller.text = newQty.toString();
                          }
                        }),
                        SizedBox(
                          width: 40,
                          child: TextField(
                            controller: _controller,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(vertical: 8),
                              border: InputBorder.none,
                            ),
                            onChanged: _onQtyChanged,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                          ),
                        ),
                        _buildQtyButton(Icons.add, () {
                          final newQty = widget.item.quantity + 1;
                          widget.onUpdateQuantity(newQty);
                          _controller.text = newQty.toString();
                        }),
                      ],
                    ),
                  ),
                  if (widget.showDiscount) ...[
                    const SizedBox(height: 8),

                    // Remise % Input
                    Container(
                      width: 110,
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Colors.grey.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(left: 8.0),
                            child: Text(
                              'Remise',
                              style: TextStyle(fontSize: 12, color: Colors.grey),
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _discountController,
                              keyboardType: const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              decoration: const InputDecoration(
                                hintText: '0',
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                  vertical: 6,
                                  horizontal: 2,
                                ),
                                border: InputBorder.none,
                              ),
                              onTap: () {
                                if (_discountController.text.isNotEmpty) {
                                  _discountController.selection = TextSelection(
                                    baseOffset: 0,
                                    extentOffset: _discountController.text.length,
                                  );
                                }
                              },
                              onChanged: _onDiscountChanged,
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(right: 8.0),
                            child: Text(
                              '%',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.grey,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: Theme.of(
                        context,
                      ).colorScheme.error.withValues(alpha: 0.7),
                      size: 22,
                    ),
                    onPressed: widget.onRemove,
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQtyButton(IconData icon, VoidCallback onPressed) {
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Icon(icon, size: 16),
      ),
    );
  }
}
