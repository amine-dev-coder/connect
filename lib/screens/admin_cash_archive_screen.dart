import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/cash_register_service.dart';
import '../services/connectivity_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import 'cash_counting_screen.dart';

enum _ArchiveFilter { all, open, closed, discrepancies }

class AdminCashArchiveScreen extends StatefulWidget {
  const AdminCashArchiveScreen({super.key});

  @override
  State<AdminCashArchiveScreen> createState() => _AdminCashArchiveScreenState();
}

class _AdminCashArchiveScreenState extends State<AdminCashArchiveScreen>
    with SingleTickerProviderStateMixin {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _slate600 = Color(0xFF475569);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  static const List<String> _frMonths = [
    'Janvier',
    'Février',
    'Mars',
    'Avril',
    'Mai',
    'Juin',
    'Juillet',
    'Août',
    'Septembre',
    'Octobre',
    'Novembre',
    'Décembre',
  ];

  late final TabController _tabController;
  final CashRegisterService _cashService = CashRegisterService();
  final TextEditingController _searchController = TextEditingController();

  bool _isAuthorizedAdmin = false;
  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  bool _isFromCache = false;
  String? _errorMessage;
  String _searchQuery = '';
  _ArchiveFilter _activeFilter = _ArchiveFilter.all;

  CashArchiveSummary _summary = const CashArchiveSummary(
    totalLiquidity: 0,
    adminBalance: 0,
    openDriversBalance: 0,
    openDriversCount: 0,
    discrepanciesCount: 0,
    totalCount: 0,
  );
  List<CashRegisterData> _allRegisters = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _checkAuthorizationAndLoad();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _checkAuthorizationAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    if (role == 'admin') {
      _isAuthorizedAdmin = true;
      _loadData();
    } else {
      _isAuthorizedAdmin = false;
      _isLoading = false;
    }
  }

  Future<void> _loadData() async {
    if (!_isAuthorizedAdmin) return;

    final cached = await _cashService.getCachedCashArchiveWorkspace();
    if (cached != null && mounted) {
      setState(() {
        _summary = cached.summary;
        _allRegisters = cached.registers;
        _isFromCache = true;
        _hasLoadedOnce = true;
        _isLoading = false;
        _errorMessage = null;
      });
    } else if (mounted) {
      setState(() {
        _isLoading = !_hasLoadedOnce;
        _errorMessage = null;
      });
    }

    try {
      final result = await _cashService.getCashArchiveWorkspace();
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _allRegisters = result.registers;
        _isFromCache = result.isFromCache;
        _hasLoadedOnce = true;
        _isLoading = false;
        _errorMessage = null;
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

  CashRegisterData? get _adminRegister {
    for (final r in _allRegisters) {
      if (r.isAdminRegister) return r;
    }
    return null;
  }

  List<CashRegisterData> get _driverRegisters =>
      _allRegisters.where((r) => !r.isAdminRegister).toList();

  List<CashRegisterData> get _filteredDriverRegisters {
    Iterable<CashRegisterData> list = _driverRegisters;

    switch (_activeFilter) {
      case _ArchiveFilter.open:
        list = list.where((r) => !r.isClosed);
        break;
      case _ArchiveFilter.closed:
        list = list.where((r) => r.isClosed);
        break;
      case _ArchiveFilter.discrepancies:
        list = list.where((r) => r.hasDiscrepancy);
        break;
      case _ArchiveFilter.all:
        break;
    }

    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      list = list.where((r) {
        final name = (r.driverName ?? '').toLowerCase();
        final dateStr = DateFormat('yyyy-MM-dd').format(r.date).toLowerCase();
        final frDateStr = DateFormat('dd/MM/yyyy').format(r.date).toLowerCase();
        final reason = (r.discrepancyReason ?? '').toLowerCase();
        return name.contains(q) ||
            dateStr.contains(q) ||
            frDateStr.contains(q) ||
            reason.contains(q);
      });
    }

    return list.toList();
  }

  Future<void> _reopenRegister(CashRegisterData reg) async {
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connexion internet requise pour réouvrir une caisse.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Réouvrir la caisse (${reg.driverName ?? 'Livreur'}) ?'),
        content: const Text(
          'Ceci permettra au vendeur/livreur d\'enregistrer de nouveaux encaissements sur cette caisse.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _indigo600,
              foregroundColor: Colors.white,
            ),
            child: const Text('Réouvrir'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await _cashService.reopenRegister(reg.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Caisse réouverte avec succès.'),
            backgroundColor: _emerald600,
          ),
        );
        await _loadData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: _crimson600,
          ),
        );
      }
    }
  }

  Future<void> _exceptionalCloseRegister(CashRegisterData reg) async {
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Connexion internet requise pour clôturer une caisse.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    double liveExpected = reg.expectedBalance;
    try {
      final fetched = await _cashService.getLiveRegisterBalance(reg.id);
      if (fetched != null) {
        liveExpected = fetched;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: _crimson600,
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (routeCtx) => CashCountingScreen(
          title: 'Clôture Exceptionnelle — ${reg.driverName ?? 'Livreur'}',
          showExpectedBalance: true,
          expectedBalance: liveExpected,
          requireExactMatch: false,
          onConfirm: (total, counts, reason) async {
            await _cashService.adminCloseDriverRegister(
              sourceRegisterId: reg.id,
              expectedBalance: liveExpected,
              actualBalance: total,
              discrepancyReason: reason ?? '',
            );
            if (routeCtx.mounted) {
              Navigator.pop(routeCtx);
            }
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Caisse clôturée et fonds transférés vers la caisse Admin.',
                  ),
                  backgroundColor: _emerald600,
                ),
              );
              await _loadData();
            }
          },
        ),
      ),
    );
  }

  void _openDetailsSheet(CashRegisterData reg) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RegisterDetailsSheet(
        register: reg,
        cashService: _cashService,
      ),
    );
  }

  DateTime _businessWeekStartSaturday(DateTime date) {
    final local = DateTime(date.year, date.month, date.day);
    final int daysSinceSaturday = (local.weekday + 1) % 7;
    return local.subtract(Duration(days: daysSinceSaturday));
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAuthorizedAdmin) {
      return Scaffold(
        appBar: const BrandedAppBar(
          title: Text(
            'Archive des Caisses',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          showToggles: false,
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline_rounded,
                    size: 56, color: _crimson600),
                const SizedBox(height: 12),
                const Text(
                  'Accès réservé aux administrateurs',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Retour'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: BrandedAppBar(
        title: const Text(
          'Archive des Caisses',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        showToggles: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Actualiser',
            onPressed: _loadData,
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          labelColor: _indigo600,
          unselectedLabelColor: const Color(0xFF64748B),
          indicatorColor: _indigo600,
          labelStyle:
              const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          tabs: const [
            Tab(text: 'Quotidien'),
            Tab(text: 'Hebdo (Sam)'),
            Tab(text: 'Mensuel'),
          ],
        ),
      ),
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: true,
            onReconnect: _loadData,
          ),
          Expanded(
            child: _isLoading && !_hasLoadedOnce
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null && !_hasLoadedOnce
                    ? _buildErrorState(isDark)
                    : TabBarView(
                        controller: _tabController,
                        children: [
                          _buildDailyTab(isDark),
                          _buildAggregatedTab(isWeekly: true, isDark: isDark),
                          _buildAggregatedTab(isWeekly: false, isDark: isDark),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 54, color: _crimson600),
            const SizedBox(height: 12),
            Text(
              _errorMessage ?? 'Erreur de chargement',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isDark ? Colors.white70 : _slate800,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: _loadData,
              icon: const Icon(Icons.refresh),
              label: const Text('Réessayer'),
              style: ElevatedButton.styleFrom(
                backgroundColor: _indigo600,
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTreasuryBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [_slate900, _slate800],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: _slate900.withValues(alpha: 0.22),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'TRÉSORERIE GLOBALE',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: _isFromCache
                      ? _amber600.withValues(alpha: 0.24)
                      : _emerald600.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isFromCache
                          ? Icons.storage_rounded
                          : Icons.cloud_done_rounded,
                      size: 12,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isFromCache ? 'Cache' : 'Synchronisé',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            formatCurrency(_summary.totalLiquidity),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildBannerStat(
                  'Caisse Admin',
                  formatCurrency(_summary.adminBalance),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildBannerStat(
                  'Livreurs (${_summary.openDriversCount})',
                  formatCurrency(_summary.openDriversBalance),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildBannerStat(
                  'Écarts',
                  '${_summary.discrepanciesCount}',
                  highlight: _summary.discrepanciesCount > 0,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBannerStat(
    String label,
    String value, {
    bool highlight = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: highlight
            ? _amber600.withValues(alpha: 0.25)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: highlight ? const Color(0xFFFCD34D) : Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminRegisterCard(CashRegisterData adminReg, bool isDark) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4, color: _indigo600),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: _indigo600.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'Caisse Admin Permanente',
                              style: TextStyle(
                                color: _indigo600,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: _emerald600.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'Non clôturable',
                              style: TextStyle(
                                color: _emerald600,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  adminReg.driverName ?? 'Administration',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w800,
                                    color: isDark ? Colors.white : _slate900,
                                  ),
                                ),
                                Text(
                                  'Ouverte le ${DateFormat('dd/MM/yyyy').format(adminReg.date)}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Color(0xFF64748B),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            formatCurrency(adminReg.expectedBalance),
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              color: _indigo600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _buildMiniStat(
                              'Total Entrées',
                              '+${formatCurrency(adminReg.totalInflows)}',
                              _emerald600,
                              isDark,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildMiniStat(
                              'Total Sorties',
                              '-${formatCurrency(adminReg.totalOutflows)}',
                              _crimson600,
                              isDark,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => _openDetailsSheet(adminReg),
                          icon: const Icon(Icons.receipt_long_rounded, size: 16),
                          label: Text(
                            'Voir Mouvements (${adminReg.txCount ?? 0}) & Audit (${adminReg.auditCount ?? 0})',
                            style: const TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _indigo600,
                            side: BorderSide(
                                color: _indigo600.withValues(alpha: 0.4)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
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

  Widget _buildSearchAndFilters(bool isDark) {
    final openCount = _driverRegisters.where((r) => !r.isClosed).length;
    final closedCount = _driverRegisters.where((r) => r.isClosed).length;
    final diffCount = _driverRegisters.where((r) => r.hasDiscrepancy).length;

    return Column(
      children: [
        TextField(
          controller: _searchController,
          onChanged: (v) => setState(() => _searchQuery = v),
          decoration: InputDecoration(
            hintText: 'Rechercher livreur, date, motif d\'écart...',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _searchQuery.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _searchQuery = '');
                    },
                  )
                : null,
            filled: true,
            fillColor: isDark ? const Color(0xFF161B22) : Colors.white,
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 34,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _buildFilterChip(
                'Toutes (${_driverRegisters.length})',
                _ArchiveFilter.all,
                _indigo600,
                isDark,
              ),
              const SizedBox(width: 8),
              _buildFilterChip(
                'Ouvertes ($openCount)',
                _ArchiveFilter.open,
                _emerald600,
                isDark,
              ),
              const SizedBox(width: 8),
              _buildFilterChip(
                'Fermées ($closedCount)',
                _ArchiveFilter.closed,
                _slate600,
                isDark,
              ),
              const SizedBox(width: 8),
              _buildFilterChip(
                'Avec écart ($diffCount)',
                _ArchiveFilter.discrepancies,
                _amber600,
                isDark,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterChip(
    String label,
    _ArchiveFilter filter,
    Color activeColor,
    bool isDark,
  ) {
    final selected = _activeFilter == filter;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _activeFilter = filter),
      selectedColor: activeColor,
      backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
      side: BorderSide(
        color: selected
            ? activeColor
            : (isDark ? Colors.white12 : const Color(0xFFE2E8F0)),
      ),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: selected
            ? Colors.white
            : (isDark ? Colors.white70 : _slate800),
      ),
    );
  }

  Widget _buildDailyTab(bool isDark) {
    final adminReg = _adminRegister;
    final drivers = _filteredDriverRegisters;

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _buildTreasuryBanner(),
          if (adminReg != null) ...[
            const SizedBox(height: 12),
            _buildAdminRegisterCard(adminReg, isDark),
          ],
          const SizedBox(height: 14),
          Text(
            'CAISSES DES EMPLOYÉS',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
              color: isDark ? Colors.white60 : const Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 8),
          _buildSearchAndFilters(isDark),
          const SizedBox(height: 12),
          if (drivers.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 16),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF161B22) : Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
                ),
              ),
              child: Column(
                children: [
                  Icon(Icons.point_of_sale_outlined,
                      size: 46, color: Colors.grey.shade400),
                  const SizedBox(height: 10),
                  Text(
                    _activeFilter == _ArchiveFilter.discrepancies
                        ? 'Aucun écart trouvé.'
                        : 'Aucune caisse employé trouvée.',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            )
          else
            ...drivers.map((reg) => _buildDriverRegisterCard(reg, isDark)),
        ],
      ),
    );
  }

  Widget _buildDriverRegisterCard(CashRegisterData reg, bool isDark) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final Color accent = reg.hasDiscrepancy
        ? _amber600
        : (reg.isClosed ? _slate600 : _emerald600);

    final double displayMainBalance = reg.isClosed
        ? (reg.actualClosingBalance ?? 0.0)
        : reg.expectedBalance;
    final double expectedVal = reg.expectedBeforeClose ?? reg.expectedBalance;
    final double discVal = reg.discrepancyAmount ?? 0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4, color: accent),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  reg.driverName ?? 'Livreur',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: isDark ? Colors.white : _slate900,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  reg.isClosed && reg.closedAt != null
                                      ? 'Ouverte ${DateFormat('dd/MM/yyyy').format(reg.date)} • Clôturée ${DateFormat('dd/MM HH:mm').format(reg.closedAt!.toLocal())}'
                                      : 'Ouverte le ${DateFormat('dd/MM/yyyy').format(reg.date)}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Color(0xFF64748B),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 3),
                                decoration: BoxDecoration(
                                  color: (reg.isClosed ? _slate600 : _emerald600)
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  reg.isClosed ? 'Fermée' : 'Ouverte',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color:
                                        reg.isClosed ? _slate600 : _emerald600,
                                  ),
                                ),
                              ),
                              if (reg.hasDiscrepancy) ...[
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: _amber600.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    'Écart ${discVal >= 0 ? '+' : ''}${formatCurrency(discVal)}',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      color: _amber600,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _buildMiniStat(
                              'Entrées',
                              '+${formatCurrency(reg.totalInflows)}',
                              _emerald600,
                              isDark,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildMiniStat(
                              'Sorties',
                              '-${formatCurrency(reg.totalOutflows)}',
                              _crimson600,
                              isDark,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _buildMiniStat(
                              reg.isClosed ? 'Attendu clôture' : 'Attendu actuel',
                              formatCurrency(expectedVal),
                              isDark ? Colors.white : _slate800,
                              isDark,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildMiniStat(
                              reg.isClosed ? 'Remis à clôture' : 'Solde actif',
                              formatCurrency(displayMainBalance),
                              _indigo600,
                              isDark,
                            ),
                          ),
                        ],
                      ),
                      if (reg.discrepancyReason != null &&
                          reg.discrepancyReason!.trim().isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFFBEB),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFFDE68A)),
                          ),
                          child: Text(
                            'Motif écart : ${reg.discrepancyReason}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _amber600,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _openDetailsSheet(reg),
                              icon: const Icon(Icons.visibility_outlined,
                                  size: 16),
                              label: Text(
                                'Détails (${reg.txCount ?? 0})',
                                style: const TextStyle(
                                    fontSize: 12, fontWeight: FontWeight.w700),
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _indigo600,
                                side: BorderSide(
                                    color: _indigo600.withValues(alpha: 0.4)),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (!reg.isClosed)
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: () => _exceptionalCloseRegister(reg),
                                icon: const Icon(Icons.lock_outline_rounded,
                                    size: 16),
                                label: const Text(
                                  'Clôturer',
                                  style: TextStyle(
                                      fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _amber600,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            )
                          else
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _reopenRegister(reg),
                                icon: const Icon(Icons.lock_open_rounded,
                                    size: 16),
                                label: const Text(
                                  'Réouvrir',
                                  style: TextStyle(
                                      fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: _emerald600,
                                  side: BorderSide(
                                      color:
                                          _emerald600.withValues(alpha: 0.4)),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ),
                        ],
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

  Widget _buildMiniStat(
    String label,
    String value,
    Color valueColor,
    bool isDark,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 1),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAggregatedTab({required bool isWeekly, required bool isDark}) {
    final list = _filteredDriverRegisters;

    final Map<String, List<CashRegisterData>> groups = {};
    final Map<String, String> labels = {};

    for (final reg in list) {
      final ref = reg.effectiveDate;
      if (isWeekly) {
        final sat = _businessWeekStartSaturday(ref);
        final fri = sat.add(const Duration(days: 6));
        final key = DateFormat('yyyy-MM-dd').format(sat);
        groups.putIfAbsent(key, () => []).add(reg);
        labels[key] =
            'Sem. ${DateFormat('dd/MM').format(sat)} – ${DateFormat('dd/MM/yyyy').format(fri)}';
      } else {
        final key =
            '${ref.year}-${ref.month.toString().padLeft(2, '0')}';
        groups.putIfAbsent(key, () => []).add(reg);
        labels[key] = '${_frMonths[ref.month - 1]} ${ref.year}';
      }
    }

    final sortedKeys = groups.keys.toList()..sort((a, b) => b.compareTo(a));

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _buildSearchAndFilters(isDark),
          const SizedBox(height: 12),
          if (sortedKeys.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 42),
              alignment: Alignment.center,
              child: const Text(
                'Aucune donnée sur cette période.',
                style: TextStyle(color: Color(0xFF64748B)),
              ),
            )
          else
            ...sortedKeys.map((key) {
              final regs = groups[key]!;
              final double opIn = regs.fold(
                0.0,
                (s, r) => s + (r.operationalInflows ?? r.totalInflows),
              );
              final double opOut = regs.fold(
                0.0,
                (s, r) => s + (r.operationalOutflows ?? r.totalOutflows),
              );
              final double remitted = regs.fold(
                0.0,
                (s, r) =>
                    s +
                    (r.transfersOut ??
                        (r.isClosed ? (r.actualClosingBalance ?? 0.0) : 0.0)),
              );
              final int diffs = regs.where((r) => r.hasDiscrepancy).length;
              final bg = isDark ? const Color(0xFF161B22) : Colors.white;
              final border =
                  isDark ? Colors.white10 : const Color(0xFFE2E8F0);

              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: border),
                ),
                child: ExpansionTile(
                  shape: const Border(),
                  title: Text(
                    labels[key]!,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: isDark ? Colors.white : _slate900,
                    ),
                  ),
                  subtitle: Text(
                    '${regs.length} caisse(s) • Encaissements: ${formatCurrency(opIn)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF64748B),
                    ),
                  ),
                  trailing: diffs > 0
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: _amber600.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '$diffs écart(s)',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: _amber600,
                            ),
                          ),
                        )
                      : null,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Column(
                        children: [
                          _buildDataRow(
                            'Entrées opérationnelles',
                            '+${formatCurrency(opIn)}',
                            color: _emerald600,
                          ),
                          _buildDataRow(
                            'Sorties opérationnelles',
                            '-${formatCurrency(opOut)}',
                            color: _crimson600,
                          ),
                          _buildDataRow(
                            'Remises versées (Transferts)',
                            formatCurrency(remitted),
                            color: _indigo600,
                            isBold: true,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildDataRow(
    String label,
    String value, {
    Color? color,
    bool isBold = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 12.5)),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              color: color,
              fontWeight: isBold ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _RegisterDetailsSheet extends StatefulWidget {
  final CashRegisterData register;
  final CashRegisterService cashService;

  const _RegisterDetailsSheet({
    required this.register,
    required this.cashService,
  });

  @override
  State<_RegisterDetailsSheet> createState() => _RegisterDetailsSheetState();
}

class _RegisterDetailsSheetState extends State<_RegisterDetailsSheet>
    with SingleTickerProviderStateMixin {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _crimson600 = Color(0xFFDC2626);
  static const Color _amber600 = Color(0xFFD97706);

  late final TabController _sheetTabs;
  bool _loading = true;
  String? _error;
  CashRegisterDetailsBundle? _bundle;

  @override
  void initState() {
    super.initState();
    _sheetTabs = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _sheetTabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.cashService.getRegisterDetailsBundle(
        widget.register.id,
      );
      if (mounted) {
        setState(() {
          _bundle = res;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final txCount = _bundle?.transactions.length ?? widget.register.txCount ?? 0;
    final audCount = _bundle?.auditLogs.length ?? widget.register.auditCount ?? 0;

    return Container(
      height: MediaQuery.of(context).size.height * 0.78,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade400,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.register.isAdminRegister
                            ? 'Caisse Admin Permanente'
                            : 'Caisse — ${widget.register.driverName ?? 'Livreur'}',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: isDark ? Colors.white : _slate900,
                        ),
                      ),
                      Text(
                        DateFormat('dd/MM/yyyy').format(widget.register.date),
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _sheetTabs,
            labelColor: _indigo600,
            unselectedLabelColor: const Color(0xFF64748B),
            indicatorColor: _indigo600,
            tabs: [
              Tab(text: 'Mouvements ($txCount)'),
              Tab(text: 'Journal d\'Audit ($audCount)'),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!, textAlign: TextAlign.center),
                              const SizedBox(height: 10),
                              ElevatedButton(
                                onPressed: _load,
                                child: const Text('Réessayer'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : TabBarView(
                        controller: _sheetTabs,
                        children: [
                          _buildTransactionsList(isDark),
                          _buildAuditList(isDark),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionsList(bool isDark) {
    final txs = _bundle?.transactions ?? const [];
    if (txs.isEmpty) {
      return const Center(
        child: Text(
          'Aucun mouvement enregistré sur cette caisse.',
          style: TextStyle(color: Color(0xFF64748B)),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: txs.length,
      separatorBuilder: (_, __) => const Divider(height: 14),
      itemBuilder: (context, index) {
        final t = txs[index];
        final isTransfer = (t.type ?? t.category ?? '').startsWith('transfer_');
        final Color amountColor = isTransfer
            ? _indigo600
            : (t.isInflow ? _emerald600 : _crimson600);
        return Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: amountColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                isTransfer
                    ? Icons.swap_horiz_rounded
                    : (t.isInflow
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded),
                color: amountColor,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: isDark ? Colors.white : _slate900,
                    ),
                  ),
                  Text(
                    DateFormat('dd/MM/yyyy HH:mm')
                        .format(t.timestamp.toLocal()),
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF64748B)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${t.isInflow ? '+' : '-'}${formatCurrency(t.amount)}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: amountColor,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAuditList(bool isDark) {
    final logs = _bundle?.auditLogs ?? const [];
    if (logs.isEmpty) {
      return const Center(
        child: Text(
          'Aucune entrée dans le journal d\'audit.',
          style: TextStyle(color: Color(0xFF64748B)),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: logs.length,
      separatorBuilder: (_, __) => const Divider(height: 14),
      itemBuilder: (context, index) {
        final log = logs[index];
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: _amber600.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.verified_user_outlined,
                  size: 16, color: _amber600),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    log.actionType,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: isDark ? Colors.white : _slate900,
                    ),
                  ),
                  if (log.reason != null && log.reason!.trim().isNotEmpty)
                    Text(
                      log.reason!,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF475569)),
                    ),
                  Text(
                    'Par ${log.performedByName ?? 'Admin'} • ${DateFormat('dd/MM/yyyy HH:mm').format(log.performedAt.toLocal())}',
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF64748B)),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
