import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/connectivity_service.dart';
import '../services/driver_permission_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/receipt_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import 'return_processing_screen.dart';

class OrderDetailsScreen extends StatefulWidget {
  final Map<String, dynamic> sale;

  const OrderDetailsScreen({super.key, required this.sale});

  @override
  State<OrderDetailsScreen> createState() => _OrderDetailsScreenState();
}

class _OrderDetailsScreenState extends State<OrderDetailsScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _crimson600 = Color(0xFFDC2626);

  final PersistentCacheService _cache = PersistentCacheService();
  bool _isAdmin = false;
  bool _isLoading = true;
  bool _isGeneratingReceipt = false;
  String? _error;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    final uid = Supabase.instance.client.auth.currentUser?.id;
    _isAdmin = (uid != null ? StorageService().getUserRoleForUser(uid) : null) ==
        'admin';
    _loadItems();
  }

  Future<void> _loadItems() async {
    final isOrder = widget.sale['type'] == 'order';
    final saleId = widget.sale['id']?.toString() ?? '';
    final cacheKey = 'order_details_${isOrder ? 'ord' : 'tx'}_$saleId';

    final cached = await _cache.getCache(cacheKey);
    if (cached is List && mounted) {
      setState(() {
        _items = cached
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _isLoading = false;
        _error = null;
      });
    } else if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      if (isOrder) {
        dynamic itemsRaw = widget.sale['items'];
        if (itemsRaw == null) {
          final orderRow = await Supabase.instance.client
              .from('orders')
              .select('items')
              .eq('id', saleId)
              .maybeSingle();
          itemsRaw = orderRow?['items'];
        }
        if (itemsRaw is String) {
          try {
            itemsRaw = jsonDecode(itemsRaw);
          } catch (_) {
            itemsRaw = [];
          }
        }
        final List rawList = itemsRaw is List ? itemsRaw : const [];
        final parsed = rawList.whereType<Map>().map((raw) {
          final item = Map<String, dynamic>.from(raw);
          final num qty =
              (item['quantity'] as num?) ?? (item['qty'] as num?) ?? 1;
          final num unitPrice =
              (item['unit_price'] as num?) ?? (item['price'] as num?) ?? 0;
          final num totalPrice =
              (item['total_price'] as num?) ?? (unitPrice * qty);
          return {
            'product_name':
                item['product_name'] ?? item['name'] ?? 'Produit Inconnu',
            'quantity': qty.toInt(),
            'unit_price': unitPrice.toDouble(),
            'total_price': totalPrice.toDouble(),
            'brand': item['brand'] ?? item['product_brand'] ?? '',
            'reference': item['reference'] ?? item['product_reference'] ?? '',
          };
        }).toList();
        await _cache.setCache(cacheKey, parsed);
        if (mounted) {
          setState(() {
            _items = parsed;
            _isLoading = false;
            _error = null;
          });
        }
      } else {
        final response = await Supabase.instance.client
            .from('transaction_items')
            .select(
              'product_name, quantity, unit_price, total_price, product_brand, product_reference',
            )
            .eq('transaction_id', saleId);
        final mapped = List<Map<String, dynamic>>.from(response).map((item) {
          return {
            'product_name': item['product_name'],
            'quantity': item['quantity'],
            'unit_price': item['unit_price'],
            'total_price': item['total_price'],
            'brand': item['brand'] ?? item['product_brand'] ?? '',
            'reference':
                item['reference'] ?? item['product_reference'] ?? '',
          };
        }).toList();
        await _cache.setCache(cacheKey, mapped);
        if (mounted) {
          setState(() {
            _items = mapped;
            _isLoading = false;
            _error = null;
          });
        }
      }
    } catch (e) {
      debugPrint('Error loading items: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          if (_items.isEmpty) {
            _error = e.toString().replaceFirst('Exception: ', '');
          }
        });
      }
    }
  }

  Future<void> _regenerateReceipt() async {
    if (_isGeneratingReceipt) return;
    setState(() => _isGeneratingReceipt = true);

    try {
      final isOrder = widget.sale['type'] == 'order';
      final orderId = widget.sale['reference']?.toString() ??
          widget.sale['id'].toString();
      final saleId = widget.sale['id'];

      double previousDebt = 0.0;
      double discount = 0.0;
      String? customerId;

      if (isOrder) {
        final orderRecord = await Supabase.instance.client
            .from('orders')
            .select('customer_id')
            .eq('id', saleId)
            .maybeSingle();
        if (orderRecord != null) {
          customerId = orderRecord['customer_id'];
        }
      } else {
        final txRecord = await Supabase.instance.client
            .from('transactions')
            .select('party_id, debt_before, discount')
            .eq('id', saleId)
            .maybeSingle();
        if (txRecord != null) {
          customerId = txRecord['party_id']?.toString();
          previousDebt = (txRecord['debt_before'] as num?)?.toDouble() ?? 0.0;
          discount = (txRecord['discount'] as num?)?.toDouble() ?? 0.0;
        }
      }

      final Map<String, dynamic> profileData = {
        'name': widget.sale['customer_name'] ?? 'Client',
        'phone': '',
        'address': '',
      };

      if (customerId != null) {
        final profileRecord = await Supabase.instance.client
            .from('profiles')
            .select('phone, address')
            .eq('id', customerId)
            .maybeSingle();
        if (profileRecord != null) {
          profileData['phone'] = profileRecord['phone'] ?? '';
          profileData['address'] = profileRecord['address'] ?? '';
        }
      }

      final double orderSubtotal = _items.fold(
        0.0,
        (sum, item) => sum + ((item['total_price'] as num?)?.toDouble() ?? 0.0),
      );

      final createdAt = DateTime.tryParse(
        widget.sale['created_at']?.toString() ?? '',
      );
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: orderId,
        profile: profileData,
        items: _items,
        totalAmount: orderSubtotal,
        paidAmount: (widget.sale['amount_paid'] as num?)?.toDouble() ?? 0.0,
        previousDebt: previousDebt,
        discount: discount,
        isDebtPaymentOnly: false,
        isPendingOrder:
            widget.sale['type'] == 'order' &&
            widget.sale['status']?.toString() != 'delivered',
        isCopy: true,
        exactDebtAfter: (widget.sale['debt_after'] as num?)?.toDouble(),
        createdAt: createdAt,
      );

      final displayId = orderId.length > 8
          ? orderId.substring(0, 8).toUpperCase()
          : orderId;

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reçu regénéré. Partage...'),
          backgroundColor: _emerald600,
        ),
      );

      await Share.shareXFiles(
        [XFile(pdfFile.path)],
        text: 'Reçu #$displayId — ${profileData['name']}',
      );
    } catch (e) {
      debugPrint('Error generating receipt: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur : $e'),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isGeneratingReceipt = false);
    }
  }

  void _openReturnScreen() async {
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Connexion Internet requise pour enregistrer un retour.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    final sale = widget.sale;
    if (sale['type'] == 'order') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible de retourner une commande non livrée.'),
        ),
      );
      return;
    }

    final isSale = sale['category'] == 'sale' || sale['category'] == null;
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ReturnProcessingScreen(
          transaction: sale,
          items: _items,
          isSaleReturn: isSale,
        ),
      ),
    );
    if (result == true) _loadItems();
  }

  @override
  Widget build(BuildContext context) {
    final sale = widget.sale;
    final isOrder = sale['type'] == 'order';
    final remainingDebt = (sale['remaining_debt'] as num?)?.toDouble() ?? 0.0;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: Text(
          isOrder ? 'Détails Commande' : 'Détails Facture',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: _isAdmin, onReconnect: _loadItems),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : (_error != null && _items.isEmpty)
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: _crimson600,
                                size: 42,
                              ),
                              const SizedBox(height: 10),
                              Text('Erreur : $_error',
                                  textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: _loadItems,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _slate900,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Réessayer'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                        children: [
                          _buildHeaderCard(sale, isOrder, remainingDebt),
                          const SizedBox(height: 18),
                          Text(
                            'ARTICLES (${_items.length})',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.7,
                              color: Color(0xFF64748B),
                            ),
                          ),
                          const SizedBox(height: 10),
                          ..._items.map((item) => _buildItemTile(item, isDark)),
                        ],
                      ),
          ),
        ],
      ),
      bottomNavigationBar: _buildFooterSection(isDark),
    );
  }

  Widget _buildHeaderCard(
    Map<String, dynamic> sale,
    bool isOrder,
    double remainingDebt,
  ) {
    final totalAmt = (sale['total_amount'] as num?)?.toDouble() ?? 0.0;
    final paidAmt = (sale['amount_paid'] as num?)?.toDouble() ?? 0.0;
    final ref = (sale['reference']?.toString() ?? 'N/A').toUpperCase();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [_slate900, _slate800],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '#$ref',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (isOrder ? _indigo600 : _emerald600)
                      .withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isOrder ? 'Commande' : 'Vente',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isOrder
                        ? const Color(0xFFC7D2FE)
                        : const Color(0xFF34D399),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            sale['customer_name'] as String? ?? 'Client Inconnu',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildStatPill(
                  'Total',
                  formatCurrency(totalAmt),
                  Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildStatPill(
                  'Payé',
                  formatCurrency(paidAmt),
                  const Color(0xFF34D399),
                ),
              ),
              if (remainingDebt > 0) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: _buildStatPill(
                    'Reste',
                    formatCurrency(remainingDebt),
                    const Color(0xFFFCA5A5),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatPill(String label, String val, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              val,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemTile(Map<String, dynamic> item, bool isDark) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${item['product_name'] ?? 'Produit'}${item['brand'] != null && item['brand'].toString().isNotEmpty ? ' ${item['brand']}' : ''}",
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: isDark ? Colors.white : _slate900,
                  ),
                ),
                if (item['reference'] != null &&
                    item['reference'].toString().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Réf : ${item['reference']}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ),
                const SizedBox(height: 3),
                Text(
                  'Qté : ${item['quantity']} × ${formatCurrency((item['unit_price'] as num).toDouble())}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          Text(
            formatCurrency((item['total_price'] as num).toDouble()),
            style: TextStyle(
              color: isDark ? Colors.white : _indigo600,
              fontWeight: FontWeight.w800,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooterSection(bool isDark) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _isGeneratingReceipt || _items.isEmpty
                    ? null
                    : _regenerateReceipt,
                icon: _isGeneratingReceipt
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text(
                  'Reçu PDF',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _slate900,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            if (_isAdmin ||
                DriverPermissionService().hasPermission(
                  (widget.sale['category'] == 'purchase')
                      ? DriverPermissionKeys.returnsSupplierAvoir
                      : DriverPermissionKeys.returnsClientAvoir,
                )) ...[
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _items.isEmpty || widget.sale['type'] == 'order'
                      ? null
                      : _openReturnScreen,
                  icon: const Icon(Icons.assignment_return_outlined, size: 18),
                  label: const Text(
                    'Créer Avoir',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _crimson600,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
