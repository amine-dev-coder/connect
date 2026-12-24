import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../services/local_storage_service.dart';
import '../utils/formatters.dart';
import '../services/receipt_service.dart';
import 'package:printing/printing.dart';
import '../services/profile_service.dart';
import '../services/database_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/storage_service.dart';
import '../utils/constants.dart';

class AllOrdersScreen extends StatefulWidget {
  final String? customerId;
  final String? customerName;

  const AllOrdersScreen({super.key, this.customerId, this.customerName});

  @override
  State<AllOrdersScreen> createState() => _AllOrdersScreenState();
}

class _AllOrdersScreenState extends State<AllOrdersScreen> {
  List<Map<String, dynamic>> _orders = [];
  Set<String> _selectedOrderIds = {};
  bool _isSelectionMode = false;
  bool _isLoading = true;
  final _localStorage = LocalStorageService();
  final _profileService = ProfileService();
  final _dbService = DatabaseService();
  final _cacheService = PersistentCacheService();
  String? _resolvedTargetId;

  bool get _isStaffCaller {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) return false;
    final role = StorageService().getUserRoleForUser(uid);
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  final ScrollController _scrollController = ScrollController();
  int _offset = 0;
  final int _limit = 20;
  bool _hasMore = true;
  bool _isFetchingMore = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadLocalThenFetch();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
      if (!_isLoading && !_isFetchingMore && _hasMore) {
        _fetchMoreOrders();
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _shortId(String raw, {int len = 8}) {
    final clean = raw.replaceFirst(RegExp(r'^(?:offline_|temp_)'), '');
    if (clean.length <= len) return clean.toUpperCase();
    return clean.substring(0, len).toUpperCase();
  }

  String _formatDate(dynamic raw, {bool dateOnly = false}) {
    final dt = DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
    if (dt == null) return '-';
    final d =
        '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
    if (dateOnly) return d;
    final t =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    return '$d $t';
  }

  List<Map<String, dynamic>> _parseOrderItems(dynamic rawItems) {
    dynamic decoded = rawItems;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        decoded = const [];
      }
    }
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _loadLocalThenFetch() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      String targetId = widget.customerId ?? user.id;

      // If it's a customer (no customerId passed), resolve profile.id
      if (widget.customerId == null) {
        final profile = await _profileService.getProfile(user.id);
        if (!mounted) return;
        if (profile != null) {
          targetId = profile.id;
        }
      }

      if (!mounted) return;
      setState(() {
        _resolvedTargetId = targetId;
      });

      final localOrders = await _localStorage.getLocalArchive(targetId);
      if (!mounted) return;
      final filteredLocal = _filterArchiveRows(localOrders);
      if (filteredLocal.isNotEmpty) {
        setState(() {
          _orders = filteredLocal;
          _orders.sort(
            (a, b) => (b['created_at']?.toString() ?? '').compareTo(
              a['created_at']?.toString() ?? '',
            ),
          );
          _isLoading = false;
        });
      }
    }
    await _fetchOrders(isRefresh: true);
  }

  List<Map<String, dynamic>> _filterArchiveRows(
    List<Map<String, dynamic>> rows,
  ) {
    if (_isStaffCaller) return rows;
    return rows.where((o) {
      final s = o['status']?.toString() ?? '';
      return s == 'delivered' || s == 'cancelled';
    }).toList();
  }

  Future<void> _fetchOrders({bool isRefresh = false}) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    if (isRefresh) {
      _offset = 0;
      _hasMore = true;
    }

    String targetId = _resolvedTargetId ?? widget.customerId ?? user.id;

    // If it's a customer (no customerId passed), resolve profile.id if not already resolved
    if (_resolvedTargetId == null && widget.customerId == null) {
      final profile = await _profileService.getProfile(user.id);
      if (!mounted) return;
      if (profile != null) {
        targetId = profile.id;
        setState(() => _resolvedTargetId = targetId);
      } else {
        setState(() => _isLoading = false);
        return;
      }
    }

    if (_orders.isEmpty && mounted) {
      setState(() => _isLoading = true);
    }

    try {
      var query = Supabase.instance.client
          .from('orders')
          .select(
            'id, customer_id, driver_id, total_amount, paid_amount, status, items, delivery_date, delivered_at, created_at',
          )
          .eq('customer_id', targetId);

      if (!_isStaffCaller) {
        query = query.inFilter('status', const ['delivered', 'cancelled']);
      }

      final response = await query
          .order('created_at', ascending: false)
          .range(_offset, _offset + _limit - 1)
          .limit(_limit);

      final List<Map<String, dynamic>> remoteOrders =
          List<Map<String, dynamic>>.from(response as List);

      _hasMore = remoteOrders.length == _limit;

      if (isRefresh && !_isStaffCaller) {
        await _localStorage.clearLocalArchive(targetId);
      }
      if (remoteOrders.isNotEmpty) {
        await _localStorage.saveOrdersToLocalArchive(remoteOrders, targetId);
      }

      final localOrders = _filterArchiveRows(
        await _localStorage.getLocalArchive(targetId),
      );

      final Map<String, Map<String, dynamic>> mergedMap = {};

      // 1. Add all local (includes offline placeholders)
      for (var order in localOrders) {
        mergedMap[order['id'].toString()] = order;
      }

      // 2. Add/Overwrite with remote AND deduplicate offline twins safely
      for (var remote in remoteOrders) {
        String? offlineTwinId;
        final remoteAmount = (remote['total_amount'] as num?)?.toDouble() ?? 0.0;
        final remoteDate = DateTime.tryParse(remote['created_at']?.toString() ?? '');
        for (var existingId in mergedMap.keys) {
          if (existingId.startsWith('offline_')) {
            final local = mergedMap[existingId]!;
            final localAmount = (local['total_amount'] as num?)?.toDouble() ?? 0.0;
            final localDate = DateTime.tryParse(local['created_at']?.toString() ?? '');
            if (localDate != null &&
                remoteDate != null &&
                (localAmount - remoteAmount).abs() < 0.01 &&
                remoteDate.difference(localDate).inMinutes.abs() < 1440) {
              offlineTwinId = existingId;
              break;
            }
          }
        }

        if (offlineTwinId != null) {
          mergedMap.remove(offlineTwinId);
          await _localStorage.deleteOrderFromLocalArchive(offlineTwinId, targetId);
        }

        mergedMap[remote['id'].toString()] = remote;
      }

      final List<Map<String, dynamic>> mergedList = mergedMap.values.toList();
      mergedList.sort(
        (a, b) => (b['created_at']?.toString() ?? '').compareTo(
          a['created_at']?.toString() ?? '',
        ),
      );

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

  Future<void> _fetchMoreOrders() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null || _resolvedTargetId == null) return;
    
    if (!mounted) return;
    setState(() => _isFetchingMore = true);
    
    _offset += _limit;

    try {
      var query = Supabase.instance.client
          .from('orders')
          .select(
            'id, customer_id, driver_id, total_amount, paid_amount, status, items, delivery_date, delivered_at, created_at',
          )
          .eq('customer_id', _resolvedTargetId!);

      if (!_isStaffCaller) {
        query = query.inFilter('status', const ['delivered', 'cancelled']);
      }

      final response = await query
          .order('created_at', ascending: false)
          .range(_offset, _offset + _limit - 1)
          .limit(_limit);

      final List<Map<String, dynamic>> remoteOrders =
          List<Map<String, dynamic>>.from(response as List);

      _hasMore = remoteOrders.length == _limit;

      final Map<String, Map<String, dynamic>> mergedMap = {};
      for (var order in _orders) {
        mergedMap[order['id'].toString()] = order;
      }
      for (var remote in remoteOrders) {
        mergedMap[remote['id'].toString()] = remote;
      }
      final finalOrders = mergedMap.values.toList();
      finalOrders.sort((a, b) => b['created_at'].toString().compareTo(a['created_at'].toString()));

      if (mounted) {
        setState(() {
          _orders = finalOrders;
          _isFetchingMore = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isFetchingMore = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final title = widget.customerName != null
        ? '${l10n.allOrders}: ${widget.customerName}'
        : l10n.allOrders;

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
          title: Text(
            _isSelectionMode
                ? '${_selectedOrderIds.length} sélectionnés'
                : title,
          ),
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
            if (_isStaffCaller) ...[
              if (_isSelectionMode) ...[
                if (_selectedOrderIds.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: _handleBatchDeletion,
                    tooltip: l10n.deleteSelected,
                  ),
              ] else
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () {
                    setState(() => _isSelectionMode = true);
                  },
                  tooltip: l10n.enterSelectionMode,
                ),
            ],
          ],
        ),
        body: Column(
          children: [
            OfflineBanner(
              isCustomer: !_isStaffCaller,
              onReconnect: () => _fetchOrders(isRefresh: true),
            ),
            if (_isSelectionMode && _orders.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Checkbox(
                      value:
                          _selectedOrderIds.length == _orders.length &&
                          _orders.isNotEmpty,
                      onChanged: (val) {
                        setState(() {
                          if (val == true) {
                            _selectedOrderIds = _orders
                                .map((o) => o['id'].toString())
                                .toSet();
                          } else {
                            _selectedOrderIds.clear();
                          }
                        });
                      },
                    ),
                    Text(
                      l10n.selectAll,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _fetchOrders(isRefresh: true),
                child: _isLoading && _orders.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : _orders.isEmpty
                    ? const Center(child: Text('Aucune commande enregistrée.'))
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.all(16),
                        itemCount: _orders.length + (_isFetchingMore ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == _orders.length) {
                            return const Padding(
                              padding: EdgeInsets.all(16.0),
                              child: Center(child: CircularProgressIndicator()),
                            );
                          }
                          final order = _orders[index];
                          final orderId = order['id'].toString();
                          final isSelected = _selectedOrderIds.contains(
                            orderId,
                          );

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
                                  '${l10n.orderId}: #${_shortId(orderId, len: 5)}',
                                ),
                                subtitle: Text(
                                  '${_formatDate(order['created_at'])} • ${_getStatusLabel(order, l10n)}',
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
                                '${l10n.orderId}: #${_shortId(orderId, len: 5)}',
                              ),
                              subtitle: Text(
                                '${_formatDate(order['created_at'])} • ${_getStatusLabel(order, l10n)}',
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

  Future<void> _handleBatchDeletion() async {
    if (!_isStaffCaller || _selectedOrderIds.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;

    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteOrdersCount(_selectedOrderIds.length)),
        content: Text(l10n.batchDeletePrompt),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'download'),
            child: Text(l10n.downloadThenDelete),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'delete'),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.deleteOnly),
          ),
        ],
      ),
    );

    if (action == null) return;

    if (action == 'download') {
      if (!mounted) return;
      bool dialogOpen = true;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(child: CircularProgressIndicator()),
      ).then((_) => dialogOpen = false);

      try {
        final selectedOrdersList = _orders
            .where((o) => _selectedOrderIds.contains(o['id'].toString()))
            .toList();
        final profile = {'name': 'Commande Archive', 'phone': ''};

        final pdfFile = await ReceiptService.generateBatchReceipt(
          orders: selectedOrdersList,
          profile: profile,
        );

        if (dialogOpen && mounted) {
          Navigator.pop(context); // hide loading
        }
        if (mounted) {
          await Printing.layoutPdf(onLayout: (_) => pdfFile.readAsBytes());
        }
      } catch (e) {
        if (dialogOpen && mounted) {
          Navigator.pop(context); // hide loading
        }
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error: $e')));
        }
        return;
      }
    }

    if (_resolvedTargetId != null) {
      debugPrint(
        'DELETION START: Batch deleting ${_selectedOrderIds.length} orders for customer $_resolvedTargetId',
      );

      for (var id in _selectedOrderIds) {
        // 1. Prefs
        await _localStorage.deleteOrderFromLocalArchive(id, _resolvedTargetId!);
        // 2. sqflite
        await _dbService.delete('orders', id);
        // 3. SyncQueue
        await _dbService.removeFromSyncQueue('orders', id);
      }

      // 4. Dashboard Stats Cache
      await _cacheService.clearCache('dashboard_stats_$_resolvedTargetId');

      // 5. Remote Supabase Deletion [NEW]
      try {
        final List<String> idsToDelete = _selectedOrderIds.toList();
        await Supabase.instance.client
            .from('orders')
            .delete()
            .inFilter('id', idsToDelete);
        debugPrint(
          'REMOTE PURGE: Successfully deleted ${idsToDelete.length} orders from Supabase',
        );
      } catch (e) {
        debugPrint('REMOTE PURGE ERROR: Failed batch deletion: $e');
      }

      debugPrint(
        'LOCAL PURGE: Batch cleanup completed for ${_selectedOrderIds.length} orders',
      );
      debugPrint('SyncQueue now contains 0 pending actions for deleted orders');

      if (!mounted) return;
      setState(() {
        _selectedOrderIds.clear();
        _isSelectionMode = false;
      });
      await _fetchOrders(isRefresh: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Commandes supprimées définitivement de l\'archive locale',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showOrderDetails(
    Map<String, dynamic> order,
    AppLocalizations l10n,
  ) async {
    final items = _parseOrderItems(order['items']);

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
                    '#${_shortId(order['id']?.toString() ?? '')}',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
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
                    if ((order['status'] == 'confirmed' ||
                            order['status'] == 'delivering') &&
                        order['delivery_date'] != null)
                      _buildDetailRow(
                        l10n.expectedOn,
                        _formatDate(order['delivery_date'], dateOnly: true),
                      ),
                    _buildDetailRow(
                      l10n.orderDate,
                      _formatDate(order['created_at']),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.products,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...items.map(
                      (item) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${item['product_name']} x${item['quantity']}',
                                ),
                                if (item['reference'] != null &&
                                    item['reference'].toString().isNotEmpty)
                                  Text(
                                    item['reference'].toString(),
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: Colors.grey,
                                    ),
                                  ),
                                if (item['brand'] != null &&
                                    item['brand'].toString().isNotEmpty)
                                  Text(
                                    item['brand'].toString(),
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontStyle: FontStyle.italic,
                                      color: Colors.grey,
                                    ),
                                  ),
                              ],
                            ),
                            Text(
                              formatCurrency(
                                (item['total_price'] as num).toDouble(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Divider(height: 32),
                    _buildDetailRow(
                      l10n.total,
                      formatCurrency((order['total_amount'] as num).toDouble()),
                      isBold: true,
                    ),
                    if (order['paid_amount'] != null)
                      _buildDetailRow(
                        l10n.paidAmount,
                        formatCurrency(
                          (order['paid_amount'] as num).toDouble(),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => _viewReceipt(order),
                  icon: const Icon(Icons.receipt_long),
                  label: const Text('Voir Reçu PDF'),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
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
          Text(
            value,
            style: TextStyle(
              fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _viewReceipt(Map<String, dynamic> order) async {
    final l10n = AppLocalizations.of(context)!;

    // We need profile info for receipt, let's try to get it from current user or order metadata if available
    // For now, minimal profile info
    final profile = {'name': l10n.customer, 'phone': ''};

    if (!mounted) return;
    bool dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    ).then((_) => dialogOpen = false);

    try {
      final parsedCreatedAt = DateTime.tryParse(
        order['created_at']?.toString() ?? '',
      );
      final status = order['status']?.toString() ?? '';
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: _shortId(order['id']?.toString() ?? ''),
        profile: profile,
        items: _parseOrderItems(order['items']),
        totalAmount: (order['total_amount'] as num?)?.toDouble() ?? 0.0,
        paidAmount: order['paid_amount'] != null
            ? (order['paid_amount'] as num).toDouble()
            : null,
        isPendingOrder: status != 'delivered',
        isCopy: true,
        createdAt: parsedCreatedAt,
      );

      if (dialogOpen && mounted) {
        Navigator.pop(context); // hide loading
      }
      if (mounted) {
        await Printing.layoutPdf(onLayout: (_) => pdfFile.readAsBytes());
      }
    } catch (e) {
      if (dialogOpen && mounted) {
        Navigator.pop(context); // hide loading
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  String _getStatusLabel(Map<String, dynamic> order, AppLocalizations l10n) {
    final status = order['status']?.toString() ?? '';
    switch (status) {
      case 'delivered':
        return l10n.delivered;
      case 'confirmed':
        if (order['delivery_date'] != null) {
          return l10n.acceptedExpected(
            _formatDate(order['delivery_date'], dateOnly: true),
          );
        }
        return 'Confirmée';
      case 'delivering':
        return 'En livraison';
      case 'cancelled':
        return 'Annulée';
      case 'pending':
        return l10n.pending;
      default:
        return status;
    }
  }
}
