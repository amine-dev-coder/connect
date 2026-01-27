import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../services/local_storage_service.dart';
import '../utils/formatters.dart';
import '../services/receipt_service.dart';
import 'package:printing/printing.dart';

class AllOrdersScreen extends StatefulWidget {
  const AllOrdersScreen({super.key});

  @override
  State<AllOrdersScreen> createState() => _AllOrdersScreenState();
}

class _AllOrdersScreenState extends State<AllOrdersScreen> {
  List<Map<String, dynamic>> _orders = [];
  Set<String> _selectedOrderIds = {};
  bool _isSelectionMode = false;
  bool _isLoading = true;
  final _localStorage = LocalStorageService();

  @override
  void initState() {
    super.initState();
    _loadLocalThenFetch();
  }

  Future<void> _loadLocalThenFetch() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      final localOrders = await _localStorage.getLocalArchive(user.id);
      if (localOrders.isNotEmpty) {
        setState(() {
          _orders = localOrders;
          // Sort local orders immediately
          _orders.sort((a, b) =>
              b['created_at'].toString().compareTo(a['created_at'].toString()));
          _isLoading = false;
        });
      }
    }
    _fetchOrders();
  }

  Future<void> _fetchOrders() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    if (_orders.isEmpty) {
      setState(() => _isLoading = true);
    }

    try {
      final response = await Supabase.instance.client
          .from('orders')
          .select()
          .eq('customer_id', user.id)
          .order('created_at', ascending: false);

      final List<Map<String, dynamic>> remoteOrders =
          List<Map<String, dynamic>>.from(response as List);

      // Save to local archive
      for (var order in remoteOrders) {
        await _localStorage.saveOrderToLocalArchive(order, user.id);
      }

      final localOrders = await _localStorage.getLocalArchive(user.id);

      final Map<String, Map<String, dynamic>> mergedMap = {};

      // 1. Add all local
      for (var order in localOrders) {
        mergedMap[order['id'].toString()] = order;
      }

      // 2. Add/Overwrite with remote
      for (var order in remoteOrders) {
        mergedMap[order['id'].toString()] = order;
      }

      final List<Map<String, dynamic>> mergedList = mergedMap.values.toList();
      mergedList.sort((a, b) =>
          b['created_at'].toString().compareTo(a['created_at'].toString()));

      if (mounted) {
        setState(() {
          _orders = mergedList;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching orders: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return PopScope(
      canPop: !_isSelectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_isSelectionMode) {
          setState(() {
            _isSelectionMode = false;
            _selectedOrderIds.clear();
          });
        }
      },
      child: Scaffold(
        appBar: BrandedAppBar(
          title: Text(_isSelectionMode
              ? '${_selectedOrderIds.length} sélectionnés'
              : l10n.deliveryArchive),
          showToggles: false,
          leading: _isSelectionMode
              ? IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    setState(() {
                      _isSelectionMode = false;
                      _selectedOrderIds.clear();
                    });
                  },
                )
              : null,
          actions: [
            if (_isSelectionMode) ...[
              if (_selectedOrderIds.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red),
                  onPressed: _handleBatchDeletion,
                  tooltip: 'Delete Selected',
                ),
            ] else
              IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  setState(() => _isSelectionMode = true);
                },
                tooltip: 'Enter Selection Mode',
              ),
          ],
        ),
        body: Column(
          children: [
            if (_isSelectionMode && _orders.isNotEmpty)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                child: Row(
                  children: [
                    Checkbox(
                      value: _selectedOrderIds.length == _orders.length &&
                          _orders.isNotEmpty,
                      onChanged: (val) {
                        setState(() {
                          if (val == true) {
                            _selectedOrderIds =
                                _orders.map((o) => o['id'].toString()).toSet();
                          } else {
                            _selectedOrderIds.clear();
                          }
                        });
                      },
                    ),
                    const Text('Tout sélectionner',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _fetchOrders,
                child: _isLoading && _orders.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : _orders.isEmpty
                        ? Center(child: Text(l10n.noProducts))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _orders.length,
                            itemBuilder: (context, index) {
                              final order = _orders[index];
                              final orderId = order['id'].toString();
                              final isSelected =
                                  _selectedOrderIds.contains(orderId);

                              if (_isSelectionMode) {
                                return Card(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  child: CheckboxListTile(
                                    value: isSelected,
                                    onChanged: (val) {
                                      setState(() {
                                        if (val == true) {
                                          _selectedOrderIds.add(orderId);
                                        } else {
                                          _selectedOrderIds.remove(orderId);
                                        }
                                      });
                                    },
                                    title: Text(
                                        '${l10n.orderId}: #${orderId.substring(0, 5)}'),
                                    subtitle: Text(
                                      '${order['created_at'].toString().split('T')[0]} ${order['created_at'].toString().split('T')[1].split('.')[0].substring(0, 5)} • ${_getStatusLabel(order, l10n)}',
                                    ),
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                  ),
                                );
                              }

                              return Card(
                                margin: const EdgeInsets.only(bottom: 12),
                                child: ListTile(
                                  onTap: () => _showOrderDetails(order, l10n),
                                  title: Text(
                                      '${l10n.orderId}: #${orderId.substring(0, 5)}'),
                                  subtitle: Text(
                                    '${order['created_at'].toString().split('T')[0]} ${order['created_at'].toString().split('T')[1].split('.')[0].substring(0, 5)} • ${_getStatusLabel(order, l10n)}',
                                  ),
                                  trailing: const Icon(Icons.chevron_right),
                                ),
                              );
                            },
                          ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showDeletionFlow() async {
    final l10n = AppLocalizations.of(context)!;

    // Step 1: Choose Deletion Scope
    final scope = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Archive'),
        content: const Text('Delete one order or all orders?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'single'),
            child: const Text('Single Order'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'all'),
            child: const Text('All Orders'),
          ),
        ],
      ),
    );

    if (scope == null) return;

    if (scope == 'single') {
      await _handleSingleDeletionFlow(l10n);
    } else {
      await _handleAllDeletionFlow(l10n);
    }
  }

  Future<void> _handleSingleDeletionFlow(AppLocalizations l10n) async {
    // Let user select one specific order
    final selectedOrder = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Select Order to Delete'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: _orders.length,
            itemBuilder: (context, index) {
              final order = _orders[index];
              return ListTile(
                title: Text('#${order['id'].toString().substring(0, 8)}'),
                subtitle: Text(order['created_at'].toString().split('T')[0]),
                onTap: () => Navigator.pop(context, order),
              );
            },
          ),
        ),
      ),
    );

    if (selectedOrder == null) return;

    // Step 2: Choose Action
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choose Action'),
        content:
            Text('Order #${selectedOrder['id'].toString().substring(0, 8)}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'download'),
            child: const Text('Download then Delete'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'delete'),
            child: const Text('Delete Only'),
          ),
        ],
      ),
    );

    if (action == null) return;

    if (action == 'download') {
      await _viewReceipt(selectedOrder);
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      await _localStorage.deleteOrderFromLocalArchive(
          selectedOrder['id'].toString(), user.id);
      await _fetchOrders(); // Refresh list
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Order removed from local storage')),
        );
      }
    }
  }

  Future<void> _handleBatchDeletion() async {
    if (_selectedOrderIds.isEmpty) return;

    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Supprimer ${_selectedOrderIds.length} commandes'),
        content: const Text(
            'Voulez-vous télécharger les reçus avant de supprimer ces commandes de l\'archive locale ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'download'),
            child: const Text('Télécharger puis Supprimer'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'delete'),
            child: const Text('Supprimer Uniquement'),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
          ),
        ],
      ),
    );

    if (action == null) return;

    if (action == 'download') {
      try {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) =>
              const Center(child: CircularProgressIndicator()),
        );

        final selectedOrdersList = _orders
            .where((o) => _selectedOrderIds.contains(o['id'].toString()))
            .toList();
        final profile = {'name': 'Commande Archive', 'phone': ''};

        final pdfFile = await ReceiptService.generateBatchReceipt(
          orders: selectedOrdersList,
          profile: profile,
        );

        if (mounted) {
          Navigator.pop(context); // hide loading
          await Printing.layoutPdf(onLayout: (_) => pdfFile.readAsBytes());
        }
      } catch (e) {
        if (mounted) {
          Navigator.pop(context); // hide loading
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Error: $e')));
        }
        return;
      }
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      for (var id in _selectedOrderIds) {
        await _localStorage.deleteOrderFromLocalArchive(id, user.id);
      }
      setState(() {
        _selectedOrderIds.clear();
        _isSelectionMode = false;
      });
      await _fetchOrders();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Commandes supprimées de l\'archive locale')),
        );
      }
    }
  }

  Future<void> _handleAllDeletionFlow(AppLocalizations l10n) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete All Orders'),
        content: const Text(
            'Are you sure you want to delete all archived orders from local storage?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'download'),
            child: const Text('Download All then Delete'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'delete'),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (action == null) return;

    if (action == 'download') {
      try {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) =>
              const Center(child: CircularProgressIndicator()),
        );

        final profile = {
          'name': 'Customer Archive',
          'phone': '',
        };

        final pdfFile = await ReceiptService.generateBatchReceipt(
          orders: _orders,
          profile: profile,
        );

        if (mounted) {
          Navigator.pop(context); // hide loading
          await Printing.layoutPdf(onLayout: (_) => pdfFile.readAsBytes());
        }
      } catch (e) {
        if (mounted) {
          Navigator.pop(context); // hide loading
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Error: $e')));
        }
        return; // Don't delete if download failed
      }
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      await _localStorage.clearLocalArchive(user.id);
      await _fetchOrders();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Local archive cleared')),
        );
      }
    }
  }

  Future<void> _showOrderDetails(
      Map<String, dynamic> order, AppLocalizations l10n) async {
    final items = (order['items'] as List?) ?? [];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        maxChildSize: 0.9,
        minChildSize: 0.5,
        expand: false,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '#${order['id'].toString().substring(0, 8).toUpperCase()}',
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    _buildDetailRow(l10n.status, _getStatusLabel(order, l10n)),
                    if (order['status'] == 'shipped' &&
                        order['delivery_date'] != null)
                      _buildDetailRow('Prévue le',
                          order['delivery_date'].toString().split('T')[0]),
                    _buildDetailRow(l10n.deliveryDate,
                        order['created_at'].toString().split('T')[0]),
                    const SizedBox(height: 16),
                    const Text('Produits',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    ...items.map((item) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                  '${item['product_name']} x${item['quantity']}'),
                              Text(formatCurrency(
                                  (item['total_price'] as num).toDouble())),
                            ],
                          ),
                        )),
                    const Divider(height: 32),
                    _buildDetailRow(
                        l10n.total,
                        formatCurrency(
                            (order['total_amount'] as num).toDouble()),
                        isBold: true),
                    if (order['paid_amount'] != null)
                      _buildDetailRow(
                          l10n.paidAmount,
                          formatCurrency(
                              (order['paid_amount'] as num).toDouble())),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => _viewReceipt(order),
                  icon: const Icon(Icons.receipt_long),
                  label: const Text('Voir le Reçu (PDF)'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailRow(String label, String value, {bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.grey)),
          Text(value,
              style: TextStyle(
                  fontWeight: isBold ? FontWeight.bold : FontWeight.normal)),
        ],
      ),
    );
  }

  Future<void> _viewReceipt(Map<String, dynamic> order) async {
    final l10n = AppLocalizations.of(context)!;

    // We need profile info for receipt, let's try to get it from current user or order metadata if available
    // For now, minimal profile info
    final profile = {
      'name': 'Customer',
      'phone': '',
    };

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(child: CircularProgressIndicator()),
      );

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: order['id'].toString().substring(0, 8).toUpperCase(),
        profile: profile,
        items: List<Map<String, dynamic>>.from(order['items'] as List),
        totalAmount: (order['total_amount'] as num).toDouble(),
        paidAmount: order['paid_amount'] != null
            ? (order['paid_amount'] as num).toDouble()
            : null,
      );

      if (mounted) {
        Navigator.pop(context); // hide loading
        await Printing.layoutPdf(onLayout: (_) => pdfFile.readAsBytes());
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // hide loading
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  String _getStatusLabel(Map<String, dynamic> order, AppLocalizations l10n) {
    final status = order['status'];
    switch (status) {
      case 'delivered':
        return l10n.delivered;
      case 'shipped':
        if (order['delivery_date'] != null) {
          return 'Acceptée - Prévue: ${order['delivery_date'].toString().split('T')[0]}';
        }
        return l10n.shipped;
      case 'pending':
        return l10n.pending;
      default:
        return status ?? '';
    }
  }
}
