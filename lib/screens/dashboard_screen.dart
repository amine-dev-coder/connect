import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/theme_provider.dart';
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
import '../models/profile.dart'; // import required for OrderService/Supabase calls if extended
import '../models/order.dart';
import '../models/enums.dart';
import '../widgets/app_drawer.dart';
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
  bool _isLoading = true;
  StreamSubscription? _orderSubscription;

  final _profileService = ProfileService();
  final _orderService = OrderService();
  final _localStorage = LocalStorageService();
  final _cacheService = PersistentCacheService();
  final String _cacheKey = 'dashboard_data';

  @override
  void initState() {
    super.initState();
    _loadFromCacheAndFetch();
  }

  Future<void> _loadFromCacheAndFetch() async {
    final cachedData = await _cacheService.getCache(_cacheKey);
    if (cachedData != null && mounted) {
      setState(() {
        _totalSpent = (cachedData['totalSpent'] ?? 0).toDouble();
        _debt = (cachedData['debt'] ?? 0).toDouble();
        _recentOrders = (cachedData['recentOrders'] as List)
            .map((o) => Order.fromJson(o))
            .toList();
        _isLoading = false;
      });
    }
    _fetchDashboardData();
    _initOrderSubscription();
  }

  @override
  void dispose() {
    _orderSubscription?.cancel();
    super.dispose();
  }

  void _initOrderSubscription() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _orderSubscription = _orderService.getOrderStream(user.id).listen((_) {
      _fetchDashboardData();
    });
  }

  Future<void> _fetchDashboardData() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    try {
      final profile = await _profileService.getProfile(user.id);
      final recentOrders = await _orderService.getRecentOrders(user.id);
      final stats = await _orderService.getOrderStats(user.id);

      setState(() {
        _profile = profile;
        _totalSpent = stats['totalSpent'] ?? 0;
        _debt = stats['debt'] ?? 0;
        _recentOrders = recentOrders;
        _isLoading = false;
      });

      // Save to cache
      await _cacheService.setCache(_cacheKey, {
        'totalSpent': _totalSpent,
        'debt': _debt,
        'recentOrders': _recentOrders.map((o) => o.toJson()).toList(),
      });

      // Save to local archive "immediately upon delivery or first view"
      if (recentOrders.isNotEmpty) {
        await _localStorage.saveOrdersToLocalArchive(
            recentOrders.map((o) => o.toJson()).toList(), user.id);
      }
    } catch (e) {
      debugPrint('Error fetching dashboard data: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _editProfile() async {
    if (_profile == null) return;

    final l10n = AppLocalizations.of(context)!;
    final nameController = TextEditingController(text: _profile!.name);
    final phoneController = TextEditingController(text: _profile!.phone);
    final addressController = TextEditingController(text: _profile!.address);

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

    if (result == true) {
      setState(() => _isLoading = true);
      try {
        final updatedProfile = Profile(
            id: _profile!.id,
            name: nameController.text.trim(),
            email: _profile!.email,
            phone: phoneController.text.trim(),
            address: addressController.text.trim(),
            role: _profile!.role,
            createdAt: _profile!.createdAt);

        await _profileService.updateProfile(updatedProfile);
        await _fetchDashboardData();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e')),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _contactUs() async {
    try {
      final dynamic settingsResponse = await Supabase.instance.client
          .from('settings')
          .select('value')
          .eq('key', 'whatsapp_number')
          .maybeSingle();

      String phoneNumber = '213668272043'; // Default
      if (settingsResponse != null && settingsResponse['value'] != null) {
        phoneNumber = settingsResponse['value'].toString();
      }

      final String formattedNumber =
          phoneNumber.replaceAll(RegExp(r'[^\d]'), '');

      final l10n = AppLocalizations.of(context)!;

      // Brand Colors
      const whatsappColor = Color(0xFF25D366);
      const viberColor = Color(0xFF7360F2);
      const phoneColor = Color(0xFF2196F3);

      if (!mounted) return;

      showModalBottomSheet(
        context: context,
        backgroundColor: Colors.white,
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
                  color: Colors.grey[300],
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
                        final Uri url =
                            Uri.parse('whatsapp://send?phone=$formattedNumber');
                        if (await canLaunchUrl(url)) {
                          await launchUrl(url,
                              mode: LaunchMode.externalApplication);
                        } else {
                          final Uri webUrl =
                              Uri.parse('https://wa.me/$formattedNumber');
                          if (await canLaunchUrl(webUrl)) {
                            await launchUrl(webUrl,
                                mode: LaunchMode.externalNonBrowserApplication);
                          }
                        }
                      },
                    ),
                    _buildContactOption(
                      icon: Icons.chat_bubble_outline, // Viber placeholder
                      label: 'Viber',
                      color: viberColor,
                      onTap: () async {
                        Navigator.pop(context);
                        final Uri url =
                            Uri.parse('viber://chat?number=$formattedNumber');
                        if (await canLaunchUrl(url)) {
                          await launchUrl(url);
                        } else {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Viber not installed')),
                            );
                          }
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    }
  }

  Future<void> _showOrderDetails(Order order) async {
    final l10n = AppLocalizations.of(context)!;

    // Fetch items
    List<Map<String, dynamic>> items = [];
    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(child: CircularProgressIndicator()),
      );

      items = await _orderService.getOrderItems(order.id);

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error details: $e')),
        );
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
                    '#${order.id.substring(0, 8).toUpperCase()}',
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
                    _buildDetailRow(
                        l10n.status, _getStatusLabel(order.status, l10n)),
                    if (order.status == OrderStatus.shipped &&
                        order.deliveryDate != null)
                      _buildDetailRow('${l10n.shipped} - ${l10n.deliveryDate}',
                          order.deliveryDate.toString().split(' ')[0]),
                    _buildDetailRow(l10n.orderDate,
                        order.createdAt.toString().split(' ')[0]),
                    const SizedBox(height: 16),
                    Text(l10n.goToProducts,
                        style: const TextStyle(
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
                        l10n.total, formatCurrency(order.totalAmount),
                        isBold: true),
                    _buildDetailRow(
                        l10n.paidAmount, formatCurrency(order.paidAmount)),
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
                        label: const Text('View Receipt'),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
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
                            backgroundColor: Colors.red.shade50,
                            foregroundColor: Colors.red,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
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
                  fontWeight: isBold ? FontWeight.bold : FontWeight.normal),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _viewReceipt(
      Order order, List<Map<String, dynamic>> items) async {
    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(child: CircularProgressIndicator()),
      );

      // Simple profile fallback if not loaded
      final profileData = {
        'name': _profile?.name ?? 'Customer',
        'phone': _profile?.phone ?? '',
        'address': _profile?.address ?? '',
      };

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: order.id.substring(0, 8).toUpperCase(),
        profile: profileData,
        items: items,
        totalAmount: order.totalAmount,
        paidAmount: order.paidAmount,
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
        await Supabase.instance.client
            .from('orders')
            .update({'status': OrderStatus.cancelled.toMap}).eq('id', order.id);

        await _fetchDashboardData();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${l10n.cancelOrder} - OK')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e')),
          );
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
      appBar: const BrandedAppBar(
        showDrawer: true,
      ),
      drawer: AppDrawer(
        onPersonalInfoTap: () => _showProfileBottomSheet(l10n),
        onLanguageTap: _showLanguageDialog,
      ),
      body: RefreshIndicator(
        onRefresh: _fetchDashboardData,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    // Stats Cards
                    Row(
                      children: [
                        Expanded(
                          child: _buildStatCard(
                            l10n.totalSpent,
                            '${_totalSpent.toStringAsFixed(0)} ${l10n.currency}',
                            const Color(0xFFE3F2FD),
                            const Color(0xFF1976D2),
                            l10n.lastOrder,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildStatCard(
                            l10n.debt,
                            '${_debt.toStringAsFixed(0)} ${l10n.currency}',
                            const Color(0xFFFFEBEE),
                            const Color(0xFFD32F2F),
                            l10n.bestPriceAlert(0).split(':')[0],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),

                    // Active Orders Section ("In Progress")
                    _buildActiveOrdersSection(l10n),
                    const SizedBox(height: 12),

                    // "View Archive" Button
                    _buildActionButton(
                      l10n.deliveryArchive,
                      Icons.history,
                      const [Color(0xFF9E9E9E), Color(0xFF616161)],
                      () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const AllOrdersScreen()),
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
                    const [Color(0xFF64B5F6), Color(0xFF1976D2)],
                    () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const CategoryScreen()),
                      );
                      _fetchDashboardData();
                    },
                  ),
                  const SizedBox(height: 12),
                  _buildActionButton(
                    l10n.contactUs,
                    Icons.phone_outlined,
                    const [Color(0xFF81C784), Color(0xFF388E3C)],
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

  Widget _buildStatCard(String title, String value, Color bgColor,
      Color textColor, String subText) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: textColor.withOpacity(0.8),
            ),
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: textColor,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              color: textColor.withOpacity(0.6),
            ),
          ),
        ],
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
                          fontSize: 22, fontWeight: FontWeight.bold),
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
                  Icons.person, l10n.fullName, _profile?.name ?? ''),
              _buildLargeInfoRow(
                  Icons.email, l10n.email, _profile?.email ?? ''),
              _buildLargeInfoRow(
                  Icons.phone, l10n.phone, _profile?.phone ?? ''),
              _buildLargeInfoRow(Icons.location_on, l10n.address,
                  _profile?.address ?? l10n.address),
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
                        borderRadius: BorderRadius.circular(12)),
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
              color: Colors.blue.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: Colors.blue),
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
                      fontSize: 16, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard(
      {required String title,
      required IconData icon,
      required Widget content}) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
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
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: content,
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        children: [
          Icon(icon, size: 16, color: Colors.grey),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderRow(Order order, AppLocalizations l10n) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.withOpacity(0.1)),
      ),
      child: InkWell(
        onTap: () => _showOrderDetails(order),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // Left Side: ID and Date
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('#${order.id.substring(0, 5)}',
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        Text(
                          // Using orderDate label for creation date
                          '${l10n.orderDate}: ${order.createdAt.toString().split(' ')[0]}',
                          style:
                              const TextStyle(fontSize: 10, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Right Side: Amount and Status
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${order.totalAmount} ${l10n.currency}',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: _getStatusColor(order.status).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          _getStatusLabel(order.status, l10n),
                          style: TextStyle(
                            fontSize: 10,
                            color: _getStatusColor(order.status),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.chevron_right, size: 16, color: Colors.grey),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Color _getStatusColor(OrderStatus status) {
    switch (status) {
      case OrderStatus.delivered:
        return Colors.green;
      case OrderStatus.shipped:
        return Colors.orange;
      case OrderStatus.pending:
        return Colors.blue;
      default:
        return Colors.grey;
    }
  }

  String _getStatusLabel(OrderStatus status, AppLocalizations l10n) {
    switch (status) {
      case OrderStatus.delivered:
        return l10n.delivered;
      case OrderStatus.shipped:
        return l10n.shipped;
      case OrderStatus.pending:
        return l10n.pending;
      default:
        return status.toString();
    }
  }

  Widget _buildActionButton(
      String title, IconData icon, List<Color> colors, VoidCallback onTap) {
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
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  Widget _buildActiveOrdersSection(AppLocalizations l10n) {
    // Find active orders (Pending, Shipped)
    final activeOrders = _recentOrders
        .where((o) =>
            o.status == OrderStatus.pending || o.status == OrderStatus.shipped)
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
                Icon(Icons.check_circle_outline,
                    size: 48, color: Colors.green.shade200),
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
        children:
            activeOrders.map((order) => _buildOrderRow(order, l10n)).toList(),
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
                    color: color.withOpacity(0.3),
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
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
