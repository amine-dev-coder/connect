import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../screens/customer_debts/customer_debt_detail_screen.dart';
import '../../screens/supplier_debts/supplier_debt_detail_screen.dart';
import '../../services/debt_service.dart';
import '../../services/driver_permission_service.dart';
import '../../services/storage_service.dart';
import '../offline_banner.dart';

class DebtsWorkspaceView extends StatefulWidget {
  final String partyType; // 'customer' or 'supplier'

  const DebtsWorkspaceView({
    super.key,
    required this.partyType,
  });

  @override
  State<DebtsWorkspaceView> createState() => _DebtsWorkspaceViewState();
}

class _DebtsWorkspaceViewState extends State<DebtsWorkspaceView> {
  final _debtService = DebtService();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  final _currencyFormat = NumberFormat.currency(
    locale: 'fr_DZ',
    symbol: 'DA',
    decimalDigits: 2,
  );
  final _dateFormat = DateFormat('dd/MM/yyyy');

  Timer? _debounce;
  bool _hasAccess = false;
  bool _isAdmin = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _fromCache = false;
  String? _error;

  String _filterMode = 'debtors';
  String _sortBy = 'debt_desc';
  String _searchQuery = '';
  int _currentPage = 1;
  int _totalCount = 0;

  DebtSummary _summary = const DebtSummary();
  List<DebtPartyItem> _items = [];

  bool get _isCustomer => widget.partyType == 'customer';

  @override
  void initState() {
    super.initState();
    _checkRoleAndLoad();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _checkRoleAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id ?? '';
    final role = (uid.isNotEmpty
            ? StorageService().getUserRoleForUser(uid)
            : null) ??
        StorageService().getUserRole() ??
        'customer';
    final perms = DriverPermissionService();
    final driverAllowed = role == 'driver' &&
        (_isCustomer
            ? (perms.hasPermission(DriverPermissionKeys.debtsCollectCustomer) ||
                perms.hasPermission(DriverPermissionKeys.customersManage))
            : (perms.hasPermission(DriverPermissionKeys.debtsPaySupplier) ||
                perms.hasPermission(DriverPermissionKeys.suppliersManage)));
    final allowed = role == 'admin' || driverAllowed;
    setState(() {
      _hasAccess = allowed;
      _isAdmin = role == 'admin';
      _isLoading = allowed;
    });
    if (allowed) {
      _loadInitial();
    }
  }

  void _onScroll() {
    if (_isLoading || _isLoadingMore) return;
    if (_items.length >= _totalCount) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 220) {
      _loadMore();
    }
  }

  Future<void> _loadInitial() async {
    final cached = await _debtService.getCachedWorkspace(widget.partyType);
    if (mounted && cached != null && _items.isEmpty) {
      setState(() {
        _summary = cached.summary;
        _items = cached.items;
        _totalCount = cached.totalCount;
        _fromCache = true;
        _isLoading = false;
      });
    }
    await _loadWorkspace(resetPage: true);
  }

  Future<void> _loadWorkspace({required bool resetPage}) async {
    if (!mounted) return;
    if (resetPage) {
      setState(() {
        _currentPage = 1;
        _error = null;
        if (_items.isEmpty) _isLoading = true;
      });
    }

    try {
      final result = await _debtService.getDebtsWorkspace(
        partyType: widget.partyType,
        filterMode: _filterMode,
        search: _searchQuery,
        sortBy: _sortBy,
        page: 1,
        pageSize: DebtService.defaultPageSize,
      );
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _items = result.items;
        _totalCount = result.totalCount;
        _currentPage = 1;
        _fromCache = false;
        _error = null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      final errMsg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _isLoading = false;
        _error = _items.isEmpty
            ? 'Impossible de charger les données ($errMsg).'
            : 'Mode hors-ligne ou erreur réseau — affichage des données en cache.';
        if (_items.isNotEmpty) _fromCache = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || _items.length >= _totalCount) return;
    setState(() => _isLoadingMore = true);
    try {
      final nextPage = _currentPage + 1;
      final result = await _debtService.getDebtsWorkspace(
        partyType: widget.partyType,
        filterMode: _filterMode,
        search: _searchQuery,
        sortBy: _sortBy,
        page: nextPage,
        pageSize: DebtService.defaultPageSize,
      );
      if (!mounted) return;
      setState(() {
        _currentPage = nextPage;
        _totalCount = result.totalCount;
        _items = [..._items, ...result.items];
        _isLoadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _searchQuery = value.trim());
      _loadWorkspace(resetPage: true);
    });
  }

  Future<void> _openPartyDetail(DebtPartyItem item) async {
    final profile = item.toProfile(widget.partyType);
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _isCustomer
            ? CustomerDebtDetailScreen(customer: profile)
            : SupplierDebtDetailScreen(supplier: profile),
      ),
    );
    if (mounted) {
      _loadWorkspace(resetPage: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _isCustomer ? 'Créances Clients' : 'Dettes Fournisseurs';
    final accentColor = _isCustomer
        ? const Color(0xFF4F46E5)
        : const Color(0xFFD97706);

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF0F172A),
        elevation: 0,
        scrolledUnderElevation: 1,
        title: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 18,
            color: Color(0xFF0F172A),
          ),
        ),
        actions: [
          if (_hasAccess)
            IconButton(
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => _loadWorkspace(resetPage: true),
            ),
        ],
      ),
      body: !_hasAccess
          ? _buildRestrictedView()
          : Column(
              children: [
                OfflineBanner(
                  isAdmin: _isAdmin,
                  onReconnect: () => _loadWorkspace(resetPage: true),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _loadWorkspace(resetPage: true),
                    child: CustomScrollView(
                      controller: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverToBoxAdapter(
                          child: _buildExecutiveHeader(accentColor),
                        ),
                        SliverToBoxAdapter(
                          child: _buildFilterControls(accentColor),
                        ),
                        if (_error != null)
                          SliverToBoxAdapter(child: _buildErrorBanner()),
                        if (_isLoading && _items.isEmpty)
                          const SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else if (_items.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _buildEmptyState(),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                            sliver: SliverList.separated(
                              itemCount:
                                  _items.length + (_isLoadingMore ? 1 : 0),
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                if (index >= _items.length) {
                                  return const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 16),
                                    child: Center(
                                      child: CircularProgressIndicator(),
                                    ),
                                  );
                                }
                                return _buildPartyCard(_items[index]);
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildRestrictedView() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline_rounded, size: 52, color: Color(0xFF94A3B8)),
            SizedBox(height: 12),
            Text(
              'Accès réservé au personnel autorisé',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Color(0xFF0F172A),
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExecutiveHeader(Color accentColor) {
    final headerLabel = _isCustomer
        ? 'TOTAL CRÉANCES CLIENTS'
        : 'TOTAL DETTES FOURNISSEURS';
    final subText =
        '${_summary.debtorCount} tiers débiteur(s) • ${_summary.openInvoicesCount} facture(s) ouverte(s)';

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.16),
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
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  headerLabel,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (_fromCache
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF10B981))
                      .withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _fromCache ? Icons.storage_rounded : Icons.sync_rounded,
                      size: 12,
                      color: _fromCache
                          ? const Color(0xFFFBBF24)
                          : const Color(0xFF34D399),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _fromCache ? 'Cache' : 'Synchronisé',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _fromCache
                            ? const Color(0xFFFBBF24)
                            : const Color(0xFF34D399),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _currencyFormat.format(_summary.totalDebt),
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subText,
            style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildMiniStat(
                  label: 'Retard +30J (${_summary.overdue30Count})',
                  value: _currencyFormat.format(_summary.overdue30Total),
                  valueColor: _summary.overdue30Total > 0
                      ? const Color(0xFFFCA5A5)
                      : Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildMiniStat(
                  label: 'Avances (${_summary.advanceCreditCount})',
                  value: _currencyFormat.format(_summary.advanceCreditTotal),
                  valueColor: const Color(0xFF6EE7B7),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildMiniStat(
                  label: 'Factures ouvertes',
                  value: _currencyFormat.format(
                    _summary.reconciledOpenInvoicesTotal,
                  ),
                  valueColor: Colors.white,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMiniStat({
    required String label,
    required String value,
    required Color valueColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterControls(Color accentColor) {
    final searchHint = _isCustomer
        ? 'Rechercher un client (nom, tél)...'
        : 'Rechercher un fournisseur (nom, tél)...';

    final filters = [
      ('debtors', 'Débiteurs'),
      ('overdue_30', 'Retard 30J+'),
      ('advances', 'Avances'),
      ('all', 'Tous'),
    ];

    final sorts = [
      ('debt_desc', 'Plus élevée'),
      ('oldest_first', 'Plus ancienne'),
      ('name_asc', 'Nom A-Z'),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    hintText: searchHint,
                    hintStyle: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFF94A3B8),
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: Color(0xFF64748B),
                    ),
                    suffixIcon: _searchController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                              _loadWorkspace(resetPage: true);
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Trier',
                initialValue: _sortBy,
                onSelected: (val) {
                  setState(() => _sortBy = val);
                  _loadWorkspace(resetPage: true);
                },
                itemBuilder: (_) => sorts
                    .map(
                      (s) => PopupMenuItem<String>(
                        value: s.$1,
                        child: Row(
                          children: [
                            if (_sortBy == s.$1)
                              Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: accentColor,
                              )
                            else
                              const SizedBox(width: 16),
                            const SizedBox(width: 8),
                            Text(s.$2),
                          ],
                        ),
                      ),
                    )
                    .toList(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.sort_rounded, size: 18, color: accentColor),
                      const SizedBox(width: 4),
                      Text(
                        sorts.firstWhere((e) => e.$1 == _sortBy).$2,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: filters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final item = filters[index];
                final selected = _filterMode == item.$1;
                return ChoiceChip(
                  label: Text(item.$2),
                  selected: selected,
                  onSelected: (_) {
                    if (_filterMode == item.$1) return;
                    setState(() => _filterMode = item.$1);
                    _loadWorkspace(resetPage: true);
                  },
                  selectedColor: const Color(0xFF0F172A),
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : const Color(0xFF475569),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: selected
                          ? const Color(0xFF0F172A)
                          : const Color(0xFFE2E8F0),
                    ),
                  ),
                  showCheckmark: false,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFDC2626), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
            ),
          ),
          TextButton(
            onPressed: () => _loadWorkspace(resetPage: true),
            child: const Text('Réessayer', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final msg = _filterMode == 'debtors'
        ? (_isCustomer
            ? 'Aucune créance client en cours'
            : 'Aucune dette fournisseur en cours')
        : 'Aucun tiers trouvé pour ces critères';

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.account_balance_wallet_outlined,
              size: 48,
              color: Color(0xFF94A3B8),
            ),
            const SizedBox(height: 12),
            Text(
              msg,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Color(0xFF475569),
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPartyCard(DebtPartyItem item) {
    final Color barColor;
    final Color amountColor;
    if (item.totalDebt < 0) {
      barColor = const Color(0xFF10B981);
      amountColor = const Color(0xFF059669);
    } else if (item.maxAgeDays > 30) {
      barColor = const Color(0xFFDC2626);
      amountColor = const Color(0xFFDC2626);
    } else if (item.totalDebt > 0) {
      barColor = const Color(0xFFD97706);
      amountColor = const Color(0xFFD97706);
    } else {
      barColor = const Color(0xFFCBD5E1);
      amountColor = const Color(0xFF64748B);
    }

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPartyDetail(item),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFE2E8F0)),
            borderRadius: BorderRadius.circular(14),
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 4, color: barColor),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(13),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: barColor.withValues(alpha: 0.12),
                          child: Text(
                            item.initials,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                              color: barColor == const Color(0xFFCBD5E1)
                                  ? const Color(0xFF475569)
                                  : barColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.name.isEmpty ? 'Tiers sans nom' : item.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (item.phone != null)
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.phone_outlined,
                                          size: 13,
                                          color: Color(0xFF64748B),
                                        ),
                                        const SizedBox(width: 3),
                                        Text(
                                          item.phone!,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                      ],
                                    ),
                                  if (item.openInvoicesCount > 0)
                                    _buildTag(
                                      '${item.openInvoicesCount} fact.',
                                      const Color(0xFFF1F5F9),
                                      const Color(0xFF334155),
                                    ),
                                  if (item.maxAgeDays > 0)
                                    _buildTag(
                                      '${item.maxAgeDays} j',
                                      item.maxAgeDays > 30
                                          ? const Color(0xFFFEE2E2)
                                          : const Color(0xFFFEF3C7),
                                      item.maxAgeDays > 30
                                          ? const Color(0xFFB91C1C)
                                          : const Color(0xFF92400E),
                                    ),
                                  if (item.hasUnallocatedBalance &&
                                      item.totalDebt > 0)
                                    _buildTag(
                                      'Hors fact.',
                                      const Color(0xFFEEF2FF),
                                      const Color(0xFF4338CA),
                                    ),
                                ],
                              ),
                              if (item.lastPaymentDate != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Dernier vers.: ${_dateFormat.format(item.lastPaymentDate!)} • ${_currencyFormat.format(item.lastPaymentAmount ?? 0)}',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF64748B),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _currencyFormat.format(item.totalDebt),
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                                color: amountColor,
                              ),
                            ),
                            if (item.totalDebt < 0)
                              const Padding(
                                padding: EdgeInsets.only(top: 3),
                                child: Text(
                                  'Avance',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF059669),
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
      ),
    );
  }

  Widget _buildTag(String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}
