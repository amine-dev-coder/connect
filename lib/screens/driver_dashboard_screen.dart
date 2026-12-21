import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../models/profile.dart';
import '../providers/locale_provider.dart';
import '../services/cash_register_service.dart';
import '../services/connectivity_service.dart';
import '../services/driver_permission_service.dart';
import '../services/kpi_target_service.dart';
import '../services/order_service.dart';
import '../services/profile_service.dart' as profile_service_full;
import '../services/receipt_service.dart';
import '../services/sync_service.dart';
import '../services/transaction_service.dart';
import '../utils/formatters.dart';
import '../utils/ui_helper.dart';
import '../widgets/app_drawer.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../widgets/payment_confirmation_dialog.dart';
import 'cash_register_screen.dart';
import 'customer_debts/customer_debt_detail_screen.dart';
import 'driver_archive_screen.dart';
import 'driver_targets_screen.dart';
import 'order_modification_screen.dart';
import 'stock_screen.dart';
import 'today_sales_screen.dart';

enum _OrderFilterMode { all, unassigned, mine }

class DriverDashboardScreen extends StatefulWidget {
  const DriverDashboardScreen({super.key});

  @override
  State<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends State<DriverDashboardScreen>
    with SingleTickerProviderStateMixin {
  static const _slateBg = Color(0xFFF1F5F9);
  static const _slateBorder = Color(0xFFE2E8F0);
  static const _slate900 = Color(0xFF0F172A);
  static const _slate800 = Color(0xFF1E293B);
  static const _slate600 = Color(0xFF475569);
  static const _slate500 = Color(0xFF64748B);
  static const _indigo600 = Color(0xFF4F46E5);
  static const _blue600 = Color(0xFF2563EB);
  static const _emerald600 = Color(0xFF059669);
  static const _amber600 = Color(0xFFD97706);

  final _profileService = profile_service_full.ProfileService();
  final _cashRegisterService = CashRegisterService();
  final _kpiTargetService = KpiTargetService();
  final _orderService = OrderService();
  final _transactionService = TransactionService();

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _ordersSectionKey = GlobalKey();
  late final AnimationController _pulseController;

  bool _isLoading = true;
  bool _isFirstLoad = true;
  int _retryCount = 0;

  Profile? _profile;
  double _todayNetRevenue = 0.0;
  double _todayCollections = 0.0;
  int _todaySalesCount = 0;

  double _currentCashBalance = 0.0;
  bool _isRegisterClosed = false;
  bool _registerExists = true;

  DriverKpiProgress? _kpiProgress;
  List<Map<String, dynamic>> _inProgressOrders = [];
  List<Map<String, dynamic>> _todayReminders = [];
  final Map<String, Map<String, dynamic>> _customerCache = {};

  _OrderFilterMode _orderFilter = _OrderFilterMode.all;
  final Set<String> _knownOrderIds = {};
  bool _initialOrdersTracked = false;
  bool _hasNewOrderAlert = false;

  RealtimeChannel? _ordersChannel;
  RealtimeChannel? _kpiRealtimeChannel;
  StreamSubscription? _kpiSyncSub;
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    _loadWorkspace();
    _fetchProfile();
    _setupRealtimeListener();
    _setupKpiListeners();
    DriverPermissionService().revision.addListener(_onPermissionsChanged);
  }

  void _onPermissionsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    DriverPermissionService().revision.removeListener(_onPermissionsChanged);
    _pulseController.dispose();
    _scrollController.dispose();
    _ordersChannel?.unsubscribe();
    _kpiRealtimeChannel?.unsubscribe();
    _kpiSyncSub?.cancel();
    _debounceTimer?.cancel();
    super.dispose();
  }

  void _syncPulseAnimation(int pendingCount) {
    if (pendingCount > 0) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      if (_pulseController.isAnimating) {
        _pulseController.stop();
        _pulseController.value = 0.0;
      }
    }
  }

  void _scrollToOrders() {
    if (_hasNewOrderAlert) {
      setState(() => _hasNewOrderAlert = false);
    }
    final targetCtx = _ordersSectionKey.currentContext;
    if (targetCtx != null) {
      Scrollable.ensureVisible(
        targetCtx,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _setupKpiListeners() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      _kpiRealtimeChannel = _kpiTargetService.subscribeToDriverTargets(
        user.id,
        () => _debouncedWorkspaceReload(),
      );
    }
    _kpiSyncSub = SyncService().syncStream.listen((_) {
      _debouncedWorkspaceReload();
    });
  }

  void _setupRealtimeListener() {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    _ordersChannel?.unsubscribe();
    _ordersChannel = _orderService.subscribeToSellerOrders(
      user.id,
      onRelevantEvent: (isNewPending) {
        if (isNewPending && mounted && !_hasNewOrderAlert) {
          setState(() => _hasNewOrderAlert = true);
        }
        _debouncedWorkspaceReload();
      },
    );
  }

  void _debouncedWorkspaceReload() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _loadWorkspace();
    });
  }

  Future<void> _fetchProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final profile = await _profileService.getProfile(user.id);
      if (mounted) setState(() => _profile = profile);
    } catch (e) {
      debugPrint('Error fetching driver profile: $e');
    }
  }

  Future<void> _loadWorkspace({bool userTriggered = false}) async {
    if (userTriggered) {
      _retryCount = 0;
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isFirstLoad = false;
        });
      }
      return;
    }

    try {
      final isOnline = await ConnectivityService().isConnected();
      if (!isOnline) {
        await _loadFallbackData(user.id);
        _retryCount = 0;
        return;
      }

      final workspace = await _kpiTargetService.getDashboardWorkspace();
      if (workspace != null) {
        await _applyWorkspace(workspace, user.id);
        _retryCount = 0;
        return;
      }

      await _loadFallbackData(user.id);
      _retryCount = 0;
    } catch (e) {
      debugPrint('Error loading Seller Dashboard workspace: $e');
      if (_retryCount < 1) {
        _retryCount++;
        await Future.delayed(const Duration(seconds: 2));
        if (mounted) await _loadWorkspace();
      } else {
        await _loadFallbackData(user.id);
      }
    }
  }

  Future<void> _applyWorkspace(
    Map<String, dynamic> ws,
    String userId,
  ) async {
    final stats = ws['stats'] is Map
        ? Map<String, dynamic>.from(ws['stats'] as Map)
        : const <String, dynamic>{};

    final rawKpi = ws['kpi_progress'] is Map
        ? Map<String, dynamic>.from(ws['kpi_progress'] as Map)
        : null;
    final kpi = rawKpi != null
        ? await _kpiTargetService.parseProgressWithPending(
            rawKpi,
            driverId: userId,
          )
        : null;

    final rawReg = ws['cash_register'] is Map
        ? Map<String, dynamic>.from(ws['cash_register'] as Map)
        : null;

    double cashBal = 0.0;
    bool regClosed = false;
    bool regExists = true;
    if (rawReg != null) {
      regClosed = rawReg['is_closed'] == true;
      cashBal = regClosed
          ? 0.0
          : ((rawReg['current_balance'] as num?)?.toDouble() ?? 0.0);
    } else {
      final summary = await _cashRegisterService.getCurrentCashSummary();
      cashBal = summary.balance;
      regClosed = summary.isClosed;
      regExists = summary.exists;
    }

    final rawOrders = (ws['assigned_orders'] as List?) ?? const [];
    final orders = <Map<String, dynamic>>[];
    final incomingPendingIds = <String>{};
    for (final o in rawOrders) {
      if (o is! Map) continue;
      final map = Map<String, dynamic>.from(o);
      final cid = map['customer_id']?.toString();
      if (cid != null) {
        _customerCache[cid] = {
          'name': map['customer_name'] ?? map['customer']?['name'] ?? 'Client',
          'phone': map['customer_phone'] ?? map['customer']?['phone'] ?? '',
          'address':
              map['customer_address'] ?? map['customer']?['address'] ?? '',
          'total_debt':
              (map['customer_debt'] as num?)?.toDouble() ??
              (map['customer']?['total_debt'] as num?)?.toDouble() ??
              0.0,
        };
      }
      if (map['status']?.toString() == 'pending') {
        final oid = map['id']?.toString();
        if (oid != null && oid.isNotEmpty) incomingPendingIds.add(oid);
      }
      orders.add(map);
    }

    final bool arrivedNew = _initialOrdersTracked &&
        incomingPendingIds.difference(_knownOrderIds).isNotEmpty;
    _knownOrderIds
      ..clear()
      ..addAll(incomingPendingIds);
    _initialOrdersTracked = true;

    final rawReminders = (ws['today_reminders'] as List?) ?? const [];
    final reminders = rawReminders
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    for (final r in reminders) {
      final cid = r['customer_id']?.toString();
      if (cid != null && !_customerCache.containsKey(cid)) {
        _customerCache[cid] = {
          'name': r['customer_name'] ?? 'Client',
          'phone': r['customer_phone'] ?? '',
          'address': '',
          'total_debt': (r['customer_debt'] as num?)?.toDouble() ?? 0.0,
        };
      }
    }

    final revFromRpc = (stats['today_net_revenue'] as num?)?.toDouble() ??
        ((stats['today_sales_amount'] as num?)?.toDouble() ?? 0.0) -
            ((stats['today_returns_amount'] as num?)?.toDouble() ?? 0.0);
    final colFromRpc = (stats['today_collected'] as num?)?.toDouble() ?? 0.0;
    final salesCount = (stats['today_sales_count'] as num?)?.toInt() ?? 0;

    final pendingRev = kpi?.revenue.todayActual;
    final pendingCol = kpi?.collections.todayActual;

    if (!mounted) return;
    _syncPulseAnimation(orders.length);
    setState(() {
      _todayNetRevenue = pendingRev ?? revFromRpc;
      _todayCollections = pendingCol ?? colFromRpc;
      _todaySalesCount = salesCount;
      _currentCashBalance = cashBal;
      _isRegisterClosed = regClosed;
      _registerExists = regExists;
      _kpiProgress = kpi;
      _inProgressOrders = orders;
      _todayReminders = reminders;
      if (arrivedNew) _hasNewOrderAlert = true;
      _isLoading = false;
      _isFirstLoad = false;
    });
  }

  Future<void> _loadFallbackData(String userId) async {
    try {
      final rev = await _transactionService.getTodayTotalRevenue(userId);
      final kpi = await _kpiTargetService.getDriverProgress(driverId: userId);
      final orders = await _orderService.getInProgressOrdersOffline(userId);

      double cashBalance = 0.0;
      bool isClosed = false;
      bool regExists = false;
      try {
        final cashSummary = await _cashRegisterService.getCurrentCashSummary();
        cashBalance = cashSummary.balance;
        isClosed = cashSummary.isClosed;
        regExists = cashSummary.exists;
      } catch (_) {
        final cachedWs = await _kpiTargetService.getCachedDashboardWorkspace(userId);
        final cachedReg = cachedWs?['cash_register'];
        if (cachedReg is Map) {
          cashBalance = (cachedReg['balance'] as num?)?.toDouble() ?? 0.0;
          isClosed = cachedReg['is_closed'] == true;
          regExists = cachedReg['exists'] == true;
        }
        cashBalance += kpi?.pendingCollections ?? 0.0;
      }

      for (final order in orders) {
        final cid = order['customer_id']?.toString();
        if (cid != null && !_customerCache.containsKey(cid)) {
          final p = await _profileService.getProfileOffline(cid);
          if (p != null) {
            _customerCache[cid] = {
              'name': p.name,
              'phone': p.phone ?? '',
              'address': p.address ?? '',
              'total_debt': p.totalDebt,
            };
          }
        }
      }

      if (!mounted) return;
      _syncPulseAnimation(orders.length);
      setState(() {
        _todayNetRevenue = rev;
        _todayCollections = kpi?.collections.todayActual ?? 0.0;
        _currentCashBalance = cashBalance;
        _isRegisterClosed = isClosed;
        _registerExists = regExists;
        _kpiProgress = kpi;
        _inProgressOrders = orders;
        _isLoading = false;
        _isFirstLoad = false;
      });
    } catch (e) {
      debugPrint('Fallback dashboard load warning: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isFirstLoad = false;
        });
      }
    }
  }

  List<Map<String, dynamic>> get _filteredOrders {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    switch (_orderFilter) {
      case _OrderFilterMode.unassigned:
        return _inProgressOrders.where((o) => o['driver_id'] == null).toList();
      case _OrderFilterMode.mine:
        return _inProgressOrders
            .where((o) => userId != null && o['driver_id']?.toString() == userId)
            .toList();
      case _OrderFilterMode.all:
        return _inProgressOrders;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    if (_isLoading && _isFirstLoad) {
      return const Scaffold(
        backgroundColor: _slateBg,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      backgroundColor: _slateBg,
      appBar: BrandedAppBar(
        showDrawer: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _loadWorkspace(userTriggered: true),
            tooltip: l10n.refreshData,
          ),
        ],
      ),
      drawer: AppDrawer(
        role: 'driver',
        onPersonalInfoTap: () => _showProfileBottomSheet(l10n),
        onLanguageTap: _showLanguageDialog,
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadWorkspace(userTriggered: true),
        child: ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            OfflineBanner(
              isAdmin: false,
              onReconnect: () {
                _fetchProfile();
                _loadWorkspace();
              },
            ),
            const SizedBox(height: 8),
            _buildIdentityBanner(l10n),
            if (_hasNewOrderAlert &&
                DriverPermissionService().hasPermission(
                  DriverPermissionKeys.ordersManage,
                )) ...[
              const SizedBox(height: 10),
              _buildNewOrderAlertBanner(l10n),
            ],
            const SizedBox(height: 14),
            _buildKpiMatrix(l10n),
            if (_kpiProgress != null &&
                (_kpiProgress!.hasActiveMonthTarget ||
                    _kpiProgress!.revenue.monthActual > 0)) ...[
              const SizedBox(height: 14),
              _buildTargetsProgressCard(l10n, _kpiProgress!),
            ],
            const SizedBox(height: 12),
            _buildQuickActionsRow(l10n),
            if (_todayReminders.isNotEmpty) ...[
              const SizedBox(height: 18),
              _buildRemindersSection(l10n),
            ],
            if (DriverPermissionService().hasPermission(
              DriverPermissionKeys.ordersManage,
            )) ...[
              const SizedBox(height: 20),
              _buildAssignedOrdersHeader(l10n),
              const SizedBox(height: 10),
              _buildOrderFilterChips(l10n),
              const SizedBox(height: 12),
              _buildOrdersList(l10n),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildIdentityBanner(AppLocalizations l10n) {
    final now = DateTime.now();
    final dateLabel =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final displayName = _profile?.name.isNotEmpty == true ? _profile!.name : 'Vendeur';
    final initials = displayName.trim().isNotEmpty
        ? displayName.trim().substring(0, 1).toUpperCase()
        : 'V';
    final bool isClosed = _isRegisterClosed || !_registerExists;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_slate900, _slate800],
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: _slate900.withValues(alpha: 0.16),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [_indigo600, _blue600],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            alignment: Alignment.center,
            child: Text(
              initials,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.driverDashboard,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$displayName • $dateLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF94A3B8),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isClosed
                  ? const Color(0xFFEF4444).withValues(alpha: 0.18)
                  : const Color(0xFF10B981).withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isClosed
                    ? const Color(0xFFF87171).withValues(alpha: 0.45)
                    : const Color(0xFF34D399).withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: isClosed
                        ? const Color(0xFFF87171)
                        : const Color(0xFF34D399),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  isClosed ? l10n.closedShiftLabel : l10n.activeShiftLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isClosed
                        ? const Color(0xFFFCA5A5)
                        : const Color(0xFF6EE7B7),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNewOrderAlertBanner(AppLocalizations l10n) {
    return Material(
      color: const Color(0xFFFFFBEB),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: _scrollToOrders,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFF59E0B)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.notifications_active_rounded,
                color: _amber600,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.pendingOrdersMessage(_inProgressOrders.length),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF92400E),
                  ),
                ),
              ),
              const Icon(
                Icons.arrow_downward_rounded,
                size: 16,
                color: _amber600,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKpiMatrix(AppLocalizations l10n) {
    final bool isClosed = _isRegisterClosed || !_registerExists;
    final int pendingTotal = _inProgressOrders.length;

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildAccentKpiCard(
                  icon: Icons.trending_up_rounded,
                  label: l10n.todaysCash,
                  value: formatCurrency(_todayNetRevenue),
                  subtitle:
                      '$_todaySalesCount ${_todaySalesCount == 1 ? 'vente' : 'ventes'}',
                  accentColor: _indigo600,
                  softTint: const Color(0xFFEEF2FF),
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const TodaySalesScreen(),
                      ),
                    );
                    _loadWorkspace();
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildAccentKpiCard(
                  icon: Icons.payments_outlined,
                  label: l10n.todaysCollections,
                  value: formatCurrency(_todayCollections),
                  subtitle: l10n.todayProgress,
                  accentColor: _emerald600,
                  softTint: const Color(0xFFECFDF5),
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CashRegisterScreen(),
                      ),
                    );
                    _loadWorkspace();
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildAccentKpiCard(
                  icon: Icons.account_balance_wallet_outlined,
                  label: l10n.cashRegister,
                  value: DriverPermissionService().canViewCashBalance
                      ? formatCurrency(_currentCashBalance)
                      : '•••••• DA',
                  accentColor: _blue600,
                  softTint: const Color(0xFFEFF6FF),
                  badgeText: isClosed
                      ? l10n.registerClosedLabel
                      : l10n.registerOpenLabel,
                  badgeBg: isClosed
                      ? const Color(0xFFFEF2F2)
                      : const Color(0xFFDCFCE7),
                  badgeFg: isClosed
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF15803D),
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CashRegisterScreen(),
                      ),
                    );
                    _loadWorkspace();
                  },
                ),
              ),
              if (DriverPermissionService().hasPermission(
                DriverPermissionKeys.ordersManage,
              )) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: AnimatedBuilder(
                    animation: _pulseController,
                    builder: (context, child) {
                      final pulseAlpha = pendingTotal > 0
                          ? (0.06 + (_pulseController.value * 0.14))
                          : 0.0;
                      return Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: pendingTotal > 0
                              ? [
                                  BoxShadow(
                                    color: _amber600.withValues(alpha: pulseAlpha),
                                    blurRadius: 12,
                                    spreadRadius: 1,
                                  ),
                                ]
                              : null,
                        ),
                        child: child,
                      );
                    },
                    child: _buildAccentKpiCard(
                      icon: Icons.local_shipping_outlined,
                      label: l10n.toDeliver,
                      value: '$pendingTotal',
                      subtitle: l10n.tapToViewOrders,
                      accentColor: _amber600,
                      softTint: const Color(0xFFFFFBEB),
                      badgeText: pendingTotal > 0 ? 'LIVE' : null,
                      badgeBg: const Color(0xFFFEF3C7),
                      badgeFg: const Color(0xFFB45309),
                      onTap: _scrollToOrders,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAccentKpiCard({
    required IconData icon,
    required String label,
    required String value,
    String? subtitle,
    required Color accentColor,
    required Color softTint,
    String? badgeText,
    Color? badgeBg,
    Color? badgeFg,
    VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _slateBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4.5, color: accentColor),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: softTint,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Icon(icon, color: accentColor, size: 17),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _slate600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          value,
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: accentColor == _blue600
                                ? _slate900
                                : accentColor,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (badgeText != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg ?? softTint,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            badgeText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: badgeFg ?? accentColor,
                            ),
                          ),
                        )
                      else
                        Text(
                          subtitle ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: _slate500,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTargetsProgressCard(
    AppLocalizations l10n,
    DriverKpiProgress prog,
  ) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const DriverTargetsScreen()),
          );
          _loadWorkspace();
        },
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _slateBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEEF2FF),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      Icons.track_changes,
                      color: _indigo600,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.targetsAndProgress,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: _slate900,
                          ),
                        ),
                        Text(
                          l10n.daysRemainingCount(prog.daysRemaining),
                          style: const TextStyle(
                            fontSize: 12,
                            color: _slate500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (prog.hasPendingSync)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        l10n.pendingSyncLabel,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF92400E),
                        ),
                      ),
                    ),
                  const Icon(Icons.chevron_right_rounded, color: _slate500),
                ],
              ),
              if (prog.activeException != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF5F3FF),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFDDD6FE)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.bolt,
                        size: 16,
                        color: Color(0xFF6D28D9),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${l10n.activeChallenge}: ${formatCurrency(prog.activeException!.actualValue)} / ${formatCurrency(prog.activeException!.targetValue)}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF5B21B6),
                          ),
                        ),
                      ),
                      Text(
                        prog.activeException!.actualValue >=
                                prog.activeException!.targetValue
                            ? l10n.goalAchievedLabel
                            : '${prog.activeException!.percent.toStringAsFixed(1)}%',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF6D28D9),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (prog.revenue.hasMonthTarget || prog.revenue.monthActual > 0) ...[
                const SizedBox(height: 14),
                _buildTargetMetricMiniRow(
                  label: l10n.monthlyRevenueTarget,
                  metric: prog.revenue,
                  daysRemaining: prog.daysRemaining,
                  color: _indigo600,
                  l10n: l10n,
                ),
              ],
              if (prog.collections.hasMonthTarget) ...[
                const SizedBox(height: 12),
                _buildTargetMetricMiniRow(
                  label: l10n.monthlyCollectionsTarget,
                  metric: prog.collections,
                  daysRemaining: prog.daysRemaining,
                  color: _emerald600,
                  l10n: l10n,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTargetMetricMiniRow({
    required String label,
    required DriverMetricProgress metric,
    required int daysRemaining,
    required Color color,
    required AppLocalizations l10n,
  }) {
    final bool hasTarget = metric.hasMonthTarget;
    final bool isAchieved = hasTarget && metric.monthActual >= metric.monthTarget;
    final double surplus = isAchieved ? (metric.monthActual - metric.monthTarget) : 0.0;
    final double pace = metric.requiredDailyPace(daysRemaining);

    final String rightBadgeText;
    if (!hasTarget) {
      rightBadgeText = formatCurrency(metric.monthActual);
    } else if (isAchieved) {
      final pctLabel = metric.monthPercent >= 200
          ? '100%+'
          : '${metric.monthPercent.toStringAsFixed(1)}%';
      rightBadgeText = '${l10n.goalAchievedLabel} ($pctLabel)';
    } else {
      rightBadgeText = '${metric.monthPercent.toStringAsFixed(1)}%';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _slate900,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: isAchieved
                    ? const Color(0xFFDCFCE7)
                    : color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                rightBadgeText,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: isAchieved ? const Color(0xFF15803D) : color,
                ),
              ),
            ),
          ],
        ),
        if (hasTarget) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: metric.monthProgressClamped,
              minHeight: 7,
              backgroundColor: _slateBorder,
              valueColor: AlwaysStoppedAnimation<Color>(
                isAchieved ? _emerald600 : color,
              ),
            ),
          ),
        ],
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                hasTarget
                    ? '${formatCurrency(metric.monthActual)} / ${formatCurrency(metric.monthTarget)}'
                    : '${l10n.todayProgress}: ${formatCurrency(metric.todayActual)}',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: _slate600),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              isAchieved
                  ? '${l10n.surplusLabel}: +${formatCurrency(surplus)}'
                  : hasTarget
                      ? '${l10n.dailyPaceTarget}: ${formatCurrency(pace)}'
                      : '',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: isAchieved ? const Color(0xFF15803D) : color,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildQuickActionsRow(AppLocalizations l10n) {
    return Row(
      children: [
        Expanded(
          child: _buildActionChipButton(
            icon: Icons.history_rounded,
            label: l10n.viewDeliveryArchive,
            color: _indigo600,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const DriverArchiveScreen()),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _buildActionChipButton(
            icon: Icons.inventory_2_outlined,
            label: l10n.stockAndInventory,
            color: const Color(0xFF0F766E),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const StockScreen(isAdmin: false),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActionChipButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _slateBorder),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRemindersSection(AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.collectionRemindersToday,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: _slate900,
          ),
        ),
        const SizedBox(height: 10),
        ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _todayReminders.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (itemCtx, index) {
            final reminder = _todayReminders[index];
            final customerId = reminder['customer_id']?.toString();
            final cached = customerId != null ? _customerCache[customerId] : null;
            final customerName =
                reminder['customer_name']?.toString() ??
                cached?['name']?.toString() ??
                'Client';
            final amount = (reminder['amount'] as num?)?.toDouble() ?? 0.0;
            final dueDate = reminder['due_date'] != null
                ? DateTime.tryParse(reminder['due_date'].toString())
                : null;

            return Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () async {
                  if (customerId == null) return;
                  final profile = await _profileService.getProfileOffline(
                    customerId,
                  );
                  if (profile != null && itemCtx.mounted) {
                    await Navigator.push(
                      itemCtx,
                      MaterialPageRoute(
                        builder: (_) =>
                            CustomerDebtDetailScreen(customer: profile),
                      ),
                    );
                    _loadWorkspace();
                  }
                },
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: const BoxDecoration(
                          color: Color(0xFFFEF2F2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.notifications_active_outlined,
                          color: Color(0xFFDC2626),
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              customerName,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: _slate900,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              dueDate != null
                                  ? '${dueDate.day.toString().padLeft(2, '0')}/${dueDate.month.toString().padLeft(2, '0')}/${dueDate.year}'
                                  : '--',
                              style: const TextStyle(
                                fontSize: 12,
                                color: _slate500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formatCurrency(amount),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFB91C1C),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildAssignedOrdersHeader(AppLocalizations l10n) {
    return Container(
      key: _ordersSectionKey,
      child: Row(
        children: [
          Text(
            l10n.assignedOrders,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: _slate900,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
            decoration: BoxDecoration(
              color: _inProgressOrders.isEmpty
                  ? const Color(0xFFE2E8F0)
                  : const Color(0xFFFEF3C7),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _inProgressOrders.length.toString(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _inProgressOrders.isEmpty
                    ? _slate600
                    : const Color(0xFFB45309),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderFilterChips(AppLocalizations l10n) {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    final unassignedCount =
        _inProgressOrders.where((o) => o['driver_id'] == null).length;
    final mineCount = _inProgressOrders
        .where((o) => userId != null && o['driver_id']?.toString() == userId)
        .length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _buildFilterChip(
            label: '${l10n.allOrdersFilter} (${_inProgressOrders.length})',
            selected: _orderFilter == _OrderFilterMode.all,
            onSelected: () => setState(() => _orderFilter = _OrderFilterMode.all),
          ),
          const SizedBox(width: 8),
          _buildFilterChip(
            label: '${l10n.unassignedLabel} ($unassignedCount)',
            selected: _orderFilter == _OrderFilterMode.unassigned,
            accent: _amber600,
            onSelected: () =>
                setState(() => _orderFilter = _OrderFilterMode.unassigned),
          ),
          const SizedBox(width: 8),
          _buildFilterChip(
            label: '${l10n.mineOrdersFilter} ($mineCount)',
            selected: _orderFilter == _OrderFilterMode.mine,
            accent: _indigo600,
            onSelected: () =>
                setState(() => _orderFilter = _OrderFilterMode.mine),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip({
    required String label,
    required bool selected,
    Color accent = _slate900,
    required VoidCallback onSelected,
  }) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: selected ? Colors.white : _slate600,
      ),
      selectedColor: accent,
      backgroundColor: Colors.white,
      side: BorderSide(color: selected ? accent : _slateBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
    );
  }

  Widget _buildOrdersList(AppLocalizations l10n) {
    final orders = _filteredOrders;
    if (orders.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _slateBorder),
        ),
        child: Column(
          children: [
            Icon(
              Icons.inventory_outlined,
              size: 40,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 10),
            Text(
              l10n.noOrdersMsg,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: _slate500,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: orders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) => _buildOrderCard(orders[index], l10n),
    );
  }

  Widget _buildOrderCard(Map<String, dynamic> order, AppLocalizations l10n) {
    final status = order['status']?.toString() ?? 'pending';
    final cid = order['customer_id']?.toString();
    final cached = cid != null ? _customerCache[cid] : null;
    final customerName =
        order['customer_name']?.toString() ??
        cached?['name']?.toString() ??
        'Client';
    final customerPhone =
        order['customer_phone']?.toString() ??
        cached?['phone']?.toString() ??
        '';
    final customerAddress =
        order['customer_address']?.toString() ??
        cached?['address']?.toString() ??
        '---';
    final customerDebt =
        (order['customer_debt'] as num?)?.toDouble() ??
        (cached?['total_debt'] as num?)?.toDouble() ??
        0.0;
    final totalAmount = (order['total_amount'] as num?)?.toDouble() ?? 0.0;
    final createdAt = order['created_at']?.toString();
    final bool isUnassigned = order['driver_id'] == null;
    final docRef =
        order['doc_ref']?.toString() ??
        '#${order['id'].toString().substring(0, 5).toUpperCase()}';

    final Color badgeBg;
    final Color badgeFg;
    switch (status) {
      case 'confirmed':
        badgeBg = const Color(0xFFEEF2FF);
        badgeFg = _indigo600;
        break;
      case 'delivering':
        badgeBg = const Color(0xFFECFDF5);
        badgeFg = _emerald600;
        break;
      default:
        badgeBg = const Color(0xFFFFF7ED);
        badgeFg = _amber600;
    }

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => OrderModificationScreen(order: order),
            ),
          );
          _loadWorkspace();
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isUnassigned ? const Color(0xFFFCD34D) : _slateBorder,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              docRef,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: _slate900,
                              ),
                            ),
                            if (isUnassigned) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFEF3C7),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  l10n.unassignedLabel,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF92400E),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (createdAt != null)
                          Text(
                            DateTime.tryParse(createdAt)
                                    ?.toLocal()
                                    .toString()
                                    .substring(0, 16) ??
                                createdAt,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: _slate500,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      status.toUpperCase(),
                      style: TextStyle(
                        color: badgeFg,
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(height: 20, color: Color(0xFFF1F5F9)),
              UIHelper.buildInfoRow(
                Icons.person_outline,
                l10n.fullName,
                customerName,
              ),
              if (customerPhone.isNotEmpty)
                UIHelper.buildInfoRow(
                  Icons.phone_outlined,
                  l10n.phone,
                  customerPhone,
                ),
              UIHelper.buildInfoRow(
                Icons.location_on_outlined,
                l10n.address,
                customerAddress.isNotEmpty ? customerAddress : '---',
              ),
              if (customerDebt > 0) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFBEB),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFDE68A)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: _amber600,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.currentDebt(formatCurrency(customerDebt)),
                          style: const TextStyle(
                            color: Color(0xFF92400E),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              UIHelper.buildPriceRow(
                'TOTAL:',
                formatCurrency(totalAmount),
                isBold: true,
                color: _indigo600,
                fontSize: 17,
              ),
              if (status == 'pending') ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => _showAcceptOrderDialog(order),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _amber600,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      l10n.viewAndAccept,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
              ] else if (status == 'confirmed' || status == 'delivering') ...[
                const SizedBox(height: 12),
                if (status == 'confirmed') ...[
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _startOrderDelivery(order),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text(
                        'Démarrer livraison',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _indigo600,
                        backgroundColor: const Color(0xFFEEF2FF),
                        side: BorderSide(
                          color: _indigo600.withValues(alpha: 0.45),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  OrderModificationScreen(order: order),
                            ),
                          );
                          _loadWorkspace();
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _indigo600,
                          side: const BorderSide(color: _indigo600),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          l10n.modifyOrder,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        onPressed: () => _showDeliveryDialog(order),
                        icon: const Icon(Icons.local_shipping, size: 18),
                        label: Text(
                          l10n.confirmDelivery,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _emerald600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          elevation: 0,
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

  Future<void> _showAcceptOrderDialog(Map<String, dynamic> order) async {
    final l10n = AppLocalizations.of(context)!;
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      helpText: l10n.deliveryDate,
    );

    if (picked == null || !mounted) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(l10n.acceptOrderTitle),
        content: Text(
          '${l10n.confirmAcceptance} - ${picked.day}/${picked.month}/${picked.year}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text(l10n.no),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text(l10n.yes),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) throw Exception('User not authenticated');

      await _orderService.acceptOrder(
        orderId: order['id'].toString(),
        driverId: user.id,
        deliveryDate: picked,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Order accepted! Delivery: ${picked.day}/${picked.month}/${picked.year}',
            ),
            backgroundColor: _emerald600,
          ),
        );
        await _loadWorkspace(userTriggered: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Échec de l\'acceptation : $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _startOrderDelivery(Map<String, dynamic> order) async {
    setState(() => _isLoading = true);
    try {
      await _orderService.startDelivery(orderId: order['id'].toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Commande passée en cours de livraison.'),
            backgroundColor: _indigo600,
          ),
        );
        await _loadWorkspace(userTriggered: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Erreur : ${e.toString().replaceFirst('Exception: ', '')}',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _showDeliveryDialog(Map<String, dynamic> order) async {
    final cid = order['customer_id']?.toString();
    final cached = cid != null ? _customerCache[cid] : null;
    final customerName =
        order['customer_name']?.toString() ??
        cached?['name']?.toString() ??
        'Client';
    final customerPhone =
        order['customer_phone']?.toString() ??
        cached?['phone']?.toString() ??
        '';
    final customerAddress =
        order['customer_address']?.toString() ??
        cached?['address']?.toString() ??
        '';

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => PaymentConfirmationDialog(
        totalAmount: (order['total_amount'] as num).toDouble(),
        isDirectSale: false,
        initialCustomerId: cid,
        initialName: customerName,
      ),
    );

    if (result == null || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final paidAmount = (result['paid'] as num?)?.toDouble() ?? 0.0;
      final discountAmount = (result['discount'] as num?)?.toDouble() ?? 0.0;
      final totalAmount = (order['total_amount'] as num).toDouble();

      double debtBeforeDelivery = 0;
      if (cid != null) {
        try {
          debtBeforeDelivery = await _orderService.getDebt(cid);
        } catch (_) {}
      }

      final success = await _orderService.confirmDelivery(
        orderId: order['id'].toString(),
        paidAmount: paidAmount,
        totalAmount: totalAmount,
        discount: discountAmount,
        customerId: cid,
      );

      if (success && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Delivery confirmed! Generating receipt...'),
            backgroundColor: _emerald600,
          ),
        );

        try {
          final items = await _orderService.getOrderItems(
            order['id'].toString(),
          );
          final receiptFile = await ReceiptService.generateReceipt(
            orderId: order['id'].toString(),
            profile: {
              'name': customerName,
              'phone': customerPhone,
              'address': customerAddress,
            },
            items: items,
            totalAmount: totalAmount,
            paidAmount: paidAmount,
            discount: discountAmount,
            previousDebt: debtBeforeDelivery,
          );
          final rawOid = order['id']?.toString() ?? '';
          final shortOid = (rawOid.length > 8 ? rawOid.substring(0, 8) : rawOid)
              .toUpperCase();
          await Share.shareXFiles([
            XFile(receiptFile.path),
          ], text: 'Commande #$shortOid livrée');
        } catch (e) {
          debugPrint('Receipt generation failed: $e');
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('Échec du reçu : $e')));
          }
        }

        await _loadWorkspace(userTriggered: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Échec de la livraison : ${e.toString().split(':').last}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showProfileBottomSheet(AppLocalizations l10n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
      ),
      builder: (sheetCtx) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        maxChildSize: 0.85,
        minChildSize: 0.4,
        expand: false,
        builder: (_, scrollController) => SingleChildScrollView(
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
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 16),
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
                _profile?.address ?? '',
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    _editProfile();
                  },
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(l10n.editData),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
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

  Widget _buildLargeInfoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFEEF2FF),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: _indigo600),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(fontSize: 12, color: _slate500),
                ),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: _slate900,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editProfile() async {
    if (_profile == null) return;
    final l10n = AppLocalizations.of(context)!;
    final nameController = TextEditingController(text: _profile!.name);
    final phoneController = TextEditingController(text: _profile!.phone);
    final addressController = TextEditingController(text: _profile!.address);

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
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
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text(l10n.no),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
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
        await _fetchProfile();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('${l10n.error}: $e')));
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }

    nameController.dispose();
    phoneController.dispose();
    addressController.dispose();
  }

  void _showLanguageDialog() {
    final localeProvider = Provider.of<LocaleProvider>(context, listen: false);
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Choisir la langue'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Anglais'),
              onTap: () {
                localeProvider.setLocale(const Locale('en'));
                Navigator.pop(dialogCtx);
              },
            ),
            ListTile(
              title: const Text('Arabe'),
              onTap: () {
                localeProvider.setLocale(const Locale('ar'));
                Navigator.pop(dialogCtx);
              },
            ),
            ListTile(
              title: const Text('Français'),
              onTap: () {
                localeProvider.setLocale(const Locale('fr'));
                Navigator.pop(dialogCtx);
              },
            ),
          ],
        ),
      ),
    );
  }
}
