import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/locale_provider.dart';
import 'category_screen.dart';
import 'package:url_launcher/url_launcher.dart';
import '../widgets/branded_app_bar.dart';
import '../utils/formatters.dart';
import 'all_orders_screen.dart';
import '../services/profile_service.dart';
import '../services/order_service.dart';
import '../services/local_storage_service.dart';
import '../services/persistent_cache_service.dart';
import '../services/connectivity_service.dart';
import '../services/database_service.dart';
import '../models/profile.dart'; // import required for OrderService/Supabase calls if extended
import '../models/order.dart';
import '../models/enums.dart';
import '../widgets/app_drawer.dart';
import '../widgets/offline_banner.dart';
import '../services/receipt_service.dart';
import 'package:printing/printing.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  Profile? _profile;
  double _totalSpent = 0;
  double _debt = 0;
  List<Order> _recentOrders = [];
  List<Map<String, dynamic>> _ledger = [];
  bool _isLoading = true;
  bool _isFetching = false;
  RealtimeChannel? _realtimeChannel;

  final _profileService = ProfileService();
  final _orderService = OrderService();
  final _localStorage = LocalStorageService();
  final _cacheService = PersistentCacheService();
  String? get _cacheKey {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    return (uid != null && uid.isNotEmpty) ? 'dashboard_data_$uid' : null;
  }

  @override
  void initState() {
    super.initState();
    _loadCache();
  }

  @override
  void dispose() {
    _realtimeChannel?.unsubscribe();
    _realtimeChannel = null;
    super.dispose();
  }

  void _initRealtimeSubscription() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _realtimeChannel?.unsubscribe();
    _realtimeChannel = _orderService.subscribeToCustomerDashboard(
      user.id,
      onOrdersChanged: () {
        if (mounted) {
          _fetchDashboardData();
        }
      },
      onProfileChanged: (record) {
        if (!mounted) return;
        final updated = Profile.fromJson(record);
        setState(() {
          _profile = updated;
          _debt = updated.totalDebt;
        });
      },
    );
  }

  Future<void> _loadCache() async {
    final key = _cacheKey;
    final cachedData = key != null ? await _cacheService.getCache(key) : null;
    if (cachedData != null && mounted) {
      setState(() {
        if (cachedData['profile'] is Map) {
          _profile = Profile.fromJson(
            Map<String, dynamic>.from(cachedData['profile'] as Map),
          );
        }
        _totalSpent = (cachedData['totalSpent'] ?? 0).toDouble();
        _debt = (cachedData['debt'] ?? 0).toDouble();
        _recentOrders = (cachedData['recentOrders'] as List? ?? const [])
            .map((o) => Order.fromJson(o))
            .toList();
        _ledger = List<Map<String, dynamic>>.from(
          (cachedData['ledger'] as List? ?? const []).whereType<Map>(),
        );
        _isLoading = false;
      });
    }
    // Fetch fresh data once on mount and attach lightweight PostgresChanges channel
    _fetchDashboardData();
    _initRealtimeSubscription();
  }

  Future<void> _fetchDashboardData() async {
    if (_isFetching) return;
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    _isFetching = true;

    try {
      final profileFuture = _profileService.getProfile(user.id);
      final ordersFuture = _orderService
          .getAllOrders(user.id, limit: 50)
          .catchError((_) => <Order>[]);
      final statsFuture = _orderService.getOrderStats(user.id);
      final ledgerFuture = _orderService
          .getCustomerLedger(user.id, limit: 25)
          .catchError((_) => <Map<String, dynamic>>[]);

      final profile = await profileFuture;
      final allOrders = await ordersFuture;
      final stats = await statsFuture;
      final ledger = await ledgerFuture;

      if (!mounted) return;
      final effectiveProfile =
          profile ??
          _profile ??
          Profile(
            id: user.id,
            name:
                user.userMetadata?['full_name']?.toString() ??
                user.userMetadata?['name']?.toString() ??
                user.email?.split('@').first ??
                'Client',
            email: user.email ?? '',
            phone: user.userMetadata?['phone']?.toString(),
            address: user.userMetadata?['address']?.toString(),
            role: UserRole.customer,
            createdAt: DateTime.now(),
            totalDebt: stats['debt'] ?? 0,
          );

      setState(() {
        _profile = effectiveProfile;
        _totalSpent = stats['totalSpent'] ?? _totalSpent;
        _debt = stats['debt'] ?? profile?.totalDebt ?? _debt;
        _recentOrders = allOrders;
        if (ledger.isNotEmpty || _ledger.isEmpty) {
          _ledger = ledger;
        }
        _isLoading = false;
      });

      // Save to user-scoped cache
      final key = _cacheKey;
      if (key != null) {
        await _cacheService.setCache(key, {
          'profile': effectiveProfile.toJson(),
          'totalSpent': _totalSpent,
          'debt': _debt,
          'recentOrders': _recentOrders.map((o) => o.toJson()).toList(),
          'ledger': _ledger,
        });
      }

      // Save ONLY terminal orders (delivered / cancelled) into Archive cache
      final archivedOrders = _recentOrders
          .where(
            (o) =>
                o.status == OrderStatus.delivered ||
                o.status == OrderStatus.cancelled,
          )
          .map((o) => o.toJson())
          .toList();
      await _localStorage.clearLocalArchive(effectiveProfile.id);
      if (archivedOrders.isNotEmpty) {
        await _localStorage.saveOrdersToLocalArchive(
          archivedOrders,
          effectiveProfile.id,
        );
      }
    } catch (e) {
      debugPrint('Error fetching dashboard data: $e');
      if (mounted) setState(() => _isLoading = false);
    } finally {
      _isFetching = false;
    }
  }

  Future<void> _editProfile() async {
    if (_profile == null) return;

    final l10n = AppLocalizations.of(context)!;
    final nameController = TextEditingController(text: _profile!.name);
    final phoneController = TextEditingController(text: _profile!.phone);
    final addressController = TextEditingController(text: _profile!.address);

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.editData),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: InputDecoration(labelText: l10n.fullName),
                ),
                TextField(
                  controller: phoneController,
                  decoration: InputDecoration(labelText: l10n.whatsappNumber),
                  keyboardType: TextInputType.phone,
                ),
                TextField(
                  controller: addressController,
                  decoration: InputDecoration(labelText: l10n.address),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.no),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.save),
            ),
          ],
        ),
      );

      if (result == true && mounted) {
        setState(() => _isLoading = true);
        try {
          final updatedProfile = Profile(
            id: _profile!.id,
            name: nameController.text.trim(),
            email: _profile!.email,
            phone: phoneController.text.trim(),
            address: addressController.text.trim(),
            role: _profile!.role,
            createdAt: _profile!.createdAt,
          );

          await _profileService.updateProfile(updatedProfile);
          if (mounted) {
            await _fetchDashboardData();
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('Error: $e')));
          }
        } finally {
          if (mounted) setState(() => _isLoading = false);
        }
      }
    } finally {
      nameController.dispose();
      phoneController.dispose();
      addressController.dispose();
    }
  }

  Future<void> _contactUs() async {
    try {
      final dynamic companyRow = await Supabase.instance.client
          .from('company_settings')
          .select('phone')
          .limit(1)
          .maybeSingle();

      String phoneNumber = '213668272043'; // Default fallback
      if (companyRow != null &&
          companyRow['phone'] != null &&
          companyRow['phone'].toString().trim().isNotEmpty) {
        phoneNumber = companyRow['phone'].toString();
      }

      final String formattedNumber = phoneNumber.replaceAll(
        RegExp(r'[^\d]'),
        '',
      );

      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;

      // Brand Colors
      const whatsappColor = Color(0xFF25D366);
      const viberColor = Color(0xFF7360F2);
      const phoneColor = Color(0xFF2196F3);

      showModalBottomSheet(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 24),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _buildContactOption(
                      icon: Icons.phone,
                      label: l10n.phone,
                      color: phoneColor,
                      onTap: () async {
                        Navigator.pop(context);
                        final Uri url = Uri.parse('tel:$formattedNumber');
                        if (await canLaunchUrl(url)) {
                          await launchUrl(url);
                        }
                      },
                    ),
                    _buildContactOption(
                      icon: Icons.message, // WhatsApp placeholder
                      label: 'WhatsApp',
                      color: whatsappColor,
                      onTap: () async {
                        Navigator.pop(context);
                        final Uri url = Uri.parse(
                          'whatsapp://send?phone=$formattedNumber',
                        );
                        if (await canLaunchUrl(url)) {
                          await launchUrl(
                            url,
                            mode: LaunchMode.externalApplication,
                          );
                        } else {
                          final Uri webUrl = Uri.parse(
                            'https://wa.me/$formattedNumber',
                          );
                          if (await canLaunchUrl(webUrl)) {
                            await launchUrl(
                              webUrl,
                              mode: LaunchMode.externalNonBrowserApplication,
                            );
                          }
                        }
                      },
                    ),
                    _buildContactOption(
                      icon: Icons.chat_bubble_outline, // Viber placeholder
                      label: 'Viber',
                      color: viberColor,
                      onTap: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        Navigator.pop(context);
                        final Uri url = Uri.parse(
                          'viber://chat?number=$formattedNumber',
                        );
                        if (await canLaunchUrl(url)) {
                          await launchUrl(url);
                        } else {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('Viber n\'est pas installé'),
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erreur : $e')));
      }
    }
  }

  String _shortOrderId(String rawId, {int len = 8}) {
    final normalized = rawId.replaceFirst(RegExp(r'^(?:offline_|temp_)'), '');
    if (normalized.length <= len) return normalized.toUpperCase();
    return normalized.substring(0, len).toUpperCase();
  }

  Future<void> _showOrderDetails(Order order) async {
    final l10n = AppLocalizations.of(context)!;

    // Fetch items
    List<Map<String, dynamic>> items = [];
    bool dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    ).then((_) => dialogOpen = false);

    try {
      items = await _orderService.getOrderItems(order.id);
      if (dialogOpen && mounted) Navigator.pop(context);
    } catch (e) {
      if (dialogOpen && mounted) {
        Navigator.pop(context);
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erreur détails: $e')));
      }
      return;
    }

    if (!mounted) return;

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
                    '#${_shortOrderId(order.id)}',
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
                    _buildDetailRow(
                      l10n.status,
                      _getStatusLabel(order.status, l10n),
                    ),
                    if ((order.status == OrderStatus.confirmed ||
                            order.status == OrderStatus.delivering) &&
                        order.deliveryDate != null)
                      _buildDetailRow(
                        '${l10n.shipped} - ${l10n.deliveryDate}',
                        order.deliveryDate.toString().split(' ')[0],
                      ),
                    _buildDetailRow(
                      l10n.orderDate,
                      order.createdAt.toString().split(' ')[0],
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Articles',
                      style: TextStyle(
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
                            Text(
                              '${item['product_name']} x${item['quantity']}',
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
                      formatCurrency(order.totalAmount),
                      isBold: true,
                    ),
                    _buildDetailRow(
                      l10n.paidAmount,
                      formatCurrency(order.paidAmount),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              // Optional: View Receipt Button
              SizedBox(
                width: double.infinity,
                child: Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () => _viewReceipt(order, items),
                        icon: const Icon(Icons.receipt_long),
                        label: const Text('Voir Reçu'),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    if (order.status == OrderStatus.pending) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () async {
                            Navigator.pop(context); // Close sheet first
                            await _cancelOrder(order);
                          },
                          icon: const Icon(Icons.cancel_outlined),
                          label: Text(l10n.cancelOrder),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Theme.of(context).colorScheme.errorContainer,
                            foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
                            padding: const EdgeInsets.symmetric(vertical: 16),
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
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _viewReceipt(
    Order order,
    List<Map<String, dynamic>> items,
  ) async {
    if (!mounted) return;
    bool dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    ).then((_) => dialogOpen = false);

    try {
      final profileData = {
        'name': _profile?.name ?? 'Client',
        'phone': _profile?.phone ?? '',
        'address': _profile?.address ?? '',
      };

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: _shortOrderId(order.id),
        profile: profileData,
        items: items,
        totalAmount: order.totalAmount,
        paidAmount: order.paidAmount,
        isPendingOrder: order.status != OrderStatus.delivered,
        isCopy: true,
        createdAt: order.createdAt,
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

  Future<void> _cancelOrder(Order order) async {
    final l10n = AppLocalizations.of(context)!;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.cancelOrder),
        content: Text(l10n.cancelOrderConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.no),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.yes),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (!mounted) return;
      setState(() => _isLoading = true);
      try {
        final db = DatabaseService();
        if (order.id.startsWith('offline_')) {
          await db.update(
            'orders',
            {'status': OrderStatus.cancelled.toMap},
            order.id,
          );
          await db.removeFromSyncQueue('rpc:create_customer_order', order.id);
          await db.removeFromSyncQueue('orders', order.id);
          await _localStorage.deleteOrderFromLocalArchive(
            order.id,
            order.customerId,
          );
        } else {
          if (!await ConnectivityService().isConnected()) {
            throw Exception(
              'Connexion Internet requise pour annuler une commande synchronisée.',
            );
          }
          await Supabase.instance.client
              .from('orders')
              .update({'status': OrderStatus.cancelled.toMap})
              .eq('id', order.id)
              .eq('status', 'pending');

          await db.update(
            'orders',
            {'status': OrderStatus.cancelled.toMap},
            order.id,
          );
        }

        await _fetchDashboardData();

        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('${l10n.cancelOrder} - OK')));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error: $e')));
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  void _showLanguageDialog() {
    final localeProvider = Provider.of<LocaleProvider>(context, listen: false);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Language / Langue / لغة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('English'),
              onTap: () {
                localeProvider.setLocale(const Locale('en'));
                Navigator.pop(context);
              },
            ),
            ListTile(
              title: const Text('العربية'),
              onTap: () {
                localeProvider.setLocale(const Locale('ar'));
                Navigator.pop(context);
              },
            ),
            ListTile(
              title: const Text('Français'),
              onTap: () {
                localeProvider.setLocale(const Locale('fr'));
                Navigator.pop(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: const BrandedAppBar(showDrawer: true),
      drawer: AppDrawer(
        role: 'customer',
        onPersonalInfoTap: () => _showProfileBottomSheet(l10n),
        onLanguageTap: _showLanguageDialog,
      ),
      body: RefreshIndicator(
        onRefresh: _fetchDashboardData,
        child: Column(
          children: [
            OfflineBanner(isCustomer: true, onReconnect: _fetchDashboardData),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    // Slate/Indigo Customer Identity Banner
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: const Color(0xFF4F46E5)
                                  .withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.person_outline_rounded,
                              color: Color(0xFFC7D2FE),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _profile?.name ?? 'Client',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  (_profile?.phone?.trim().isNotEmpty ?? false)
                                      ? _profile!.phone!
                                      : (_profile?.email ?? 'Espace Client'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF4F46E5)
                                  .withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: const Text(
                              'Client',
                              style: TextStyle(
                                color: Color(0xFFC7D2FE),
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Stats Cards
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _buildStatCard(
                            title: l10n.totalSpent,
                            amount: _totalSpent,
                            accentColor: const Color(0xFF4F46E5),
                            icon: Icons.shopping_bag_outlined,
                            subText: _totalSpent <= 0
                                ? l10n.zeroBalanceHint
                                : l10n.turnoverSubtitle,
                            statusPillText: l10n.detailsPill,
                            statusPillColor: const Color(0xFF4F46E5),
                            onTap: _showLedgerSheet,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildStatCard(
                            title: l10n.debt,
                            amount: _debt,
                            accentColor: _debt > 0
                                ? const Color(0xFFDC2626)
                                : const Color(0xFF059669),
                            icon: Icons.account_balance_wallet_outlined,
                            subText: _debt > 0
                                ? l10n.tapForDetails
                                : l10n.debtZeroHint,
                            statusPillText: _debt > 0
                                ? l10n.debtDuePill
                                : l10n.debtSettledPill,
                            statusPillColor: _debt > 0
                                ? const Color(0xFFDC2626)
                                : const Color(0xFF059669),
                            onTap: _showLedgerSheet,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // Active Orders Section ("In Progress")
                    _buildActiveOrdersSection(l10n),
                    const SizedBox(height: 16),

                    // Customer Debt & Payment Ledger Preview
                    _buildLedgerSection(),
                    const SizedBox(height: 16),

                    // "View Archive" Button
                    _buildActionButton(
                      l10n.deliveryArchive,
                      Icons.history,
                      [const Color(0xFF1E293B), const Color(0xFF334155)],
                      () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const AllOrdersScreen(),
                          ),
                        );
                        _fetchDashboardData();
                      },
                    ),
                  ],
                ),
              ),
            ),

            // Bottom Navigation Buttons (Products, Contact)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                children: [
                  _buildActionButton(
                    l10n.goToProducts,
                    Icons.shopping_bag_outlined,
                    [const Color(0xFF4F46E5), const Color(0xFF4338CA)],
                    () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const CategoryScreen(),
                        ),
                      );
                      _fetchDashboardData();
                    },
                  ),
                  const SizedBox(height: 12),
                  _buildActionButton(
                    l10n.contactUs,
                    Icons.phone_outlined,
                    [const Color(0xFF0F172A), const Color(0xFF1E293B)],
                    _contactUs,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard({
    required String title,
    required double amount,
    required Color accentColor,
    required IconData icon,
    required String subText,
    required String statusPillText,
    required Color statusPillColor,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isZero = amount.abs() < 0.005;
    final formatted = formatCurrency(amount).trim();
    final hasDa = formatted.endsWith('DA');
    final numberPart = hasDa
        ? formatted.substring(0, formatted.length - 2).trim()
        : formatted;

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border(
            left: BorderSide(color: accentColor, width: 4),
            top: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE2E8F0),
            ),
            right: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE2E8F0),
            ),
            bottom: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE2E8F0),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: accentColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusPillColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    statusPillText,
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: statusPillColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    numberPart,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: isZero
                          ? cs.onSurfaceVariant.withValues(alpha: 0.72)
                          : cs.onSurface,
                    ),
                  ),
                  if (hasDa) ...[
                    const SizedBox(width: 4),
                    Text(
                      'DA',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: isZero
                            ? cs.onSurfaceVariant.withValues(alpha: 0.65)
                            : accentColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    subText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 14,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLedgerSection() {
    if (_ledger.isEmpty) {
      return const SizedBox.shrink();
    }

    final preview = _ledger.take(3).toList();
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Relevé & Paiements',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
                TextButton(
                  onPressed: _showLedgerSheet,
                  child: const Text('Tout voir'),
                ),
              ],
            ),
            const Divider(height: 12),
            ...preview.map((tx) => _buildLedgerTile(tx)),
          ],
        ),
      ),
    );
  }

  Widget _buildLedgerTile(Map<String, dynamic> tx) {
    final category = tx['category']?.toString() ?? '';
    final isPayment = category == 'customer_payment';
    final isReturn = category == 'sale_return';
    final total = (tx['total_amount'] as num?)?.toDouble() ?? 0.0;
    final paid = (tx['amount_paid'] as num?)?.toDouble() ?? 0.0;
    final idStr = tx['id']?.toString() ?? '';
    final shortRef = idStr.length >= 8
        ? idStr.substring(0, 8).toUpperCase()
        : idStr.toUpperCase();
    final rawDate = tx['created_at']?.toString() ?? '';
    final parsedDate = DateTime.tryParse(rawDate)?.toLocal();
    final dateStr = parsedDate != null
        ? '${parsedDate.day.toString().padLeft(2, '0')}/${parsedDate.month.toString().padLeft(2, '0')}/${parsedDate.year}'
        : '';

    final String label = isPayment
        ? 'Paiement reçu'
        : (isReturn ? 'Avoir #AVR-$shortRef' : 'Facture #FAC-$shortRef');
    final Color accent = isPayment
        ? const Color(0xFF059669)
        : (isReturn ? const Color(0xFF0284C7) : const Color(0xFF4F46E5));

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      onTap: isPayment ? null : () => _showLedgerItemDetails(tx),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: accent.withValues(alpha: 0.12),
        child: Icon(
          isPayment
              ? Icons.payments_outlined
              : (isReturn ? Icons.assignment_return_outlined : Icons.receipt_long_outlined),
          size: 16,
          color: accent,
        ),
      ),
      title: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
      ),
      subtitle: Text(
        isPayment
            ? '$dateStr • ${tx['payment_method'] ?? 'cash'}'
            : '$dateStr • Payé: ${formatCurrency(paid)}',
        style: TextStyle(
          fontSize: 11,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: Text(
        isPayment
            ? '-${formatCurrency(total)}'
            : (isReturn ? '-${formatCurrency(total)}' : formatCurrency(total)),
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 13,
          color: accent,
        ),
      ),
    );
  }

  void _showLedgerSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.72,
        maxChildSize: 0.92,
        minChildSize: 0.45,
        expand: false,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Historique Factures & Paiements',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                'Solde dû actuel : ${formatCurrency(_debt)}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _debt > 0
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF059669),
                ),
              ),
              const Divider(height: 20),
              Expanded(
                child: _ledger.isEmpty
                    ? const Center(child: Text('Aucune opération enregistrée.'))
                    : ListView.separated(
                        controller: scrollController,
                        itemCount: _ledger.length,
                        separatorBuilder: (_, _) => const Divider(height: 8),
                        itemBuilder: (_, i) => _buildLedgerTile(_ledger[i]),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showLedgerItemDetails(Map<String, dynamic> tx) async {
    final txId = tx['id']?.toString() ?? '';
    if (txId.isEmpty) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _orderService.getCustomerTransactionItems(txId),
        builder: (context, snap) {
          final items = snap.data ?? const [];
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Détails #${txId.length >= 8 ? txId.substring(0, 8).toUpperCase() : txId.toUpperCase()}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const Divider(),
                if (snap.connectionState == ConnectionState.waiting)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(child: Text('Aucun article détaillé.')),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.45,
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (_, idx) {
                        final it = items[idx];
                        final qty = (it['quantity'] as num?)?.toInt() ?? 0;
                        final unit = (it['unit_price'] as num?)?.toDouble() ?? 0;
                        final tot = (it['total_price'] as num?)?.toDouble() ?? 0;
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            it['product_name']?.toString() ?? 'Produit',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '$qty x ${formatCurrency(unit)}',
                          ),
                          trailing: Text(
                            formatCurrency(tot),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        );
                      },
                    ),
                  ),
                const Divider(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Total',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      formatCurrency((tx['total_amount'] as num?)?.toDouble() ?? 0),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Payé'),
                    Text(
                      formatCurrency((tx['amount_paid'] as num?)?.toDouble() ?? 0),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showProfileBottomSheet(AppLocalizations l10n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
      ),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        expand: false,
        builder: (context, scrollController) => SingleChildScrollView(
          controller: scrollController,
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      l10n.personalInformation,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _buildLargeInfoRow(
                Icons.person,
                l10n.fullName,
                _profile?.name ?? '',
              ),
              _buildLargeInfoRow(
                Icons.email,
                l10n.email,
                _profile?.email ?? '',
              ),
              _buildLargeInfoRow(
                Icons.phone,
                l10n.phone,
                _profile?.phone ?? '',
              ),
              _buildLargeInfoRow(
                Icons.location_on,
                l10n.address,
                _profile?.address ?? l10n.address,
              ),
              const SizedBox(height: 32),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    _editProfile();
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(l10n.editData),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLargeInfoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12.0),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: Theme.of(context).colorScheme.primary),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard({
    required String title,
    required IconData icon,
    required Widget content,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                Icon(icon, color: Colors.grey),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(padding: const EdgeInsets.all(16.0), child: content),
        ],
      ),
    );
  }

  String _formatShortDate(DateTime dt, {bool includeTime = false}) {
    final local = dt.toLocal();
    final d =
        '${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}/${local.year}';
    if (!includeTime) return d;
    final t =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return '$d $t';
  }

  int _orderStepIndex(OrderStatus status) {
    switch (status) {
      case OrderStatus.pending:
        return 0;
      case OrderStatus.confirmed:
        return 1;
      case OrderStatus.delivering:
        return 2;
      case OrderStatus.delivered:
        return 3;
      case OrderStatus.cancelled:
        return -1;
    }
  }

  Widget _buildOrderProgressStepper(Order order, AppLocalizations l10n) {
    final cs = Theme.of(context).colorScheme;
    final activeIdx = _orderStepIndex(order.status);
    final steps = [
      (label: l10n.pending, icon: Icons.schedule_rounded),
      (label: l10n.statusConfirmed, icon: Icons.verified_outlined),
      (label: l10n.statusDelivering, icon: Icons.local_shipping_outlined),
      (label: l10n.delivered, icon: Icons.check_circle_outline),
    ];

    return Row(
      children: [
        for (int i = 0; i < steps.length; i++) ...[
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (i > 0)
                      Expanded(
                        child: Container(
                          height: 2,
                          color: i <= activeIdx
                              ? _getStatusColor(order.status)
                              : cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i <= activeIdx
                            ? _getStatusColor(order.status)
                            : cs.surfaceContainerHighest.withValues(alpha: 0.6),
                      ),
                      child: Icon(
                        i < activeIdx ? Icons.check_rounded : steps[i].icon,
                        size: 13,
                        color: i <= activeIdx
                            ? Colors.white
                            : cs.onSurfaceVariant,
                      ),
                    ),
                    if (i < steps.length - 1)
                      Expanded(
                        child: Container(
                          height: 2,
                          color: i < activeIdx
                              ? _getStatusColor(order.status)
                              : cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  steps[i].label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: i == activeIdx ? FontWeight.w800 : FontWeight.w500,
                    color: i <= activeIdx
                        ? (i == activeIdx
                            ? _getStatusColor(order.status)
                            : cs.onSurface)
                        : cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildOrderRow(Order order, AppLocalizations l10n) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = _getStatusColor(order.status);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasDriver =
        order.driverId != null && order.driverId!.trim().isNotEmpty;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 5.0),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.25),
        ),
      ),
      child: InkWell(
        onTap: () => _showOrderDetails(order),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(12.0),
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
                        Row(
                          children: [
                            Text(
                              '#${_shortOrderId(order.id, len: 5)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _getStatusLabel(order.status, l10n),
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: statusColor,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _formatShortDate(order.createdAt, includeTime: true),
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatCurrency(order.totalAmount),
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.tapForDetails,
                        style: TextStyle(
                          fontSize: 10,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _buildOrderProgressStepper(order, l10n),
              if (order.deliveryDate != null ||
                  hasDriver ||
                  order.status == OrderStatus.pending) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if ((order.status == OrderStatus.confirmed ||
                            order.status == OrderStatus.delivering) &&
                        order.deliveryDate != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2563EB).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.event_available_rounded,
                              size: 12,
                              color: Color(0xFF2563EB),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${l10n.deliveryDate}: ${_formatShortDate(order.deliveryDate!)}',
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: Color(0xFF2563EB),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (hasDriver)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF4F46E5).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.delivery_dining_outlined,
                              size: 12,
                              color: Color(0xFF4F46E5),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              l10n.driverAssigned,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: Color(0xFF4F46E5),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (order.status == OrderStatus.pending)
                      OutlinedButton.icon(
                        onPressed: () => _cancelOrder(order),
                        icon: const Icon(Icons.close_rounded, size: 14),
                        label: Text(
                          l10n.cancelOrder,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: cs.error,
                          side: BorderSide(
                            color: cs.error.withValues(alpha: 0.45),
                          ),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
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
  }

  Color _getStatusColor(OrderStatus status) {
    switch (status) {
      case OrderStatus.delivered:
        return const Color(0xFF059669);
      case OrderStatus.confirmed:
        return const Color(0xFF2563EB);
      case OrderStatus.delivering:
        return const Color(0xFF4F46E5);
      case OrderStatus.pending:
        return const Color(0xFFD97706);
      default:
        return Colors.grey;
    }
  }

  String _getStatusLabel(OrderStatus status, AppLocalizations l10n) {
    switch (status) {
      case OrderStatus.delivered:
        return l10n.delivered;
      case OrderStatus.confirmed:
        return l10n.statusConfirmed;
      case OrderStatus.delivering:
        return l10n.statusDelivering;
      case OrderStatus.cancelled:
        return l10n.statusCancelled;
      case OrderStatus.pending:
        return l10n.pending;
    }
  }

  Widget _buildActionButton(
    String title,
    IconData icon,
    List<Color> colors,
    VoidCallback onTap,
  ) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: colors),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ElevatedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, color: Colors.white),
        label: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveOrdersSection(AppLocalizations l10n) {
    // UI-LEVEL FILTER: Show ONLY active orders (Pending, Shipped/Confirmed, Delivering)
    final activeOrders = _recentOrders
        .where(
          (o) =>
              o.status != OrderStatus.delivered &&
              o.status != OrderStatus.cancelled,
        )
        .toList();

    if (activeOrders.isEmpty) {
      return _buildSectionCard(
        title: l10n.currentOrders, // "In Progress"
        icon: Icons.assignment_outlined,
        content: Center(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  size: 48,
                  color: Colors.green.shade200,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.noActiveOrders,
                  style: TextStyle(color: Colors.grey.shade600, fontSize: 16),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return _buildSectionCard(
      title: l10n.currentOrders, // "In Progress" mapped to "Current Orders"
      icon: Icons.local_shipping_outlined,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: activeOrders
            .map((order) => _buildOrderRow(order, l10n))
            .toList(),
      ),
    );
  }

  Widget _buildContactOption({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 12),
        child: Column(
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: 0.3),
                    blurRadius: 8,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(icon, color: Colors.white, size: 30),
            ),
            const SizedBox(height: 12),
            Text(
              label,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}
