import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../models/product.dart';
import '../providers/cart_provider.dart';
import '../services/pre_order_service.dart';
import '../services/driver_permission_service.dart';
import '../services/profile_service.dart';
import '../services/receipt_service.dart';
import '../services/storage_service.dart';
import '../services/supplier_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import '../widgets/pre_order_convert_dialog.dart';
import 'category_screen.dart';
import 'driver_purchase_screen.dart';

class PreOrderDetailScreen extends StatefulWidget {
  final String preOrderId;

  const PreOrderDetailScreen({super.key, required this.preOrderId});

  @override
  State<PreOrderDetailScreen> createState() => _PreOrderDetailScreenState();
}

class _PreOrderDetailScreenState extends State<PreOrderDetailScreen> {
  bool _isLoading = true;
  PreOrder? _preOrder;
  List<PreOrderItem> _items = [];
  Map<String, Product> _catalogProducts = {};
  String _partyName = 'Chargement...';
  String? _partyPhone;
  String? _partyAddress;
  double _partyDebt = 0.0;
  String? _callerRole;

  @override
  void initState() {
    super.initState();
    _loadDetails();
  }

  Future<void> _loadDetails() async {
    setState(() => _isLoading = true);
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid != null && _callerRole == null) {
        final callerProf =
            await ProfileService().getProfileOffline(uid) ??
            await ProfileService().getProfile(uid);
        _callerRole = callerProf?.role.name;
      }

      final data = await PreOrderService().getPreOrderById(widget.preOrderId);
      if (data != null) {
        _preOrder = data['order'] as PreOrder;
        _items = (data['items'] as List<PreOrderItem>?) ?? [];
        _catalogProducts =
            (data['catalogProducts'] as Map<String, Product>?) ?? {};

        if (_preOrder!.type == 'bon_commande') {
          final supplier = await SupplierService().getSupplierById(
            _preOrder!.partyId,
          );
          _partyName = supplier?.name ?? 'Fournisseur inconnu';
          _partyPhone = supplier?.phone;
          _partyAddress = supplier?.address;
          _partyDebt = supplier?.totalDebt ?? 0.0;
        } else {
          final profile =
              await ProfileService().getProfile(_preOrder!.partyId) ??
              await ProfileService().getProfileOffline(_preOrder!.partyId);
          _partyName = profile?.name ?? 'Client inconnu';
          _partyPhone = profile?.phone;
          _partyAddress = profile?.address;
          _partyDebt = profile?.totalDebt ?? 0.0;
        }
      }
    } catch (e) {
      debugPrint('Error loading preorder details: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool get _canManageDocument {
    if (_preOrder == null || _preOrder!.isConverted) return false;
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null
        ? (StorageService().getUserRoleForUser(uid) ?? _callerRole)
        : _callerRole;
    if (role == 'admin') return true;
    final docPerm = _preOrder!.type == 'bon_commande'
        ? DriverPermissionKeys.purchasesBonCommande
        : DriverPermissionKeys.salesDevis;
    return uid != null &&
        _preOrder!.createdBy == uid &&
        DriverPermissionService().hasPermission(docPerm);
  }

  bool get _canConvertDocument {
    if (_preOrder == null || _preOrder!.isConverted) return false;
    final convertPerm = _preOrder!.type == 'devis'
        ? DriverPermissionKeys.salesPos
        : DriverPermissionKeys.purchasesCreate;
    return _canManageDocument &&
        DriverPermissionService().hasPermission(convertPerm);
  }

  Future<void> _convertAtomically() async {
    if (_preOrder == null) return;
    if (!_canManageDocument) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Accès refusé : vous ne pouvez convertir que vos propres documents.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_preOrder!.isOfflineUnsynced) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Action bloquée : Vous devez synchroniser ce document avant de le convertir (connexion requise).',
          ),
          backgroundColor: Colors.red,
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }

    if (_preOrder!.isConverted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ce document a déjà été converti.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final convInput = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PreOrderConvertDialog(
        preOrder: _preOrder!,
        items: _items,
        catalogProducts: _catalogProducts,
        partyName: _partyName,
        currentDebt: _partyDebt,
      ),
    );

    if (convInput == null || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final res = await PreOrderService().convertPreOrderAtomic(
        preOrderId: _preOrder!.id,
        amountPaid: (convInput['amountPaid'] as num?)?.toDouble() ?? 0.0,
        paymentMethod: (convInput['paymentMethod'] ?? 'Espèces').toString(),
        registerId: convInput['registerId'] as String?,
        notes: (convInput['notes'] as String?)?.isNotEmpty == true
            ? convInput['notes'].toString()
            : null,
        allowRefusedOrCancelled: convInput['allowRefusedOrCancelled'] == true,
      );

      final String txDocRef = (res['tx_doc_ref'] ?? '').toString();
      final String txId = (res['transaction_id'] ?? '').toString();
      final double paid = (res['amount_paid'] as num?)?.toDouble() ?? 0.0;
      final double debtBefore =
          (res['debt_before'] as num?)?.toDouble() ?? _partyDebt;
      final double debtAfter =
          (res['debt_after'] as num?)?.toDouble() ?? _partyDebt;
      final double netAmount =
          (res['total_amount'] as num?)?.toDouble() ?? _preOrder!.totalAmount;
      final double disc =
          (res['discount'] as num?)?.toDouble() ?? _preOrder!.discount;
      final double subtotal = _items.fold<double>(
        0.0,
        (sum, i) => sum + i.totalPrice,
      );

      try {
        final pdfFile = await ReceiptService.generateReceipt(
          orderId: txDocRef.isNotEmpty ? txDocRef : txId,
          profile: {
            'name': _partyName,
            'phone': _partyPhone ?? '',
            'address': _partyAddress ?? '',
          },
          items: _items
              .map(
                (item) => {
                  'product_name': item.name,
                  'quantity': item.quantity.toInt(),
                  'unit_price': item.unitPrice,
                  'total_price': item.totalPrice,
                  'discount_percent': item.discountPercent,
                  'reference': item.productReference,
                  'brand': item.productBrand,
                },
              )
              .toList(),
          totalAmount: subtotal > 0 ? subtotal : netAmount,
          paidAmount: paid,
          previousDebt: debtBefore,
          discount: disc,
          paymentMethod: (convInput['paymentMethod'] ?? 'Espèces').toString(),
          isSupplierReceipt: _preOrder!.type == 'bon_commande',
          exactDebtAfter: debtAfter,
        );
        await Share.shareXFiles(
          [XFile(pdfFile.path)],
          text:
              '${_preOrder!.type == 'devis' ? 'Facture' : 'Achat'} $txDocRef - $_partyName',
        );
      } catch (pdfErr) {
        debugPrint('⚠️ Erreur PDF post-conversion: $pdfErr');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${_preOrder!.docRef} converti en $txDocRef avec succès !',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
      await _loadDetails();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur conversion : $e'),
            backgroundColor: Colors.red,
          ),
        );
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _changeStatus(String newStatus) async {
    if (_preOrder == null ||
        _preOrder!.status == newStatus ||
        !_canManageDocument) {
      return;
    }
    setState(() => _isLoading = true);
    try {
      await PreOrderService().updatePreOrderStatus(_preOrder!.id, newStatus);
      await _loadDetails();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Statut mis à jour : $newStatus'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur changement statut : $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _generateAndSharePdf() async {
    if (_preOrder == null) return;

    setState(() => _isLoading = true);
    try {
      final subtotal = _items.fold<double>(
        0,
        (sum, item) => sum + item.totalPrice,
      );

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: _preOrder!.id,
        profile: {
          'name': _partyName,
          'phone': _partyPhone ?? '',
          'address': _partyAddress ?? '',
        },
        items: _items
            .map(
              (item) => {
                'product_name': item.name,
                'quantity': item.quantity,
                'unit_price': item.unitPrice,
                'total_price': item.totalPrice,
                'discount': item.discountPercent > 0
                    ? (item.unitPrice *
                          (item.discountPercent / 100) *
                          item.quantity)
                    : 0.0,
                'reference': item.productReference,
                'brand': item.productBrand,
              },
            )
            .toList(),
        totalAmount: subtotal,
        discount: _preOrder!.discount,
        isPreOrder: true,
        preOrderType: _preOrder!.type,
        isSupplierReceipt: _preOrder!.type == 'bon_commande',
        validUntil: _preOrder!.validUntil,
      );

      final xFile = XFile(pdfFile.path);
      await Share.shareXFiles(
        [xFile],
        text:
            '${_preOrder!.type == 'devis' ? 'Facture Proforma' : 'Bon de Commande'} ${_preOrder!.docRef}',
      );
    } catch (e) {
      debugPrint('Error generating PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erreur PDF: $e')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _openEdit() async {
    if (_preOrder == null || !_canManageDocument) return;

    if (_preOrder!.type == 'bon_commande') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DriverPurchaseScreen(
            isPreOrder: true,
            preOrderType: 'bon_commande',
            existingPreOrderId: _preOrder!.id,
            existingPreOrderValidUntil: _preOrder!.validUntil,
          ),
        ),
      );
      _loadDetails();
      return;
    }

    final provider = Provider.of<CartProvider>(context, listen: false);
    provider.clear();
    for (final item in _items) {
      final catProd = item.productId != null
          ? _catalogProducts[item.productId!]
          : null;
      provider.addPreOrderItem(item, catalogProduct: catProd);
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CategoryScreen(
          isDriverSale: true,
          isPreOrder: true,
          preOrderType: 'devis',
          existingPreOrderId: _preOrder!.id,
          existingPreOrderValidUntil: _preOrder!.validUntil,
          initialCustomerId: _preOrder!.partyId,
          initialCustomerName: _partyName,
          initialCustomerPhone: _partyPhone,
          existingPreOrderDiscount: _preOrder!.discount,
          existingPreOrderNotes: _preOrder!.notes,
          existingPreOrderStatus: _preOrder!.status,
        ),
      ),
    );
    _loadDetails();
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Converti':
        return Colors.indigo;
      case 'Confirmé':
        return Colors.green;
      case 'Envoyé':
        return Colors.blue;
      case 'Refusé':
      case 'Annulé':
        return Colors.red;
      default:
        return Colors.orange.shade800;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_preOrder == null) {
      return const Scaffold(body: Center(child: Text('Document introuvable.')));
    }

    final subtotal = _items.fold<double>(0.0, (sum, i) => sum + i.totalPrice);
    final isExpired = _preOrder!.isExpired;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Text(
              _preOrder!.type == 'devis' ? 'Proforma' : 'Bon de Cmd',
              style: const TextStyle(fontSize: 18),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                _preOrder!.docRef,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: Colors.blue.shade800,
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: _generateAndSharePdf,
            tooltip: 'Partager PDF',
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadDetails),
          if (_preOrder!.isOfflineUnsynced)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: Colors.red.shade50,
              child: const Row(
                children: [
                  Icon(Icons.cloud_off, color: Colors.red, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Document hors-ligne : synchronisez-le avant de convertir.',
                      style: TextStyle(
                        color: Colors.red,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Header Card
          Container(
            padding: const EdgeInsets.all(16),
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_preOrder!.type == 'devis' ? 'Client' : 'Fournisseur'}: $_partyName',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          if (_partyPhone != null && _partyPhone!.isNotEmpty)
                            Text(
                              'Tél: $_partyPhone',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          const SizedBox(height: 4),
                          Text(
                            'Date: ${_preOrder!.createdAt.toLocal().toString().substring(0, 16)}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          if (_preOrder!.validUntil != null) ...[
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Icon(
                                  isExpired
                                      ? Icons.warning_amber_rounded
                                      : Icons.event,
                                  size: 16,
                                  color: isExpired
                                      ? Colors.red
                                      : Colors.grey[700],
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  isExpired
                                      ? 'Expiré le ${_preOrder!.formattedValidUntil}'
                                      : 'Valable jusqu\'au ${_preOrder!.formattedValidUntil}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: isExpired
                                        ? Colors.red
                                        : Colors.grey[700],
                                    fontWeight: isExpired
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: _statusColor(
                                    _preOrder!.status,
                                  ).withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Statut: ${_preOrder!.status}',
                                  style: TextStyle(
                                    color: _statusColor(_preOrder!.status),
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (_preOrder!.discount > 0) ...[
                          Text(
                            'S/T: ${formatCurrency(subtotal)}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                            ),
                          ),
                          Text(
                            'Rem: -${formatCurrency(_preOrder!.discount)}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.red,
                            ),
                          ),
                        ],
                        Text(
                          formatCurrency(_preOrder!.totalAmount),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                if (_preOrder!.notes != null &&
                    _preOrder!.notes!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Notes : ${_preOrder!.notes}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
                if (_canManageDocument && !_preOrder!.isOfflineUnsynced) ...[
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children:
                          const [
                                'Brouillon',
                                'Envoyé',
                                'Confirmé',
                                'Refusé',
                                'Annulé',
                              ]
                              .map((st) => st)
                              .toList()
                              .map(
                                (st) => Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    label: Text(
                                      st,
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                    selected: _preOrder!.status == st,
                                    onSelected: (sel) {
                                      if (sel && _preOrder!.status != st) {
                                        _changeStatus(st);
                                      }
                                    },
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                              )
                              .toList(),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Items List
          Expanded(
            child: ListView.builder(
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                return ListTile(
                  title: Text(
                    item.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Qté: ${item.quantity.toInt()} × ${formatCurrency(item.unitPrice)}'
                    '${item.discountPercent > 0 ? ' (-${item.discountPercent.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}%)' : ''}',
                  ),
                  trailing: Text(
                    formatCurrency(item.totalPrice),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: !_preOrder!.isConverted
          ? Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_canConvertDocument)
                    ElevatedButton.icon(
                      onPressed: _convertAtomically,
                      icon: const Icon(Icons.shopping_cart_checkout),
                      label: Text(
                        'CONVERTIR EN ${_preOrder!.type == 'devis' ? 'VENTE' : 'ACHAT'}',
                      ),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        backgroundColor: Theme.of(context).colorScheme.primary,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  if (_canManageDocument) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _openEdit,
                            icon: const Icon(Icons.edit),
                            label: const Text('Modifier'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Supprimer'),
                                  content: Text(
                                    'Voulez-vous vraiment supprimer ${_preOrder!.docRef} ?',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('Annuler'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      style: TextButton.styleFrom(
                                        foregroundColor: Colors.red,
                                      ),
                                      child: const Text('Supprimer'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true) {
                                try {
                                  await PreOrderService().deletePreOrder(
                                    _preOrder!.id,
                                  );
                                  if (context.mounted) Navigator.pop(context);
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Erreur suppression: $e'),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              }
                            },
                            icon: const Icon(Icons.delete),
                            label: const Text('Supprimer'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              foregroundColor: Colors.red,
                              side: const BorderSide(color: Colors.red),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            )
          : null,
    );
  }
}
