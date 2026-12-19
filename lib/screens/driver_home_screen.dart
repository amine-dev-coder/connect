import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/app_drawer.dart';
import '../widgets/offline_banner.dart';
import 'category_screen.dart';
import 'debtors_list_screen.dart';
import 'driver_purchase_screen.dart';
import 'pre_order_list_screen.dart';
import '../models/profile.dart';
import '../services/profile_service.dart';
import '../services/order_service.dart';
import '../services/cash_register_service.dart';
import 'package:provider/provider.dart';
import '../providers/locale_provider.dart';
import '../widgets/pay_debt_dialog.dart';
import '../widgets/pay_supplier_dialog.dart';
import '../services/notification_service.dart';

class DriverHomeScreen extends StatefulWidget {
  const DriverHomeScreen({super.key});

  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen> {
  Profile? _profile;
  final _profileService = ProfileService();
  final _orderService = OrderService();
  int _pendingOrdersCount = 0;
  final Set<String> _knownPendingOrderIds = {};
  bool _initialOrdersStreamHandled = false;
  final _cashService = CashRegisterService();
  StreamSubscription? _ordersSubscription;
  StreamSubscription? _notificationSubscription;

  @override
  void initState() {
    super.initState();
    _fetchProfile();
    _fetchPendingCount();
    _ensureRegisterExists();
    _initRealtimeSubscription();
    _initNotificationListener();
  }

  @override
  void dispose() {
    _ordersSubscription?.cancel();
    _notificationSubscription?.cancel();
    super.dispose();
  }

  void _initRealtimeSubscription() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _ordersSubscription = _orderService.getSellerOrdersStream(user.id).listen((
      rows,
    ) {
      final relevantPendingIds = rows
          .where((r) {
            final status = r['status']?.toString();
            final drv = r['driver_id']?.toString();
            return status == 'pending' && (drv == null || drv == user.id);
          })
          .map((r) => r['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();

      final newIds = _initialOrdersStreamHandled
          ? relevantPendingIds.difference(_knownPendingOrderIds)
          : const <String>{};

      _knownPendingOrderIds
        ..clear()
        ..addAll(relevantPendingIds);
      _initialOrdersStreamHandled = true;

      _fetchPendingCount();

      if (newIds.isNotEmpty && mounted) {
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFFD97706),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 5),
            content: Text(
              l10n.pendingOrdersMessage(relevantPendingIds.length),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            action: SnackBarAction(
              label: 'Dashboard',
              textColor: Colors.white,
              onPressed: () async {
                if (mounted &&
                    ModalRoute.of(context)?.settings.name !=
                        '/driver_dashboard') {
                  await Navigator.pushNamed(context, '/driver_dashboard');
                  _fetchPendingCount();
                }
              },
            ),
          ),
        );
      }
    });
  }

  void _initNotificationListener() {
    _notificationSubscription = NotificationService.onTap.listen((_) async {
      debugPrint('DriverHomeScreen: Notification tap detected');
      _fetchPendingCount();
      // Navigate to dashboard to show the new order immediately
      if (mounted && ModalRoute.of(context)?.settings.name != '/driver_dashboard') {
        await Navigator.pushNamed(context, '/driver_dashboard');
        _fetchPendingCount();
      }
    });
  }

  Future<void> _ensureRegisterExists() async {
    try {
      var data = await _cashService.getActiveRegister();
      if (data == null || (data.isClosed && !data.wasClosedToday)) {
        await _cashService.createNewRegister();
      }
    } catch (e) {
      debugPrint('Error ensuring register exists: $e');
    }
  }

  Future<void> _fetchPendingCount() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final count = await _orderService.getPendingOrdersCountForDriver(user.id);
      if (mounted) setState(() => _pendingOrdersCount = count);
    } catch (e) {
      debugPrint('Error fetching pending orders: $e');
    }
  }

  Future<void> _fetchProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final profile = await _profileService.getProfile(user.id);
      if (mounted) setState(() => _profile = profile);
    } catch (e) {
      debugPrint('Error fetching profile: $e');
    }
  }

  void _showPayDebtDialog() {
    showDialog(context: context, builder: (context) => const PayDebtDialog());
  }

  void _showLanguageDialog() {
    final localeProvider = Provider.of<LocaleProvider>(context, listen: false);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change Language / Changer la langue / تغيير اللغة'),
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
              title: const Text('Français'),
              onTap: () {
                localeProvider.setLocale(const Locale('fr'));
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
          ],
        ),
      ),
    );
  }

  void _showProfileBottomSheet() {
    if (_profile == null) return;
    final l10n = AppLocalizations.of(context)!;
    showModalBottomSheet(
      context: context,
      builder: (context) => Container(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.personalInformation,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            Text('${l10n.fullName}: ${_profile!.name}'),
            Text('${l10n.email}: ${_profile!.email}'),
            Text('${l10n.phone}: ${_profile!.phone ?? 'N/A'}'),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.close),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: const BrandedAppBar(showDrawer: true),
      drawer: AppDrawer(
        role: 'driver',
        onPersonalInfoTap: _showProfileBottomSheet,
        onLanguageTap: _showLanguageDialog,
      ),
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: false,
            onReconnect: () {
              _fetchProfile();
              _fetchPendingCount();
            },
          ),
          if (_pendingOrdersCount > 0)
            GestureDetector(
              onTap: () async {
                await Navigator.pushNamed(context, '/driver_dashboard');
                _fetchPendingCount();
              },
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 16,
                ),
                color: Colors.orange.shade100,
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      color: Colors.orange,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.pendingOrdersMessage(_pendingOrdersCount),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.arrow_forward_ios,
                      color: Colors.orange,
                      size: 14,
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _buildBigButton(
                      icon: Icons.point_of_sale,
                      label: l10n.newDirectSale,
                      color: Colors.teal,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                const CategoryScreen(isDriverSale: true),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildBigButton(
                      icon: Icons.receipt_long,
                      label: 'Devis & Commandes',
                      color: Colors.blue.shade700,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const PreOrderListScreen(),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildBigButton(
                      icon: Icons.attach_money,
                      label: l10n.payDebtOnly,
                      color: Colors.indigo,
                      onTap: _showPayDebtDialog,
                    ),
                    const SizedBox(height: 20),
                    _buildBigButton(
                      icon: Icons.add_shopping_cart,
                      label: l10n.newPurchase,
                      color: Colors.purple,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const DriverPurchaseScreen(),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildBigButton(
                      icon: Icons.payments_outlined,
                      label: l10n.paySupplier,
                      color: Colors.red.shade700,
                      onTap: _showPaySupplierDialog,
                    ),
                    const SizedBox(height: 20),
                    _buildBigButton(
                      icon: Icons.people_alt_outlined,
                      label: l10n.debtorsList,
                      color: Colors.orange.shade800,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const DebtorsListScreen(),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showPaySupplierDialog() {
    showDialog(
      context: context,
      builder: (context) => const PaySupplierDialog(),
    );
  }

  Widget _buildBigButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 32),
        label: Text(
          label,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 20),
          backgroundColor: color,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          elevation: 4,
        ),
      ),
    );
  }
}
