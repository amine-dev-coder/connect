import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../models/product.dart';
import '../providers/cart_provider.dart';
import '../services/pre_order_service.dart';
import '../services/driver_permission_service.dart';
import '../services/profile_service.dart';
import '../services/supplier_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import 'category_screen.dart';
import 'driver_purchase_screen.dart';
import 'pre_order_detail_screen.dart';

class PreOrderListScreen extends StatefulWidget {
  const PreOrderListScreen({super.key});

  @override
  State<PreOrderListScreen> createState() => _PreOrderListScreenState();
}

class _PreOrderListScreenState extends State<PreOrderListScreen> {
  bool _isLoading = true;
  List<PreOrder> _preOrders = [];
  Map<String, String> _fallbackPartyNames = {};
  String _filterType = 'devis'; // 'devis' or 'bon_commande'
  String _filterStatus = 'Tous';
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  static const List<String> _statusOptions = [
    'Tous',
    'Brouillon',
    'Envoyé',
    'Confirmé',
    'Converti',
    'Refusé',
    'Annulé',
  ];

  @override
  void initState() {
    super.initState();
    final perms = DriverPermissionService();
    if (!perms.hasPermission(DriverPermissionKeys.salesDevis) &&
        perms.hasPermission(DriverPermissionKeys.purchasesBonCommande)) {
      _filterType = 'bon_commande';
    }
    _loadPreOrders();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPreOrders() async {
    setState(() => _isLoading = true);
    try {
      final orders = await PreOrderService().getPreOrders(type: _filterType);
      // Only look up party names locally for offline unsynced rows lacking partyName
      final Map<String, String> missingNames = {};
      for (final o in orders) {
        if ((o.partyName == null || o.partyName!.isEmpty) && o.partyId.isNotEmpty) {
          if (o.type == 'bon_commande') {
            final s = await SupplierService().getSupplierById(o.partyId);
            if (s != null) missingNames[o.id] = s.name;
          } else {
            final p = await ProfileService().getProfileOffline(o.partyId);
            if (p != null) missingNames[o.id] = p.name;
          }
        }
      }

      if (mounted) {
        setState(() {
          _preOrders = orders;
          _fallbackPartyNames = missingNames;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading pre-orders: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  List<PreOrder> get _filteredOrders {
    final q = _searchQuery.trim().toLowerCase();
    return _preOrders.where((o) {
      if (_filterStatus != 'Tous' && o.status != _filterStatus) return false;
      if (q.isEmpty) return true;
      final party = (o.partyName ?? _fallbackPartyNames[o.id] ?? '').toLowerCase();
      final phone = (o.partyPhone ?? '').toLowerCase();
      final ref = o.docRef.toLowerCase();
      final notes = (o.notes ?? '').toLowerCase();
      return party.contains(q) || phone.contains(q) || ref.contains(q) || notes.contains(q);
    }).toList();
  }

  (Color bg, Color fg) _statusColors(String status) {
    switch (status) {
      case 'Converti':
        return (const Color(0xFFE0E7FF), const Color(0xFF3730A3));
      case 'Confirmé':
        return (const Color(0xFFD1FAE5), const Color(0xFF047857));
      case 'Envoyé':
        return (const Color(0xFFDBEAFE), const Color(0xFF1D4ED8));
      case 'Refusé':
      case 'Annulé':
        return (const Color(0xFFFEE2E2), const Color(0xFFDC2626));
      case 'Brouillon':
      default:
        return (const Color(0xFFFEF3C7), const Color(0xFFB45309));
    }
  }

  Widget _buildStatusBadge(String status, bool isSynced) {
    final (bg, fg) = _statusColors(status);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isSynced)
          const Padding(
            padding: EdgeInsets.only(right: 4.0),
            child: Tooltip(
              message: 'Hors ligne (en attente de synchro)',
              child: Icon(Icons.cloud_off, size: 16, color: Colors.red),
            ),
          ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            status,
            style: TextStyle(fontSize: 11.5, color: fg, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  Future<void> _openEditOrder(PreOrder order) async {
    final itemsAndOrder = await PreOrderService().getPreOrderById(order.id);
    if (itemsAndOrder == null || !mounted) return;

    final loadedOrder = itemsAndOrder['order'] as PreOrder;
    final List<PreOrderItem> oldItems = itemsAndOrder['items'] as List<PreOrderItem>;
    final Map<String, Product> catalogMap =
        (itemsAndOrder['catalogProducts'] as Map<String, Product>?) ?? {};

    if (loadedOrder.type == 'bon_commande') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DriverPurchaseScreen(
            isPreOrder: true,
            preOrderType: 'bon_commande',
            existingPreOrderId: loadedOrder.id,
            existingPreOrderValidUntil: loadedOrder.validUntil,
          ),
        ),
      );
      _loadPreOrders();
      return;
    }

    // Customer Facture Proforma edit: preserve party context, notes, discount, status & catalog product fields
    String? partyName = order.partyName ?? _fallbackPartyNames[order.id];
    String? partyPhone = order.partyPhone;
    if ((partyName == null || partyName.isEmpty) && loadedOrder.partyId.isNotEmpty) {
      final profile = await ProfileService().getProfileOffline(loadedOrder.partyId) ??
          await ProfileService().getProfile(loadedOrder.partyId);
      partyName = profile?.name;
      partyPhone = profile?.phone;
    }

    if (!mounted) return;
    final provider = Provider.of<CartProvider>(context, listen: false);
    provider.clear();
    for (final item in oldItems) {
      final catProd = item.productId != null ? catalogMap[item.productId!] : null;
      provider.addPreOrderItem(item, catalogProduct: catProd);
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CategoryScreen(
          isDriverSale: true,
          isPreOrder: true,
          preOrderType: 'devis',
          existingPreOrderId: loadedOrder.id,
          existingPreOrderValidUntil: loadedOrder.validUntil,
          initialCustomerId: loadedOrder.partyId,
          initialCustomerName: partyName,
          initialCustomerPhone: partyPhone,
          existingPreOrderDiscount: loadedOrder.discount,
          existingPreOrderNotes: loadedOrder.notes,
          existingPreOrderStatus: loadedOrder.status,
        ),
      ),
    );
    _loadPreOrders();
  }

  Future<void> _confirmAndDelete(PreOrder order) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer'),
        content: Text('Voulez-vous vraiment supprimer ${order.docRef} ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      try {
        await PreOrderService().deletePreOrder(order.id);
        _loadPreOrders();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Erreur suppression: $e'), backgroundColor: Colors.red),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredOrders;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Documents Commerciaux'),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync),
            onPressed: () async {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Synchronisation en cours...')),
              );
              await PreOrderService().syncPendingPreOrders();
              _loadPreOrders();
            },
          ),
        ],
        bottom: () {
          final perms = DriverPermissionService();
          final canDevis = perms.hasPermission(DriverPermissionKeys.salesDevis);
          final canBon = perms.hasPermission(
            DriverPermissionKeys.purchasesBonCommande,
          );
          if (!canDevis && !canBon) return null;
          final segments = <ButtonSegment<String>>[
            if (canDevis)
              const ButtonSegment(
                value: 'devis',
                label: Text('Factures Proforma'),
              ),
            if (canBon)
              const ButtonSegment(
                value: 'bon_commande',
                label: Text('Bons de Cmd'),
              ),
          ];
          if (segments.length < 2) return null;
          return PreferredSize(
            preferredSize: const Size.fromHeight(54),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: SegmentedButton<String>(
                segments: segments,
                selected: {_filterType},
                onSelectionChanged: (Set<String> newSelection) {
                  setState(() {
                    _filterType = newSelection.first;
                    _filterStatus = 'Tous';
                  });
                  _loadPreOrders();
                },
              ),
            ),
          );
        }(),
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadPreOrders),
          // Search & status filters
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: _filterType == 'devis'
                    ? 'Rechercher #PRO-, client, téléphone...'
                    : 'Rechercher #BC-, fournisseur, téléphone...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onChanged: (v) => setState(() => _searchQuery = v),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              itemCount: _statusOptions.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, i) {
                final st = _statusOptions[i];
                final selected = _filterStatus == st;
                return ChoiceChip(
                  label: Text(st, style: const TextStyle(fontSize: 12)),
                  selected: selected,
                  onSelected: (_) => setState(() => _filterStatus = st),
                  visualDensity: VisualDensity.compact,
                );
              },
            ),
          ),

          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? const Center(child: Text('Aucun document trouvé.'))
                    : RefreshIndicator(
                        onRefresh: _loadPreOrders,
                        child: ListView.builder(
                          padding: const EdgeInsets.only(bottom: 84),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final order = filtered[index];
                            final partyLabel = order.partyName ??
                                _fallbackPartyNames[order.id] ??
                                (order.type == 'bon_commande' ? 'Fournisseur' : 'Client');
                            final isExpired = order.isExpired;
                            final isAdminShared =
                                order.type == 'devis' && order.createdByRole == 'admin';

                            return Card(
                              margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PreOrderDetailScreen(preOrderId: order.id),
                                    ),
                                  ).then((_) => _loadPreOrders());
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: order.type == 'devis'
                                                  ? const Color(0xFFDBEAFE)
                                                  : const Color(0xFFE0E7FF),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              order.docRef,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.bold,
                                                color: order.type == 'devis'
                                                    ? const Color(0xFF1D4ED8)
                                                    : const Color(0xFF4338CA),
                                              ),
                                            ),
                                          ),
                                          if (isAdminShared) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.purple.shade50,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                'Admin',
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.bold,
                                                  color: Colors.purple.shade700,
                                                ),
                                              ),
                                            ),
                                          ],
                                          const Spacer(),
                                          _buildStatusBadge(order.status, !order.isOfflineUnsynced),
                                          if (!order.isConverted && (order.canEdit || order.canDelete))
                                            PopupMenuButton<String>(
                                              padding: EdgeInsets.zero,
                                              onSelected: (value) {
                                                if (value == 'edit') {
                                                  _openEditOrder(order);
                                                } else if (value == 'delete') {
                                                  _confirmAndDelete(order);
                                                }
                                              },
                                              itemBuilder: (context) => [
                                                if (order.canEdit)
                                                  const PopupMenuItem(
                                                    value: 'edit',
                                                    child: Row(
                                                      children: [
                                                        Icon(Icons.edit, size: 18),
                                                        SizedBox(width: 8),
                                                        Text('Modifier'),
                                                      ],
                                                    ),
                                                  ),
                                                if (order.canDelete)
                                                  const PopupMenuItem(
                                                    value: 'delete',
                                                    child: Row(
                                                      children: [
                                                        Icon(Icons.delete, color: Colors.red, size: 18),
                                                        SizedBox(width: 8),
                                                        Text('Supprimer', style: TextStyle(color: Colors.red)),
                                                      ],
                                                    ),
                                                  ),
                                              ],
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              partyLabel,
                                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Text(
                                            formatCurrency(order.totalAmount),
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                              color: Theme.of(context).colorScheme.primary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          Text(
                                            order.createdAt.toLocal().toString().substring(0, 16),
                                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                                          ),
                                          if (order.discount > 0) ...[
                                            const SizedBox(width: 8),
                                            Text(
                                              '• Remise: ${formatCurrency(order.discount)}',
                                              style: const TextStyle(fontSize: 11.5, color: Colors.blueGrey),
                                            ),
                                          ],
                                        ],
                                      ),
                                      if (order.validUntil != null) ...[
                                        const SizedBox(height: 4),
                                        Row(
                                          children: [
                                            Icon(
                                              isExpired ? Icons.warning_amber_rounded : Icons.event,
                                              size: 14,
                                              color: isExpired ? Colors.red : Colors.grey[700],
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              isExpired
                                                  ? 'Expiré le ${order.formattedValidUntil}'
                                                  : 'Valable jusqu\'au ${order.formattedValidUntil}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: isExpired ? Colors.red : Colors.grey[700],
                                                fontWeight: isExpired ? FontWeight.bold : FontWeight.normal,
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
                          },
                        ),
                      ),
          ),
        ],
      ),
      floatingActionButton: DriverPermissionService().hasPermission(
        _filterType == 'devis'
            ? DriverPermissionKeys.salesDevis
            : DriverPermissionKeys.purchasesBonCommande,
      )
          ? FloatingActionButton.extended(
              onPressed: () {
                Provider.of<CartProvider>(context, listen: false).clear();

                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) {
                      if (_filterType == 'bon_commande') {
                        return const DriverPurchaseScreen(
                          isPreOrder: true,
                          preOrderType: 'bon_commande',
                        );
                      } else {
                        return const CategoryScreen(
                          isDriverSale: true,
                          isPreOrder: true,
                          preOrderType: 'devis',
                        );
                      }
                    },
                  ),
                ).then((_) => _loadPreOrders());
              },
              icon: const Icon(Icons.add),
              label: Text(
                _filterType == 'devis' ? 'Nouvelle Proforma' : 'Nouveau Bon',
              ),
            )
          : null,
    );
  }
}
