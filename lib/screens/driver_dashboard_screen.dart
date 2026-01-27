import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/app_drawer.dart';
import 'package:provider/provider.dart';
import '../providers/theme_provider.dart';
import '../providers/locale_provider.dart';
import '../models/profile.dart';
import '../services/profile_service.dart' as profile_service_full;
import '../utils/formatters.dart';
import 'driver_archive_screen.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/receipt_service.dart';
import '../services/order_service.dart' as import_order_service;
import '../services/profile_service.dart' as import_profile_service;
import '../models/profile.dart';
import 'category_screen.dart';
import 'debtors_list_screen.dart';
import '../services/persistent_cache_service.dart';
import '../widgets/payment_confirmation_dialog.dart';
import 'cash_register_screen.dart';
import '../services/cash_register_service.dart';
import 'order_modification_screen.dart';

class DriverDashboardScreen extends StatefulWidget {
  const DriverDashboardScreen({super.key});

  @override
  State<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends State<DriverDashboardScreen> {
  List<Map<String, dynamic>> _assignedOrders = [];
  bool _isLoading = true;
  double _totalToCollect = 0;
  int _pendingCount = 0;
  double _todayCollection = 0;
  String? _currentUserEmail;
  String? _currentUserRole;
  Profile? _profile;
  final _profileServiceInstance = profile_service_full.ProfileService();
  final _cacheService = PersistentCacheService();
  final _cashRegisterService = CashRegisterService();
  final String _cacheKey = 'driver_dashboard_data';
  double _currentCashBalance = 0;

  @override
  void initState() {
    super.initState();
    _loadCacheThenFetch();
  }

  Future<void> _loadCacheThenFetch() async {
    try {
      final cachedData = await _cacheService.getCache(_cacheKey);
      if (cachedData != null) {
        setState(() {
          _assignedOrders =
              List<Map<String, dynamic>>.from(cachedData['assigned_orders']);
          _totalToCollect = (cachedData['total_to_collect'] as num).toDouble();
          _pendingCount = cachedData['pending_count'] as int;
          _todayCollection = (cachedData['today_collection'] as num).toDouble();
          _currentUserEmail = cachedData['email'];
          _currentUserRole = cachedData['role'];
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading driver cache: $e');
    }
    _fetchAssignedOrders();
    _fetchCashRegister();
  }

  Future<void> _fetchCashRegister() async {
    final register =
        await _cashRegisterService.getRegisterForDate(DateTime.now());
    if (mounted) {
      setState(() {
        _currentCashBalance = register?.expectedBalance ?? 0.0;
      });
    }
  }

  Future<void> _fetchAssignedOrders() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    if (_assignedOrders.isEmpty) {
      setState(() => _isLoading = true);
    }

    try {
      final dynamic ordersResponse = await Supabase.instance.client
          .from('orders')
          .select(
              '*, customer:profiles!orders_customer_id_fkey(name, phone, address)')
          .or('driver_id.eq.${user.id},driver_id.is.null')
          .order('created_at', ascending: false);

      final List ordersList = ordersResponse as List;
      double toCollect = 0;
      int pending = 0;
      double todayCash = 0;
      final now = DateTime.now();

      for (var order in ordersList) {
        if (order['status'] != 'delivered') {
          pending++;
          toCollect += (order['total_amount'] as num).toDouble() -
              (order['paid_amount'] as num).toDouble();
        } else if (order['delivered_at'] != null) {
          final deliveredAt = DateTime.parse(order['delivered_at']);
          if (deliveredAt.year == now.year &&
              deliveredAt.month == now.month &&
              deliveredAt.day == now.day) {
            todayCash += (order['total_amount'] as num).toDouble();
          }
        }
      }

      final dynamic profileResponse = await Supabase.instance.client
          .from('profiles')
          .select('email, role')
          .eq('id', user.id)
          .single();

      final filteredOrders = List<Map<String, dynamic>>.from(
          ordersList.where((o) => o['status'] != 'delivered'));

      // Save to cache
      await _cacheService.setCache(_cacheKey, {
        'assigned_orders': filteredOrders,
        'total_to_collect': toCollect,
        'pending_count': pending,
        'today_collection': todayCash,
        'email': profileResponse['email'],
        'role': profileResponse['role'],
      });

      if (mounted) {
        setState(() {
          _assignedOrders = filteredOrders;
          _totalToCollect = toCollect;
          _pendingCount = pending;
          _todayCollection = todayCash;
          _currentUserEmail = profileResponse['email'];
          _currentUserRole = profileResponse['role'];
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching assigned orders: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
    _fetchProfile();
  }

  Future<void> _fetchProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final profile = await _profileServiceInstance.getProfile(user.id);
      if (mounted) setState(() => _profile = profile);
    } catch (e) {
      debugPrint('Error fetching profile: $e');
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

        await _profileServiceInstance.updateProfile(updatedProfile);
        await _fetchProfile();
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

  Future<void> _confirmDelivery(Map<String, dynamic> order) async {
    final l10n = AppLocalizations.of(context)!;
    final totalOrderAmount = (order['total_amount'] as num).toDouble();

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => PaymentConfirmationDialog(
        totalAmount: totalOrderAmount,
      ),
    );

    if (result != null) {
      final paidAmount = result['paid']!;
      final discount = result['discount'] ?? 0.0;
      final finalOrderTotal = totalOrderAmount - discount; // Effective total

      setState(() => _isLoading = true);
      try {
        double previousDebt = 0;
        try {
          previousDebt = await import_order_service.OrderService()
              .getDebt(order['customer_id']);
        } catch (e) {
          debugPrint('Error fetching debt for receipt: $e');
        }

        await Supabase.instance.client.from('orders').update({
          'status': 'delivered',
          'paid_amount': paidAmount,
          'total_amount': finalOrderTotal, // Update total with discount applied
          'delivered_at': DateTime.now().toIso8601String(),
          'delivered_by': Supabase.instance.client.auth.currentUser!.id,
        }).eq('id', order['id']);

        // Generate and Share Receipt
        final customer = order['customer'] as Map<String, dynamic>;

        // Fetch strict items again or reuse if in order object
        final itemsRaw = order['items'] as List<dynamic>? ?? [];
        final items = List<Map<String, dynamic>>.from(itemsRaw);

        final pdfFile = await ReceiptService.generateReceipt(
          orderId: order['id'].toString().split('-')[0].toUpperCase(),
          profile: customer,
          items: items,
          totalAmount: totalOrderAmount, // Pass ORIGINAL total
          paidAmount: paidAmount,
          previousDebt: previousDebt,
          discount: discount,
        );

        await Share.shareXFiles(
          [XFile(pdfFile.path)],
          text: 'Receipt for Order #${order['id'].toString().substring(0, 5)}',
        );

        if (paidAmount > 0) {
          await _cashRegisterService.addTransactionByDate(
            DateTime.now(),
            'Delivery #${order['id'].toString().substring(0, 5)}',
            paidAmount,
            true,
            'delivery',
          );
          _fetchCashRegister(); // Update UI
        }

        await _fetchAssignedOrders();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(e.toString())));
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _showAcceptOrderDialog(String orderId, String customerId,
      double orderTotal, Map<String, dynamic> customer) async {
    setState(() => _isLoading = true);
    double previousDebt = 0;
    try {
      previousDebt =
          await import_order_service.OrderService().getDebt(customerId);
    } catch (e) {
      debugPrint('Error fetching debt: $e');
    } finally {
      setState(() => _isLoading = false);
    }

    if (!mounted) return;

    final totalDue = previousDebt + orderTotal;
    final l10n = AppLocalizations.of(context)!;
    DateTime? selectedDate;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(l10n.acceptOrderTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildDialogRow(l10n.newOrderAmount, formatCurrency(orderTotal)),
              _buildDialogRow(l10n.previousDebt, formatCurrency(previousDebt),
                  color: Colors.red),
              const Divider(),
              _buildDialogRow(l10n.totalDue, formatCurrency(totalDue),
                  isBold: true, fontSize: 18),
              const SizedBox(height: 16),
              const Text(
                'Select expected delivery date:',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: DateTime.now().add(const Duration(days: 1)),
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(const Duration(days: 30)),
                  );
                  if (picked != null) {
                    setDialogState(() => selectedDate = picked);
                  }
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.calendar_today, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        selectedDate != null
                            ? selectedDate.toString().split(' ')[0]
                            : 'Pick a date',
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.no),
            ),
            ElevatedButton(
              onPressed: selectedDate == null
                  ? null
                  : () {
                      Navigator.pop(context);
                      _acceptOrder(orderId, selectedDate!, customer);
                    },
              child: Text(l10n.confirmAcceptance),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDialogRow(String label, String value,
      {Color? color, bool isBold = false, double fontSize = 14}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 14),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _acceptOrder(String orderId, DateTime deliveryDate,
      Map<String, dynamic> customer) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client.from('orders').update({
        'driver_id': user.id,
        'status': 'shipped',
        'delivery_date': deliveryDate.toIso8601String(),
      }).eq('id', orderId);

      // Trigger Push Notification to Customer
      // In a production app, this would be handled by a Supabase Edge Function
      // listening to database changes. For this demo, we can call a service
      // that sends the notification using the customer's FCM token.
      final fcmToken = customer['fcm_token'];
      if (fcmToken != null) {
        final formattedDate = deliveryDate.toString().split(' ')[0];
        try {
          // We would call an actual FCM sending service here.
          // Since we don't have the server key here, we'll mark it as a placeholder.
          debugPrint(
              'Sending FCM Notification to $fcmToken: Order accepted, delivery on $formattedDate');
        } catch (e) {
          debugPrint('Error sending notification: $e');
        }
      }

      await _fetchAssignedOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error accepting order: $e')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: const BrandedAppBar(
        showDrawer: true,
      ),
      drawer: AppDrawer(
        role: 'driver',
        onPersonalInfoTap: () => _showProfileBottomSheet(l10n),
        onLanguageTap: _showLanguageDialog,
      ),
      body: RefreshIndicator(
        onRefresh: _fetchAssignedOrders,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.driverDashboard,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _buildSummaryCard(
                            l10n.todaysCash,
                            '${_todayCollection.toStringAsFixed(0)} ${l10n.currency}',
                            const Color(0xFFE8F5E9),
                            const Color(0xFF2E7D32),
                            Icons.savings_outlined,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildSummaryCard(
                            l10n.toDeliver,
                            '$_pendingCount',
                            const Color(0xFFFFF3E0),
                            const Color(0xFFEF6C00),
                            Icons.local_shipping_outlined,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // CASH REGISTER CARD
                    InkWell(
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const CashRegisterScreen()),
                        );
                        _fetchCashRegister(); // Refresh on return
                      },
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE3F2FD),
                          borderRadius: BorderRadius.circular(16),
                          border:
                              Border.all(color: Colors.blue.withOpacity(0.3)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.account_balance_wallet,
                                  color: Colors.blue),
                            ),
                            const SizedBox(width: 16),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Cash Register',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.blueGrey,
                                  ),
                                ),
                                Text(
                                  formatCurrency(_currentCashBalance),
                                  style: const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.blue,
                                  ),
                                ),
                              ],
                            ),
                            const Spacer(),
                            const Icon(Icons.arrow_forward_ios,
                                size: 14, color: Colors.blueGrey),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    if (_currentUserRole != null &&
                        _currentUserRole != 'driver')
                      Container(
                        margin: const EdgeInsets.symmetric(vertical: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.shade100,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warning, color: Colors.red),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.warningRole(_currentUserRole!),
                                style: const TextStyle(
                                    color: Colors.red,
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 16),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const DriverArchiveScreen()),
                        );
                      },
                      icon: const Icon(Icons.archive_outlined),
                      label: Text(l10n.viewDeliveryArchive),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      l10n.assignedOrders,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_assignedOrders.isEmpty)
              SliverFillRemaining(
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.assignment_turned_in_outlined,
                          size: 64, color: Colors.grey.shade400),
                      const SizedBox(height: 16),
                      Text(
                        l10n.noAssignedOrders,
                        style: TextStyle(
                            color: Colors.grey.shade600, fontSize: 16),
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final order = _assignedOrders[index];
                      final customer =
                          order['customer'] as Map<String, dynamic>?;
                      final isDelivered = order['status'] == 'delivered';

                      return InkWell(
                        onTap: () => _showAcceptOrderDialog(
                          order['id'],
                          order['customer_id'],
                          (order['total_amount'] as num).toDouble(),
                          customer ?? {},
                        ),
                        child:
                            _buildOrderCard(order, customer, isDelivered, l10n),
                      );
                    },
                    childCount: _assignedOrders.length,
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
          ],
        ),
      ),
    );
  }

  void _showPayDebtDialog() {
    showDialog(
      context: context,
      builder: (context) => const PayDebtDialog(),
    );
  }

  Widget _buildSummaryCard(String title, String value, Color bgColor,
      Color textColor, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: textColor, size: 24),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: textColor.withOpacity(0.8),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderCard(Map<String, dynamic> order,
      Map<String, dynamic>? customer, bool isDelivered, AppLocalizations l10n) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '#${order['id'].toString().substring(0, 5)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    Text(
                      order['created_at'] != null
                          ? '${order['created_at'].toString().split('T')[0]} ${order['created_at'].toString().split('T')[1].substring(0, 5)}'
                          : '',
                      style: const TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: isDelivered
                        ? Colors.green.withOpacity(0.1)
                        : Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    isDelivered
                        ? l10n.delivered
                        : order['status'].toUpperCase(),
                    style: TextStyle(
                      color: isDelivered ? Colors.green : Colors.orange,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12.0),
              child: Divider(height: 1),
            ),
            _buildInfoRow(
                Icons.person_outline, customer?['name'] ?? 'Unknown Customer'),
            _buildPhoneRow(customer?['phone'] ?? 'No Phone'),
            _buildInfoRow(Icons.location_on_outlined,
                customer?['address'] ?? 'No Address'),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${l10n.total}:',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '${formatCurrency((order['total_amount'] as num).toDouble())}',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
            if (isDelivered) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('${l10n.paidAmount}:',
                      style: const TextStyle(
                          color: Colors.green, fontWeight: FontWeight.bold)),
                  Text(
                    '${formatCurrency((order['paid_amount'] as num).toDouble())}',
                    style: const TextStyle(
                        color: Colors.green, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ],
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12.0),
              child: Divider(height: 1),
            ),
            Theme(
              data:
                  Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                iconColor: Theme.of(context).colorScheme.primary,
                title: Text(
                  'View Items (${(order['items'] as List?)?.length ?? 0})',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
                children: [
                  ...(order['items'] as List? ?? []).map((item) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4.0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              '${item['product_name']} x${item['quantity']}',
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          Text(
                            formatCurrency(
                                (item['total_price'] as num).toDouble()),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                  const SizedBox(height: 8),
                ],
              ),
            ),
            if (!isDelivered) ...[
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: order['driver_id'] == null
                    ? ElevatedButton.icon(
                        onPressed: () {
                          if (order['customer_id'] == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text('No customer linked')));
                            return;
                          }
                          _showAcceptOrderDialog(
                            order['id'],
                            order['customer_id'],
                            (order['total_amount'] as num).toDouble(),
                            customer ?? {},
                          );
                        },
                        icon: const Icon(Icons.add_shopping_cart),
                        label: Text(l10n.viewAndAccept),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blue,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      )
                    : ElevatedButton.icon(
                        onPressed: () => _confirmDelivery(order),
                        icon: const Icon(Icons.check_circle_outline),
                        label: Text(l10n.confirmDelivery),
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primary,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
              ),
              if (order['driver_id'] != null) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 45,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final result = await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) =>
                              OrderModificationScreen(order: order),
                        ),
                      );
                      if (result == true) {
                        _fetchAssignedOrders();
                      }
                    },
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(l10n.editOrder),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.grey),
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

  Widget _buildPhoneRow(String phone) {
    return InkWell(
      onTap: () {
        if (phone == 'No Phone') return;
        showModalBottomSheet(
          context: context,
          builder: (context) => Container(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.phone, color: Colors.green),
                  title: const Text('Call'),
                  onTap: () {
                    Navigator.pop(context);
                    launchUrl(Uri.parse('tel:$phone'));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.message, color: Colors.blue),
                  title: const Text('SMS'),
                  onTap: () {
                    Navigator.pop(context);
                    launchUrl(Uri.parse('sms:$phone'));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.chat_bubble_outline,
                      color: Colors.green),
                  title: const Text('WhatsApp'),
                  onTap: () async {
                    Navigator.pop(context);
                    final String url = formatWhatsAppUrl(phone);
                    final Uri whatsappUri = Uri.parse(url);
                    if (await canLaunchUrl(whatsappUri)) {
                      await launchUrl(whatsappUri,
                          mode: LaunchMode.externalApplication);
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4.0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.phone_outlined, size: 18, color: Colors.blue),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                phone,
                style: const TextStyle(
                  fontSize: 14,
                  color: Colors.blue,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PayDebtDialog extends StatefulWidget {
  const PayDebtDialog({super.key});

  @override
  State<PayDebtDialog> createState() => _PayDebtDialogState();
}

class _PayDebtDialogState extends State<PayDebtDialog> {
  Profile? _selectedCustomer;
  double _currentDebt = 0;
  bool _isLoadingDebt = false;
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _nameController =
      TextEditingController(); // For autocomplete
  bool _isProcessing = false;

  Future<void> _fetchDebt(String customerId) async {
    setState(() => _isLoadingDebt = true);
    try {
      final debt =
          await import_order_service.OrderService().getDebt(customerId);
      setState(() {
        _currentDebt = debt;
        _isLoadingDebt = false;
        // Pre-fill full amount, but user can edit
        // _amountController.text = debt.toString();
      });
    } catch (e) {
      debugPrint('Error fetching debt: $e');
      setState(() => _isLoadingDebt = false);
    }
  }

  // Need to import OrderService and ProfileService properly.
  // But wait, OrderService is not imported in this file yet (it was used via Supabase directly or not at all).
  // I should check imports. The file has `import '../services/receipt_service.dart';`.
  // I will assume I need to fix imports if `import_order_service` is not valid.
  // I used `import_order_service` as a placeholder because I can't easily see imports at the top without scrolling.
  // I'll fix imports in a separate Edit if needed, or I can rely on existing if available.
  // Actually, I'll add the imports at the top in this same edit if I can, OR just use `OrderService` and hope it's imported or I'll fix it.
  // Wait, I am replacing the bottom part of the file. I CANNOT easily add imports to the top.
  // I will implement the class here and then add imports in a separate call if they are missing.

  Future<void> _processPayment() async {
    if (_selectedCustomer == null || _amountController.text.isEmpty) return;

    final amount = double.tryParse(_amountController.text);
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.invalidAmount)),
      );
      return;
    }

    setState(() => _isProcessing = true);

    try {
      final user = Supabase.instance.client.auth.currentUser;

      // Create Zero-Total Order
      final val = {
        'customer_id': _selectedCustomer!.id,
        'total_amount': 0, // Zero total for debt payment
        'status': 'delivered',
        'items': [],
        'paid_amount': amount,
        'driver_id': user?.id,
        'delivered_by': user?.id,
        'delivered_at': DateTime.now().toIso8601String(),
      };

      final insertedOrder = (await Supabase.instance.client
          .from('orders')
          .insert(val)
          .select('id')
          .single()) as Map<String, dynamic>;

      final orderIdRaw = insertedOrder['id']?.toString() ?? 'UNKNOWN';
      final orderId = orderIdRaw.length >= 8
          ? orderIdRaw.substring(0, 8).toUpperCase()
          : orderIdRaw.toUpperCase();

      // Generate Receipt
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: orderId,
        profile: _selectedCustomer!
            .toJson(), // Assuming toJson matches structure needed or map
        items: [],
        totalAmount: 0,
        paidAmount: amount,
        previousDebt: _currentDebt,
        isDebtPaymentOnly: true,
      );

      await Share.shareXFiles(
        [XFile(pdfFile.path)],
        text: 'Receipt for Debt Payment #$orderId',
      );

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l10n.payDebtOnly),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_selectedCustomer == null) Text(l10n.searchCustomerDebt),

            // Autocomplete for Customer
            LayoutBuilder(
              builder: (context, constraints) {
                return Autocomplete<Profile>(
                  optionsBuilder: (TextEditingValue textEditingValue) {
                    if (textEditingValue.text == '') {
                      return const Iterable<Profile>.empty();
                    }
                    // We need ProfileService.
                    // I will assume ProfileService is available or I need to import it.
                    // For now, I'll instantiate it directly if possible or use a static method if I change it.
                    // Ideally, use: import '../services/profile_service.dart';
                    return import_profile_service.ProfileService()
                        .searchProfiles(textEditingValue.text);
                  },
                  displayStringForOption: (Profile option) => option.name,
                  onSelected: (Profile selection) {
                    setState(() {
                      _selectedCustomer = selection;
                      _currentDebt = 0; // Reset
                    });
                    _fetchDebt(selection.id);
                  },
                  optionsViewBuilder: (context, onSelected, options) {
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4,
                        child: Container(
                          width: constraints.maxWidth,
                          constraints: const BoxConstraints(maxHeight: 200),
                          child: ListView.builder(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            itemCount: options.length,
                            itemBuilder: (BuildContext context, int index) {
                              final Profile option = options.elementAt(index);
                              return ListTile(
                                title: Text(option.name),
                                subtitle: Text(option.phone ?? ''),
                                onTap: () => onSelected(option),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),

            if (_selectedCustomer != null) ...[
              const SizedBox(height: 20),
              Text(l10n.customerName(_selectedCustomer!.name),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              if (_isLoadingDebt)
                const Padding(
                  padding: EdgeInsets.only(top: 8.0),
                  child: LinearProgressIndicator(),
                )
              else ...[
                const SizedBox(height: 10),
                Text(l10n.currentDebt(formatCurrency(_currentDebt)),
                    style: const TextStyle(
                        fontSize: 16,
                        color: Colors.red,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                TextField(
                  controller: _amountController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.amountReceived(l10n.currency),
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (value) =>
                      setState(() {}), // Trigger rebuild to enable button
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.no),
        ),
        ElevatedButton(
          onPressed: (_selectedCustomer != null &&
                  !_isProcessing &&
                  _amountController.text.isNotEmpty)
              ? _processPayment
              : null,
          child: _isProcessing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : Text(l10n.confirmAndPrint),
        ),
      ],
    );
  }
}
