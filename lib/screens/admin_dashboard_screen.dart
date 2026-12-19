import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../services/admin_dashboard_service.dart';
import '../utils/formatters.dart';
import '../widgets/app_drawer.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import 'admin_archive_screen.dart';
import 'admin_audit_backup_screen.dart';
import 'admin_cash_archive_screen.dart';
import 'admin_directory_screen.dart';
import 'customer_debts/customer_debts_list_screen.dart';
import 'expenses_detail_screen.dart';
import 'personal_information_screen.dart';
import 'profit_loss_screen.dart';
import 'purchases_detail_screen.dart';
import 'sales_volume_detail_screen.dart';
import 'stock_screen.dart';
import 'supplier_debts/supplier_debts_list_screen.dart';

class AdminDashboardScreen extends StatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends State<AdminDashboardScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _crimson600 = Color(0xFFDC2626);
  static const Color _orange600 = Color(0xFFEA580C);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _teal600 = Color(0xFF0D9488);
  static const Color _rose600 = Color(0xFFE11D48);

  final AdminDashboardService _dashboardService = AdminDashboardService();

  DateTimeRange? _selectedDateRange;
  String _selectedFilter = 'Ce Mois';
  AdminDashboardWorkspace _workspace = const AdminDashboardWorkspace();
  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDateRange = DateTimeRange(
      start: DateTime(now.year, now.month, 1),
      end: DateTime(now.year, now.month, now.day, 23, 59, 59, 999),
    );
    _loadWorkspace();
  }

  String get _detailPeriodCode {
    switch (_selectedFilter) {
      case 'Aujourd\'hui':
        return 'today';
      case 'Semaine':
        return 'week';
      case 'Année':
        return 'year';
      case 'Ce Mois':
        return 'month';
      case 'Perso.':
        return 'custom';
      default:
        return 'all';
    }
  }

  Timeframe get _pnlTimeframe {
    switch (_selectedFilter) {
      case 'Aujourd\'hui':
        return Timeframe.today;
      case 'Semaine':
        return Timeframe.thisWeek;
      case 'Année':
        return Timeframe.thisYear;
      case 'Ce Mois':
        return Timeframe.thisMonth;
      case 'Perso.':
        return Timeframe.custom;
      default:
        return Timeframe.thisMonth;
    }
  }

  DateTimeRange? get _customDetailRange =>
      _selectedFilter == 'Perso.' ? _selectedDateRange : null;

  String get _dateRangeLabel {
    final range = _selectedDateRange;
    if (range == null) return '';
    String fmt(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
    final s = fmt(range.start);
    final e = fmt(range.end);
    return s == e ? s : '$s – $e';
  }

  Future<void> _setDateRange(String filter) async {
    final now = DateTime.now();
    DateTime start;
    DateTime end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);

    if (filter == 'Aujourd\'hui') {
      start = DateTime(now.year, now.month, now.day);
    } else if (filter == 'Semaine') {
      int daysToSubtract = now.weekday - 6;
      if (daysToSubtract < 0) daysToSubtract += 7;
      final base = now.subtract(Duration(days: daysToSubtract));
      start = DateTime(base.year, base.month, base.day);
    } else if (filter == 'Ce Mois') {
      start = DateTime(now.year, now.month, 1);
    } else if (filter == 'Année') {
      start = DateTime(now.year, 1, 1);
    } else if (filter == 'Perso.') {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: now,
        initialDateRange: _selectedDateRange,
      );
      if (picked != null && mounted) {
        setState(() {
          _selectedFilter = 'Perso.';
          _selectedDateRange = DateTimeRange(
            start: DateTime(
              picked.start.year,
              picked.start.month,
              picked.start.day,
            ),
            end: DateTime(
              picked.end.year,
              picked.end.month,
              picked.end.day,
              23,
              59,
              59,
              999,
            ),
          );
        });
        await _loadWorkspace();
      }
      return;
    } else {
      start = DateTime(now.year, now.month, 1);
    }

    if (!mounted) return;
    setState(() {
      _selectedFilter = filter;
      _selectedDateRange = DateTimeRange(start: start, end: end);
    });
    await _loadWorkspace();
  }

  Future<void> _loadWorkspace({bool silent = false}) async {
    final range = _selectedDateRange;
    if (range == null) return;

    final cached = await _dashboardService.getCachedWorkspace(
      range.start,
      range.end,
    );
    if (cached != null && mounted) {
      setState(() {
        _workspace = cached;
        _hasLoadedOnce = true;
        _errorMessage = null;
        _isLoading = false;
      });
    } else if (!silent && mounted) {
      setState(() {
        _isLoading = !_hasLoadedOnce;
        _errorMessage = null;
      });
    }

    try {
      final fresh = await _dashboardService.getWorkspace(
        range.start,
        range.end,
      );
      if (!mounted) return;
      setState(() {
        _workspace = fresh;
        _hasLoadedOnce = true;
        _errorMessage = null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        if (!_hasLoadedOnce) {
          _errorMessage = e.toString().replaceFirst('Exception: ', '');
        }
      });
    }
  }

  Future<void> _pushAndReload(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) {
      await _loadWorkspace(silent: true);
    }
  }

  Future<void> _pushNamedAndReload(String routeName) async {
    await Navigator.pushNamed(context, routeName);
    if (mounted) {
      await _loadWorkspace(silent: true);
    }
  }

  String _formatSyncedAt(DateTime? utc) {
    if (utc == null) return '';
    final dz = utc.toUtc().add(const Duration(hours: 1));
    return '${dz.hour.toString().padLeft(2, '0')}:${dz.minute.toString().padLeft(2, '0')}';
  }

  String? _formatDeltaPercent(double current, double previous) {
    if (previous.abs() < 0.01) return null;
    final pct = ((current - previous) / previous.abs()) * 100.0;
    final sign = pct >= 0 ? '+' : '';
    return '$sign${pct.toStringAsFixed(1)}%';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: BrandedAppBar(showDrawer: true, title: Text(l10n.adminDashboard)),
      drawer: AppDrawer(
        role: 'admin',
        onPersonalInfoTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => const PersonalInformationScreen(),
            ),
          );
        },
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadWorkspace(silent: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 28),
          children: [
            OfflineBanner(
              isAdmin: true,
              onReconnect: () => _loadWorkspace(silent: true),
            ),
            if (_errorMessage != null && !_hasLoadedOnce)
              _buildErrorCard(_errorMessage!),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: _buildHeroLiquidityCard(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: _buildPeriodSelectorBar(isDark),
            ),
            if (_workspace.alerts.deficitProductsCount > 0 ||
                _workspace.alerts.openDriverRegisters > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: _buildOperationalAlertsStrip(isDark),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: _buildProfitabilityCard(isDark),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: _buildKpiGrid(isDark),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: _buildQuickActionsSection(isDark),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorCard(String message) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: _crimson600, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: _crimson600,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => _loadWorkspace(),
            child: const Text('Réessayer'),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroLiquidityCard() {
    final ws = _workspace;
    final syncTime = _formatSyncedAt(ws.fetchedAt);
    final statusText = ws.isFromCache
        ? (syncTime.isEmpty ? 'Cache local' : 'Cache $syncTime')
        : (syncTime.isEmpty ? 'En direct' : 'MAJ $syncTime');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_slate900, _slate800],
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: _slate900.withValues(alpha: 0.18),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.account_balance_rounded,
                color: Color(0xFF94A3B8),
                size: 16,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'TRÉSORERIE TOTALE (LIQUIDITÉS)',
                  style: TextStyle(
                    color: Color(0xFFCBD5E1),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: ws.isFromCache
                      ? Colors.amber.withValues(alpha: 0.18)
                      : _emerald600.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    color: ws.isFromCache
                        ? const Color(0xFFFCD34D)
                        : const Color(0xFF6EE7B7),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _isLoading && !_hasLoadedOnce
                ? '...'
                : formatCurrency(ws.liquidity),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHeroSplitChip(
                  icon: Icons.account_balance_wallet_outlined,
                  label: 'Caisse Admin',
                  value: ws.hasAdminRegister
                      ? formatCurrency(ws.adminRegisterBalance)
                      : 'Non initialisée',
                  onTap: () => _pushNamedAndReload('/admin_cash_register'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildHeroSplitChip(
                  icon: Icons.local_shipping_outlined,
                  label: 'Livreurs (${ws.alerts.openDriverRegisters})',
                  value: formatCurrency(ws.driversCashBalance),
                  onTap: () => _pushNamedAndReload('/unified_cash_overview'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeroSplitChip({
    required IconData icon,
    required String label,
    required String value,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Icon(icon, color: const Color(0xFF93C5FD), size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                color: Color(0xFF94A3B8),
                size: 16,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPeriodSelectorBar(bool isDark) {
    const filters = ['Aujourd\'hui', 'Semaine', 'Ce Mois', 'Année', 'Perso.'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((filter) {
              final selected = _selectedFilter == filter;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(
                    filter,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected
                          ? Colors.white
                          : (isDark ? Colors.white70 : _slate800),
                    ),
                  ),
                  selected: selected,
                  selectedColor: _indigo600,
                  backgroundColor: isDark
                      ? const Color(0xFF1E293B)
                      : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: selected
                          ? _indigo600
                          : (isDark ? Colors.white12 : const Color(0xFFE2E8F0)),
                    ),
                  ),
                  showCheckmark: false,
                  onSelected: (_) => _setDateRange(filter),
                ),
              );
            }).toList(),
          ),
        ),
        if (_dateRangeLabel.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.date_range_outlined,
                size: 13,
                color: isDark ? Colors.white54 : const Color(0xFF64748B),
              ),
              const SizedBox(width: 5),
              Text(
                'Période : $_dateRangeLabel',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white60 : const Color(0xFF64748B),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildOperationalAlertsStrip(bool isDark) {
    final alerts = _workspace.alerts;
    return Column(
      children: [
        if (alerts.deficitProductsCount > 0)
          _buildAlertTile(
            icon: Icons.warning_amber_rounded,
            color: _crimson600,
            bgColor: isDark ? const Color(0xFF3F1D22) : const Color(0xFFFEF2F2),
            borderColor: isDark
                ? const Color(0xFF7F1D1D)
                : const Color(0xFFFECACA),
            title: '${alerts.deficitProductsCount} produit(s) en déficit FIFO',
            subtitle: alerts.deficitUncostedCount > 0
                ? 'Dont ${alerts.deficitUncostedCount} sans coût d\'achat — réapprovisionner'
                : 'Stock négatif à régulariser via achat',
            onTap: () => _pushAndReload(const StockScreen(isAdmin: true)),
          ),
        if (alerts.deficitProductsCount > 0 && alerts.openDriverRegisters > 0)
          const SizedBox(height: 8),
        if (alerts.openDriverRegisters > 0)
          _buildAlertTile(
            icon: Icons.point_of_sale_rounded,
            color: _amber600,
            bgColor: isDark ? const Color(0xFF332612) : const Color(0xFFFFFBEB),
            borderColor: isDark
                ? const Color(0xFF78350F)
                : const Color(0xFFFDE68A),
            title: '${alerts.openDriverRegisters} caisse(s) livreur ouverte(s)',
            subtitle: 'Contrôler ou clôturer dans Caisses & Clôtures',
            onTap: () => _pushAndReload(const AdminCashArchiveScreen()),
          ),
      ],
    );
  }

  Widget _buildAlertTile({
    required IconData icon,
    required Color color,
    required Color bgColor,
    required Color borderColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: color,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: color.withValues(alpha: 0.85),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: color, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProfitabilityCard(bool isDark) {
    final ws = _workspace;
    final grossMargin = ws.sales.margeBrute;
    final netProfit = ws.netProfit;
    final grossDelta = _formatDeltaPercent(
      grossMargin,
      ws.previousPeriod.grossMargin,
    );
    final netDelta = _formatDeltaPercent(
      netProfit,
      ws.previousPeriod.netProfit,
    );
    final cardBg = isDark ? const Color(0xFF161B22) : Colors.white;
    final borderColor = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final mutedColor = isDark ? Colors.white60 : const Color(0xFF64748B);

    return Material(
      color: cardBg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: () => _pushAndReload(
          ProfitLossScreen(
            initialTimeframe: _pnlTimeframe,
            initialCustomRange: _customDetailRange,
          ),
        ),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: _indigo600.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.analytics_outlined,
                      color: _indigo600,
                      size: 16,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'RENTABILITÉ & RÉSULTAT (P&L FIFO)',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                        color: mutedColor,
                      ),
                    ),
                  ),
                  const Text(
                    'Détails P&L',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _indigo600,
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 16, color: _indigo600),
                ],
              ),
              const SizedBox(height: 12),
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: _buildProfitHalf(
                        label: 'Marge Brute FIFO',
                        value: formatCurrency(grossMargin),
                        subtitle: 'Ventes − Coût FIFO',
                        valueColor: grossMargin >= 0
                            ? _emerald600
                            : _crimson600,
                        deltaBadge: grossDelta,
                        isPositiveDelta:
                            grossMargin >= ws.previousPeriod.grossMargin,
                        mutedColor: mutedColor,
                      ),
                    ),
                    VerticalDivider(
                      width: 20,
                      thickness: 1,
                      color: borderColor,
                    ),
                    Expanded(
                      child: _buildProfitHalf(
                        label: 'Résultat Net (P&L)',
                        value: formatCurrency(netProfit),
                        subtitle:
                            'Après ${formatCurrency(ws.expenses)} charges',
                        valueColor: netProfit >= 0 ? _emerald600 : _crimson600,
                        deltaBadge: netDelta,
                        isPositiveDelta:
                            netProfit >= ws.previousPeriod.netProfit,
                        mutedColor: mutedColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProfitHalf({
    required String label,
    required String value,
    required String subtitle,
    required Color valueColor,
    required String? deltaBadge,
    required bool isPositiveDelta,
    required Color mutedColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: mutedColor,
                ),
              ),
            ),
            if (deltaBadge != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: (isPositiveDelta ? _emerald600 : _crimson600)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  deltaBadge,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: isPositiveDelta ? _emerald600 : _crimson600,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 5),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            _isLoading && !_hasLoadedOnce ? '...' : value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: valueColor,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10.5, color: mutedColor),
        ),
      ],
    );
  }

  Widget _buildKpiGrid(bool isDark) {
    final ws = _workspace;
    final period = _detailPeriodCode;

    final cards = [
      _KpiItem(
        title: 'Volume Ventes',
        value: formatCurrency(ws.sales.net),
        subtitle:
            '${ws.sales.nbFactures} fact. • Enc: ${formatCurrency(ws.sales.encaisse)}',
        accent: _indigo600,
        icon: Icons.bar_chart_rounded,
        onTap: () => _pushAndReload(
          SalesVolumeDetailScreen(
            initialPeriod: period,
            initialCustomRange: _customDetailRange,
          ),
        ),
      ),
      _KpiItem(
        title: 'Total Achats',
        value: formatCurrency(ws.purchases.net),
        subtitle:
            '${ws.purchases.nbFactures} bon(s) • Impayé: ${formatCurrency(ws.purchases.resteAPayer)}',
        accent: _orange600,
        icon: Icons.shopping_cart_checkout_rounded,
        onTap: () => _pushAndReload(
          PurchasesDetailScreen(
            initialPeriod: period,
            initialCustomRange: _customDetailRange,
          ),
        ),
      ),
      _KpiItem(
        title: 'Dépenses',
        value: formatCurrency(ws.expenses),
        subtitle: 'Charges caisse sur période',
        accent: _rose600,
        icon: Icons.receipt_long_rounded,
        onTap: () => _pushAndReload(
          ExpensesDetailScreen(
            initialPeriod: period,
            initialCustomRange: _customDetailRange,
          ),
        ),
      ),
      _KpiItem(
        title: 'Valeur du Stock',
        value: formatCurrency(ws.stockValue),
        subtitle: 'Coût FIFO • ${ws.alerts.outOfStockProducts} rupture(s)',
        accent: _teal600,
        icon: Icons.inventory_2_outlined,
        onTap: () => _pushAndReload(const StockScreen(isAdmin: true)),
      ),
      _KpiItem(
        title: 'Créances Clients',
        value: formatCurrency(ws.customerDebts),
        subtitle: 'Soldes débiteurs à recouvrer',
        accent: _crimson600,
        icon: Icons.people_outline_rounded,
        onTap: () => _pushAndReload(const CustomerDebtsListScreen()),
      ),
      _KpiItem(
        title: 'Dettes Fournisseurs',
        value: formatCurrency(ws.supplierDebts),
        subtitle: 'Soldes dus fournisseurs',
        accent: _amber600,
        icon: Icons.store_mall_directory_outlined,
        onTap: () => _pushAndReload(const SupplierDebtsListScreen()),
      ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: cards.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.48,
      ),
      itemBuilder: (context, idx) => _buildCompactKpiCard(cards[idx], isDark),
    );
  }

  Widget _buildCompactKpiCard(_KpiItem item, bool isDark) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final borderColor = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final titleColor = isDark ? Colors.white70 : const Color(0xFF475569);
    final valColor = isDark ? Colors.white : _slate900;
    final subColor = isDark ? Colors.white54 : const Color(0xFF64748B);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: item.onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Row(
              children: [
                Container(width: 4, color: item.accent),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: item.accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                item.icon,
                                color: item.accent,
                                size: 16,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: titleColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _isLoading && !_hasLoadedOnce ? '...' : item.value,
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: valColor,
                            ),
                          ),
                        ),
                        Text(
                          item.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            color: subColor,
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
      ),
    );
  }

  Widget _buildQuickActionsSection(bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'GESTION & CONTRÔLE',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.7,
            color: isDark ? Colors.white60 : const Color(0xFF64748B),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _buildActionChipTile(
                icon: Icons.inventory_2_outlined,
                title: 'Stock & FIFO',
                subtitle: 'Produits & seuils',
                color: _teal600,
                isDark: isDark,
                onTap: () => _pushAndReload(const StockScreen(isAdmin: true)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildActionChipTile(
                icon: Icons.history_rounded,
                title: 'Archive',
                subtitle: 'Toutes opérations',
                color: _indigo600,
                isDark: isDark,
                onTap: () => _pushAndReload(const AdminArchiveScreen()),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildActionChipTile(
          icon: Icons.point_of_sale_outlined,
          title: 'Caisses & Clôtures Livreurs',
          subtitle: 'Suivi, réouverture et clôture exceptionnelle',
          color: _amber600,
          isDark: isDark,
          onTap: () => _pushAndReload(const AdminCashArchiveScreen()),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _buildActionChipTile(
                icon: Icons.verified_user_outlined,
                title: 'Audit & Sauvegardes',
                subtitle: 'Journaux & état cloud',
                color: _slate800,
                isDark: isDark,
                onTap: () => _pushAndReload(const AdminAuditBackupScreen()),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildActionChipTile(
                icon: Icons.groups_outlined,
                title: 'Équipe & Tiers',
                subtitle: 'Accès, clients, fourn.',
                color: _indigo600,
                isDark: isDark,
                onTap: () => _pushAndReload(const AdminDirectoryScreen()),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildActionChipTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : _slate900,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark
                            ? Colors.white60
                            : const Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: isDark ? Colors.white38 : const Color(0xFF94A3B8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KpiItem {
  final String title;
  final String value;
  final String subtitle;
  final Color accent;
  final IconData icon;
  final VoidCallback onTap;

  const _KpiItem({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.accent,
    required this.icon,
    required this.onTap,
  });
}
