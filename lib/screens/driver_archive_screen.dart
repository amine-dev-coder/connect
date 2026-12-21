import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:open_filex/open_filex.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../utils/formatters.dart';
import '../services/receipt_service.dart';
import '../services/database_service.dart';
import '../services/driver_permission_service.dart';
import '../services/profile_service.dart';
import '../services/pre_order_service.dart' as import_pre_order_service;
import '../screens/pre_order_detail_screen.dart' as import_pre_order_detail;
import '../services/supplier_service.dart' as import_supplier_service;
import 'return_processing_screen.dart';

class DriverArchiveScreen extends StatefulWidget {
  const DriverArchiveScreen({super.key});

  @override
  State<DriverArchiveScreen> createState() => _DriverArchiveScreenState();
}

class _DriverArchiveScreenState extends State<DriverArchiveScreen> {
  static const int _pageSize = 30;
  static const String _txArchiveColumns =
      'id, category, party_id, party_type, party_name, party_phone, driver_id, created_by, total_amount, amount_paid, discount, debt_before, debt_after, payment_method, source, parent_transaction_id, notes, is_cancelled, created_at';
  static const String _txItemColumns =
      'id, transaction_id, product_id, product_name, product_brand, product_reference, quantity, unit_price, discount_percent, total_price';

  final List<Map<String, dynamic>> _loadedTransactions = [];
  Map<String, List<Map<String, dynamic>>> _groupedTransactions = {};
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _currentPage = 0;
  int _fetchToken = 0;
  String _selectedCategory = 'all';
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _fetchArchive(reset: true);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _fetchArchive({bool reset = true}) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    final token = ++_fetchToken;

    if (reset) {
      if (mounted) {
        setState(() {
          _currentPage = 0;
          _hasMore = true;
          _isLoading = true;
          _isLoadingMore = false;
        });
      }
    } else {
      if (_isLoadingMore || !_hasMore) return;
      if (mounted) setState(() => _isLoadingMore = true);
    }

    final int targetPage = reset ? 0 : _currentPage + 1;
    final int rangeFrom = targetPage * _pageSize;
    final int rangeTo = rangeFrom + _pageSize - 1;

    try {
      final List<Map<String, dynamic>> pageData = [];
      final profileService = ProfileService();
      final supplierService = import_supplier_service.SupplierService();
      final Map<String, String> partyNameCache = {};
      bool remoteHasMoreTx = false;
      bool remoteHasMorePo = false;

      Future<String> resolvePartyName(String partyId, {bool isSupplier = false}) async {
        if (partyId.isEmpty) return 'Tiers inconnu';
        final cached = partyNameCache[partyId];
        if (cached != null) return cached;
        String resolved = 'Tiers inconnu';
        if (isSupplier) {
          final supplier = await supplierService.getSupplierById(partyId);
          if (supplier != null) resolved = supplier.name;
        } else {
          final profile = await profileService.getProfileOffline(partyId);
          if (profile != null) resolved = profile.name;
        }
        partyNameCache[partyId] = resolved;
        return resolved;
      }

      // 1. Fetch Online & Offline Transactions (Only if not viewing strictly drafts)
      if (_selectedCategory != 'devis' && _selectedCategory != 'bon_commande') {
        try {
          var query = Supabase.instance.client
              .from('transactions_with_parties')
              .select(_txArchiveColumns)
              .or('created_by.eq.${user.id},driver_id.eq.${user.id}');

          if (_selectedCategory != 'all') {
            query = query.eq('category', _selectedCategory);
          }

          if (_searchQuery.isNotEmpty) {
            query = query.ilike('party_name', '%$_searchQuery%');
          }

          final dynamic response = await query
              .order('created_at', ascending: false)
              .range(rangeFrom, rangeTo)
              .timeout(const Duration(seconds: 5));

          final fetchedTx = List<Map<String, dynamic>>.from(response as List);
          remoteHasMoreTx = fetchedTx.length >= _pageSize;
          for (final row in fetchedTx) {
            final pid = row['party_id']?.toString();
            final pname = row['party_name']?.toString();
            if (pid != null && pid.isNotEmpty && pname != null && pname.isNotEmpty) {
              partyNameCache[pid] = pname;
            }
          }
          pageData.addAll(fetchedTx);
        } catch (e) {
          debugPrint('Remote fetch for archive failed: $e');
        }

        if (reset) {
          try {
            final db = await DatabaseService().database;
            String whereClause =
                '(created_by = ? OR driver_id = ?) AND is_synced = 0';
            List<dynamic> whereArgs = [user.id, user.id];

            if (_selectedCategory != 'all') {
              whereClause += ' AND category = ?';
              whereArgs.add(_selectedCategory);
            }

            final localSales = await db.query(
              'transactions',
              where: whereClause,
              whereArgs: whereArgs,
            );

            for (var row in localSales) {
              final pid = row['party_id']?.toString() ?? '';
              final partyName = await resolvePartyName(pid);
              if (_searchQuery.isNotEmpty &&
                  !partyName.toLowerCase().contains(_searchQuery.toLowerCase())) {
                continue;
              }
              final txMap = Map<String, dynamic>.from(row);
              txMap['party_name'] = partyName;
              pageData.add(txMap);
            }
          } catch (e) {
            debugPrint('Local transaction fetch failed: $e');
          }
        }
      }

      // 2. Fetch Pre-Orders only when selected tab actually needs them
      final String? preOrderTypeFilter = switch (_selectedCategory) {
        'devis' || 'sale' => 'devis',
        'bon_commande' || 'purchase' => 'bon_commande',
        'all' => null,
        _ => '__none__',
      };
      if (preOrderTypeFilter != '__none__') {
        try {
          final preOrders = await import_pre_order_service.PreOrderService()
              .getPreOrders(
                type: preOrderTypeFilter,
                page: targetPage + 1,
                pageSize: _pageSize,
              );
          remoteHasMorePo = preOrders.length >= _pageSize;
          final txMapById = {for (var tx in pageData) tx['id']: tx};
          final Set<String> txIdsToRemove = {};

          for (var po in preOrders) {
            final partyName = await resolvePartyName(
              po.partyId,
              isSupplier: po.partyType == 'supplier' || po.type == 'bon_commande',
            );

            bool isConverted = po.status == 'Converti';
            bool addToRawData = false;
            bool mergeWithTx = false;
            Map<String, dynamic>? linkedTx;

            if (isConverted &&
                po.convertedTransactionId != null &&
                txMapById.containsKey(po.convertedTransactionId)) {
              linkedTx = txMapById[po.convertedTransactionId];
              mergeWithTx = true;
            }

            // Strict Tab Filtering Rules
            if (_selectedCategory == 'all') {
              if (!mergeWithTx) addToRawData = true;
            } else if (_selectedCategory == 'sale') {
              if (po.type == 'devis' && isConverted && !mergeWithTx) {
                addToRawData = true;
              }
            } else if (_selectedCategory == 'purchase') {
              if (po.type == 'bon_commande' && isConverted && !mergeWithTx) {
                addToRawData = true;
              }
            } else if (_selectedCategory == 'devis') {
              if (po.type == 'devis' && !isConverted) {
                addToRawData = true;
              }
            } else if (_selectedCategory == 'bon_commande') {
              if (po.type == 'bon_commande' && !isConverted) {
                addToRawData = true;
              }
            }

            // If it was converted AND we found its generated transaction:
            if (mergeWithTx && linkedTx != null) {
              if (_selectedCategory == 'all' ||
                  (_selectedCategory == 'sale' && po.type == 'devis') ||
                  (_selectedCategory == 'purchase' &&
                      po.type == 'bon_commande')) {
                // Disguise the real transaction as the Converted PreOrder for visual consistency
                linkedTx['is_converted_from'] = po.type;
                linkedTx['pre_order_id'] = po.id;
                linkedTx['party_name'] = partyName;
              } else {
                txIdsToRemove.add(linkedTx['id']);
              }
            } else if (addToRawData) {
              if (_searchQuery.isNotEmpty &&
                  !partyName.toLowerCase().contains(
                    _searchQuery.toLowerCase(),
                  )) {
                continue;
              }
              pageData.add({
                'id': po.id,
                'category': po.type,
                'party_name': partyName,
                'total_amount': po.totalAmount,
                'amount_paid': 0,
                'created_at': po.createdAt.toIso8601String(),
                'status': po.status,
                'pre_order_id': po.id,
                'is_converted_from': isConverted ? po.type : null,
              });
            }
          }

          pageData.removeWhere((tx) => txIdsToRemove.contains(tx['id']));
        } catch (e) {
          debugPrint('Pre-order fetch failed: $e');
        }
      }

      if (token != _fetchToken) return;

      if (reset) {
        _loadedTransactions
          ..clear()
          ..addAll(pageData);
      } else {
        final existingIds = _loadedTransactions.map((e) => e['id']).toSet();
        for (final row in pageData) {
          if (existingIds.add(row['id'])) {
            _loadedTransactions.add(row);
          }
        }
      }

      // Sort by descending date
      _loadedTransactions.sort((a, b) {
        final dateA =
            DateTime.tryParse(a['created_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final dateB =
            DateTime.tryParse(b['created_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return dateB.compareTo(dateA);
      });

      final Map<String, List<Map<String, dynamic>>> grouped = {};
      for (var tx in _loadedTransactions) {
        final createdAtStr = tx['created_at'] as String?;
        if (createdAtStr == null) continue;

        final datePart = createdAtStr.split('T')[0];
        final date = datePart.split(' ')[0];

        grouped.putIfAbsent(date, () => []).add(tx);
      }

      if (mounted) {
        setState(() {
          _groupedTransactions = grouped;
          _currentPage = targetPage;
          _hasMore = remoteHasMoreTx || remoteHasMorePo;
          _isLoading = false;
          _isLoadingMore = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching archive: $e');
      if (mounted && token == _fetchToken) {
        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
        });
      }
    }
  }

  Future<void> _openReceipt(Map<String, dynamic> transaction) async {
    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      final itemsResponse = await Supabase.instance.client
          .from('transaction_items')
          .select(_txItemColumns)
          .eq('transaction_id', transaction['id']);

      final items = List<Map<String, dynamic>>.from(itemsResponse as List);

      // 1️⃣ Data Payload Verification & Subtotal Calculation
      // Calculate "Order Subtotal" by summing transaction_items.total_price
      // instead of relying on transaction['total_amount'] which might be conflated.
      double itemsSubtotal = 0;
      if (items.isNotEmpty) {
        for (var item in items) {
          // Verify that total_price exists, fallback to 0 if missing
          itemsSubtotal += (item['total_price'] as num?)?.toDouble() ?? 0.0;
        }
      }
      final double headerTotal =
          (transaction['total_amount'] as num?)?.toDouble() ?? 0.0;
      final double txDiscount =
          (transaction['discount'] as num?)?.toDouble() ?? 0.0;
      final double effectiveSubtotal = items.isNotEmpty
          ? itemsSubtotal
          : ((headerTotal + txDiscount) * 100).roundToDouble() / 100;

      final isSupplierReceipt =
          transaction['party_type'] == 'supplier' ||
          transaction['category'] == 'supplier_payment';
      final isDebtPaymentOnly =
          transaction['category'] == 'payment' ||
          transaction['category'] == 'customer_payment' ||
          transaction['category'] == 'supplier_payment';
      final isReturnReceipt =
          transaction['category'] == 'sale_return' ||
          transaction['category'] == 'purchase_return';

      String? allocationLabel;
      final parentTxId = transaction['parent_transaction_id']?.toString();
      if (isDebtPaymentOnly) {
        if (transaction['source'] == 'exclusive_payment') {
          if (parentTxId != null && parentTxId.isNotEmpty) {
            final hex = parentTxId.replaceAll('-', '').toUpperCase();
            final shortHex = hex.length > 8 ? hex.substring(0, 8) : hex;
            final prefix = isSupplierReceipt ? '#ACH-' : '#FAC-';
            allocationLabel = 'Exclusif ($prefix$shortHex)';
          } else {
            allocationLabel = 'Paiement Exclusif (PE)';
          }
        } else {
          allocationLabel = 'Automatique (FIFO)';
        }
      }

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: transaction['id'].toString(),
        profile: {
          'name': transaction['party_name'],
          'phone': transaction['party_phone'],
        },
        items: items,
        // Preserve header totals when a legacy/opening transaction has no line items
        totalAmount: effectiveSubtotal,
        paidAmount: (transaction['amount_paid'] as num?)?.toDouble() ?? 0.0,
        previousDebt: (transaction['debt_before'] as num?)?.toDouble() ?? 0.0,
        discount: txDiscount,
        paymentMethod: transaction['payment_method'],
        isCopy: true,
        isSupplierReceipt: isSupplierReceipt,
        isDebtPaymentOnly: isDebtPaymentOnly,
        isReturnReceipt: isReturnReceipt,
        parentTransactionId: parentTxId,
        exactDebtAfter: (transaction['debt_after'] as num?)?.toDouble(),
        allocationLabel: allocationLabel,
        createdAt: DateTime.tryParse(transaction['created_at']?.toString() ?? ''),
      );

      if (mounted) {
        Navigator.pop(context); // Close loading dialog
        await OpenFilex.open(pdfFile.path);
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // Close loading dialog
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text('Erreur de génération du reçu : $e')),
        );
      }
    }
  }

  Future<void> _openReturnScreen(Map<String, dynamic> transaction) async {
    if (transaction['is_cancelled'] == true) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Impossible de créer un avoir sur une transaction annulée.',
            ),
          ),
        );
      }
      return;
    }
    if (transaction['is_synced'] == 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Veuillez synchroniser cette transaction avant de traiter un retour.',
            ),
          ),
        );
      }
      return;
    }

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      final itemsResponse = await Supabase.instance.client
          .from('transaction_items')
          .select(_txItemColumns)
          .eq('transaction_id', transaction['id']);

      final items = List<Map<String, dynamic>>.from(itemsResponse as List);

      if (mounted) {
        Navigator.pop(context); // Close loading dialog
        final result = await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => ReturnProcessingScreen(
              transaction: transaction,
              items: items,
              isSaleReturn: transaction['category'] == 'sale',
            ),
          ),
        );

        if (result == true) {
          // Refresh archive if return was successful
          _fetchArchive();
        }
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // Close loading dialog
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text('Erreur de chargement des articles : $e')),
        );
      }
    }
  }

  Widget _buildTransactionCard(
    Map<String, dynamic> transaction,
    AppLocalizations l10n,
  ) {
    final partyName = transaction['party_name'] ?? 'Tiers inconnu';
    final amount = (transaction['total_amount'] as num).toDouble();
    final source = transaction['source'] as String?;
    final category = transaction['category'] as String? ?? 'sale';

    Color bgColor = Colors.blue.withValues(alpha: 0.1);
    Color textColor = Colors.blue[800]!;
    String typeLabel = 'Transaction';
    IconData typeIcon = Icons.receipt;

    final isConvertedFrom = transaction['is_converted_from'] as String?;

    if (isConvertedFrom == 'devis') {
      bgColor = Colors.teal.withValues(alpha: 0.1);
      textColor = Colors.teal[800]!;
      typeLabel = 'Devis Converti';
      typeIcon = Icons.description;
    } else if (isConvertedFrom == 'bon_commande') {
      bgColor = Colors.indigo.withValues(alpha: 0.1);
      textColor = Colors.indigo[800]!;
      typeLabel = 'BC Converti';
      typeIcon = Icons.assignment;
    } else if (category == 'sale') {
      bgColor = Colors.green.withValues(alpha: 0.1);
      textColor = Colors.green[800]!;
      typeLabel = 'Vente';
      typeIcon = Icons.arrow_upward;
    } else if (category == 'purchase') {
      bgColor = Colors.orange.withValues(alpha: 0.1);
      textColor = Colors.orange[800]!;
      typeLabel = 'Achat Fournisseur';
      typeIcon = Icons.store;
    } else if (category == 'customer_payment') {
      final isExclusive = source == 'exclusive_payment';
      bgColor = isExclusive
          ? Colors.deepPurple.withValues(alpha: 0.1)
          : Colors.blue.withValues(alpha: 0.1);
      textColor = isExclusive ? Colors.deepPurple[800]! : Colors.blue[800]!;
      typeLabel = isExclusive
          ? 'Encaissement • Exclusif'
          : 'Encaissement • FIFO';
      typeIcon = Icons.payments;
    } else if (category == 'supplier_payment') {
      final isExclusive = source == 'exclusive_payment';
      bgColor = isExclusive
          ? Colors.deepPurple.withValues(alpha: 0.1)
          : Colors.purple.withValues(alpha: 0.1);
      textColor = isExclusive ? Colors.deepPurple[800]! : Colors.purple[800]!;
      typeLabel = isExclusive
          ? 'Paiement Four. • Exclusif'
          : 'Paiement Four. • FIFO';
      typeIcon = Icons.money_off;
    } else if (category == 'devis') {
      bgColor = Colors.teal.withValues(alpha: 0.1);
      textColor = Colors.teal[800]!;
      typeLabel = 'Devis';
      typeIcon = Icons.description;
    } else if (category == 'bon_commande') {
      bgColor = Colors.indigo.withValues(alpha: 0.1);
      textColor = Colors.indigo[800]!;
      typeLabel = 'Bon de Cmd';
      typeIcon = Icons.assignment;
    } else if (category == 'sale_return' || category == 'purchase_return') {
      bgColor = Colors.purple.withValues(alpha: 0.1);
      textColor = Colors.purple[800]!;
      typeLabel = 'Retour';
      typeIcon = Icons.assignment_return;
    }

    final perms = DriverPermissionService();
    final returnPerm = category == 'sale'
        ? DriverPermissionKeys.returnsClientAvoir
        : DriverPermissionKeys.returnsSupplierAvoir;
    final canReturn =
        (category == 'sale' || category == 'purchase') &&
        transaction['is_cancelled'] != true &&
        transaction['is_synced'] != 0 &&
        perms.hasPermission(returnPerm);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: ListTile(
        onTap: () {
          final preOrderId = transaction['pre_order_id'];
          if (preOrderId != null) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => import_pre_order_detail.PreOrderDetailScreen(
                  preOrderId: preOrderId,
                ),
              ),
            );
          } else if (category == 'devis' || category == 'bon_commande') {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => import_pre_order_detail.PreOrderDetailScreen(
                  preOrderId: transaction['id'],
                ),
              ),
            );
          } else {
            _openReceipt(transaction);
          }
        },
        leading: CircleAvatar(
          backgroundColor: bgColor,
          child: Icon(typeIcon, color: textColor, size: 20),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              partyName,
              style: const TextStyle(fontWeight: FontWeight.bold),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (transaction['status'] == 'Converti')
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'Converti',
                  style: TextStyle(
                    color: Colors.green,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            if (transaction['source'] == 'exclusive_payment' &&
                transaction['parent_transaction_id'] != null &&
                transaction['parent_transaction_id'].toString().isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.deepPurple.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  () {
                    final hex = transaction['parent_transaction_id']
                        .toString()
                        .replaceAll('-', '')
                        .toUpperCase();
                    final shortHex = hex.length > 8 ? hex.substring(0, 8) : hex;
                    final prefix = category == 'supplier_payment'
                        ? '#ACH-'
                        : '#FAC-';
                    return 'Exclusif ($prefix$shortHex)';
                  }(),
                  style: TextStyle(
                    color: Colors.deepPurple[800],
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (category == 'sale' &&
                transaction['debt_after'] != null &&
                (transaction['debt_after'] as num) > 0)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Dette MÀJ: ${formatCurrency((transaction['debt_after'] as num).toDouble())}',
                  style: const TextStyle(color: Colors.red, fontSize: 12),
                ),
              ),
          ],
        ),
        subtitle: Text(
          () {
            final timeStr =
                transaction['created_at'] != null &&
                    transaction['created_at'].toString().contains('T')
                ? transaction['created_at']
                      .toString()
                      .split('T')[1]
                      .substring(0, 5)
                : '';
            return timeStr.isNotEmpty ? '$typeLabel • $timeStr' : typeLabel;
          }(),
          style: TextStyle(
            color: textColor,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (category == 'sale' ||
                category == 'purchase' ||
                category == 'devis' ||
                category == 'bon_commande')
              IconButton(
                icon: const Icon(Icons.print),
                onPressed: () {
                  if (category == 'devis' || category == 'bon_commande') {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            import_pre_order_detail.PreOrderDetailScreen(
                              preOrderId: transaction['id'],
                            ),
                      ),
                    );
                  } else {
                    _openReceipt(transaction);
                  }
                },
              ),
            if (canReturn)
              IconButton(
                icon: const Icon(
                  Icons.assignment_return_outlined,
                  color: Colors.red,
                ),
                tooltip: 'Retour',
                onPressed: () => _openReturnScreen(transaction),
              ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatCurrency(amount),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.green,
                  ),
                ),
                const Text('Total', style: TextStyle(fontSize: 10)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String label, String value) {
    final isSelected = _selectedCategory == value;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (bool selected) {
        if (selected) {
          setState(() {
            _selectedCategory = value;
          });
          _fetchArchive(reset: true);
        }
      },
      selectedColor: Theme.of(context).primaryColor.withValues(alpha: 0.2),
      labelStyle: TextStyle(
        color: isSelected
            ? Theme.of(context).primaryColor
            : Theme.of(context).colorScheme.onSurface,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: const BrandedAppBar(
        title: Text('Historique des Opérations'),
        showToggles: false,
      ),
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: false,
            onReconnect: () => _fetchArchive(reset: true),
          ),
          Padding(
            padding: const EdgeInsets.all(12.0),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Rechercher par nom...',
                prefixIcon: const Icon(Icons.search),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              onChanged: (val) {
                _searchQuery = val.trim();
                _searchDebounce?.cancel();
                _searchDebounce = Timer(
                  const Duration(milliseconds: 350),
                  () => _fetchArchive(reset: true),
                );
              },
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12.0),
            child: Row(
              children: [
                _buildFilterChip('Toutes', 'all'),
                const SizedBox(width: 8),
                _buildFilterChip('Devis', 'devis'),
                const SizedBox(width: 8),
                _buildFilterChip('Bons de Cmd', 'bon_commande'),
                const SizedBox(width: 8),
                _buildFilterChip('Ventes', 'sale'),
                const SizedBox(width: 8),
                _buildFilterChip('Achats', 'purchase'),
                const SizedBox(width: 8),
                _buildFilterChip('Encaissements', 'customer_payment'),
                const SizedBox(width: 8),
                _buildFilterChip('Paiements Four.', 'supplier_payment'),
                const SizedBox(width: 8),
                _buildFilterChip('Retours Vente', 'sale_return'),
                const SizedBox(width: 8),
                _buildFilterChip('Retours Achat', 'purchase_return'),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _groupedTransactions.isEmpty
                ? const Center(child: Text('Aucune opération trouvée'))
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount:
                        _groupedTransactions.keys.length + (_hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _groupedTransactions.keys.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Center(
                            child: _isLoadingMore
                                ? const CircularProgressIndicator()
                                : OutlinedButton.icon(
                                    onPressed: () => _fetchArchive(reset: false),
                                    icon: const Icon(Icons.expand_more),
                                    label: const Text('Charger plus'),
                                  ),
                          ),
                        );
                      }
                      final dateKey = _groupedTransactions.keys.elementAt(
                        index,
                      );
                      final transactionsForDate =
                          _groupedTransactions[dateKey]!;

                      return Theme(
                        data: Theme.of(
                          context,
                        ).copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          initiallyExpanded: index == 0,
                          title: Text(
                            dateKey,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          subtitle: Text(
                            '${transactionsForDate.length} transactions',
                          ),
                          children: transactionsForDate
                              .map((t) => _buildTransactionCard(t, l10n))
                              .toList(),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
