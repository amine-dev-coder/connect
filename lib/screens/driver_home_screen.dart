import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/app_drawer.dart';
import '../widgets/offline_banner.dart';
import 'category_screen.dart';
import 'customer_debts/customer_debts_list_screen.dart';
import 'driver_purchase_screen.dart';
import 'pre_order_list_screen.dart';
import '../models/profile.dart';
import '../services/profile_service.dart';
import '../services/order_service.dart';
import '../services/cash_register_service.dart';
import '../services/debt_service.dart';
import 'package:provider/provider.dart';
import '../providers/locale_provider.dart';
import '../widgets/record_payment_dialog.dart';
import '../services/notification_service.dart';
import '../services/driver_permission_service.dart';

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
  final _cashService = CashRegisterService();
  RealtimeChannel? _ordersChannel;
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
    _ordersChannel?.unsubscribe();
    _notificationSubscription?.cancel();
    super.dispose();
  }

  void _initRealtimeSubscription() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _ordersChannel?.unsubscribe();
    _ordersChannel = _orderService.subscribeToSellerOrders(
      user.id,
      onRelevantEvent: (isNewPending) {
        _fetchPendingCount();
        if (isNewPending && mounted) {
          final l10n = AppLocalizations.of(context)!;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: const Color(0xFFD97706),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 5),
              content: Text(
                l10n.pendingOrdersMessage(_pendingOrdersCount + 1),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              action: SnackBarAction(
                label: 'Tableau de bord',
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
      },
    );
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

  void _showPayDebtDialog() => _showPartyPaymentPicker('customer');

  Future<void> _showPartyPaymentPicker(String partyType) async {
    final selected = await showModalBottomSheet<DebtPartyItem>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _PartyDebtPickerSheet(partyType: partyType),
    );
    if (selected == null || !mounted) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => RecordPaymentDialog(
        partyId: selected.id,
        partyName: selected.name,
        partyPhone: selected.phone,
        partyType: partyType,
        totalDebt: selected.totalDebt,
      ),
    );
  }

  void _showLanguageDialog() {
    final localeProvider = Provider.of<LocaleProvider>(context, listen: false);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choisir la langue'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Anglais'),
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
              title: const Text('Arabe'),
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
      body: ValueListenableBuilder<int>(
        valueListenable: DriverPermissionService().revision,
        builder: (context, _, __) {
          final perms = DriverPermissionService();
          final canOrders = perms.hasPermission(DriverPermissionKeys.ordersManage);
          final canPos = perms.hasPermission(DriverPermissionKeys.salesPos);
          final canPreOrders =
              perms.hasPermission(DriverPermissionKeys.salesDevis) ||
              perms.hasPermission(DriverPermissionKeys.purchasesBonCommande);
          final canCollect =
              perms.hasPermission(DriverPermissionKeys.debtsCollectCustomer);
          final canPurchase =
              perms.hasPermission(DriverPermissionKeys.purchasesCreate);
          final canPaySupplier =
              perms.hasPermission(DriverPermissionKeys.debtsPaySupplier);
          final canDirectory =
              canCollect ||
              canPaySupplier ||
              perms.hasPermission(DriverPermissionKeys.customersManage) ||
              perms.hasPermission(DriverPermissionKeys.suppliersManage);

          final menuButtons = <Widget>[
            if (canPos)
              _buildBigButton(
                icon: Icons.point_of_sale,
                label: l10n.newDirectSale,
                color: Colors.teal,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CategoryScreen(isDriverSale: true),
                    ),
                  );
                },
              ),
            if (canPreOrders)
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
            if (canCollect)
              _buildBigButton(
                icon: Icons.attach_money,
                label: l10n.payDebtOnly,
                color: Colors.indigo,
                onTap: _showPayDebtDialog,
              ),
            if (canPurchase)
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
            if (canPaySupplier)
              _buildBigButton(
                icon: Icons.payments_outlined,
                label: l10n.paySupplier,
                color: Colors.red.shade700,
                onTap: _showPaySupplierDialog,
              ),
            if (canDirectory)
              _buildBigButton(
                icon: Icons.people_alt_outlined,
                label: l10n.debtorsList,
                color: Colors.orange.shade800,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CustomerDebtsListScreen(),
                    ),
                  );
                },
              ),
          ];

          return Column(
            children: [
              OfflineBanner(
                isAdmin: false,
                onReconnect: () {
                  _fetchProfile();
                  _fetchPendingCount();
                  perms.refreshPermissions();
                },
              ),
              if (canOrders && _pendingOrdersCount > 0)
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
                    child: menuButtons.isEmpty
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_outline_rounded,
                                size: 48,
                                color: Colors.grey.shade500,
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'Aucun module opérationnel activé pour votre compte.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (int i = 0; i < menuButtons.length; i++) ...[
                                if (i > 0) const SizedBox(height: 20),
                                menuButtons[i],
                              ],
                            ],
                          ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showPaySupplierDialog() => _showPartyPaymentPicker('supplier');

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

class _PartyDebtPickerSheet extends StatefulWidget {
  final String partyType;

  const _PartyDebtPickerSheet({required this.partyType});

  @override
  State<_PartyDebtPickerSheet> createState() => _PartyDebtPickerSheetState();
}

class _PartyDebtPickerSheetState extends State<_PartyDebtPickerSheet> {
  final _debtService = DebtService();
  final _searchController = TextEditingController();
  Timer? _debounce;
  bool _isLoading = true;
  String? _error;
  List<DebtPartyItem> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load([String? search]) async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final res = await _debtService.getDebtsWorkspace(
        partyType: widget.partyType,
        filterMode: 'all',
        search: search,
        sortBy: 'debt_desc',
        page: 1,
        pageSize: 30,
      );
      if (mounted) {
        setState(() {
          _items = res.items;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCustomer = widget.partyType == 'customer';
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.65,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isCustomer
                    ? 'Sélectionner un client'
                    : 'Sélectionner un fournisseur',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: 'Rechercher par nom ou téléphone...',
                  prefixIcon: const Icon(Icons.search),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onChanged: (val) {
                  _debounce?.cancel();
                  _debounce = Timer(
                    const Duration(milliseconds: 350),
                    () => _load(val),
                  );
                },
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? Center(
                        child: Text(
                          _error!,
                          style: const TextStyle(color: Colors.red),
                          textAlign: TextAlign.center,
                        ),
                      )
                    : _items.isEmpty
                    ? const Center(child: Text('Aucun résultat trouvé.'))
                    : ListView.separated(
                        itemCount: _items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx, idx) {
                          final item = _items[idx];
                          return ListTile(
                            title: Text(
                              item.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: item.phone != null
                                ? Text(item.phone!)
                                : null,
                            trailing: Text(
                              '${item.totalDebt.toStringAsFixed(2)} DA',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: item.totalDebt > 0
                                    ? (isCustomer
                                          ? Colors.red.shade700
                                          : Colors.orange.shade800)
                                    : Colors.green.shade700,
                              ),
                            ),
                            onTap: () => Navigator.pop(ctx, item),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
