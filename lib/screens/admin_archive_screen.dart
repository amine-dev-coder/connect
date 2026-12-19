import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/archive_service.dart';
import '../services/receipt_service.dart';
import '../services/storage_service.dart';
import '../widgets/offline_banner.dart';

class AdminArchiveScreen extends StatefulWidget {
  const AdminArchiveScreen({super.key});

  @override
  State<AdminArchiveScreen> createState() => _AdminArchiveScreenState();
}

class _AdminArchiveScreenState extends State<AdminArchiveScreen> {
  final _archiveService = ArchiveService();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();

  final _currencyFormat = NumberFormat.currency(
    locale: 'fr_DZ',
    symbol: 'DA',
    decimalDigits: 2,
  );
  final _shortDateFormat = DateFormat('dd/MM');
  final _dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');

  static const List<(String, String)> _categoryTabs = [
    ('all', 'Toutes'),
    ('devis', 'Devis'),
    ('bon_commande', 'Bons de Cmd'),
    ('sale', 'Ventes (#FAC)'),
    ('purchase', 'Achats (#ACH)'),
    ('avoirs', 'Avoirs (#AVR/#AVF)'),
    ('payments', 'Paiements (#PAI/#PAF)'),
    ('expense', 'Dépenses (#DEP)'),
    ('stock_adjustment', 'Ajustements (#AJU)'),
  ];

  Timer? _debounce;
  bool _isAdmin = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _fromCache = false;
  String? _error;

  String _selectedCategory = 'all';
  String _selectedOperatorId = 'all';
  DateTimeRange? _selectedDateRange;
  String _searchQuery = '';
  bool _includeCancelled = false;
  bool _includeInternal = false;

  int _currentPage = 1;
  int _totalCount = 0;
  ArchiveSummary _summary = const ArchiveSummary();
  List<ArchiveEntryItem> _items = [];
  List<ArchiveOperatorItem> _operators = [];

  @override
  void initState() {
    super.initState();
    _checkAdminAndLoad();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _checkAdminAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id ?? '';
    final role = (uid.isNotEmpty
            ? StorageService().getUserRoleForUser(uid)
            : null) ??
        StorageService().getUserRole() ??
        'customer';
    final isAdmin = role == 'admin';
    setState(() {
      _isAdmin = isAdmin;
      _isLoading = isAdmin;
    });
    if (isAdmin) {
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
    final cached = await _archiveService.getCachedWorkspace();
    if (mounted && cached != null && _items.isEmpty) {
      setState(() {
        _summary = cached.summary;
        _items = cached.items;
        _operators = cached.operators;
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
      final result = await _archiveService.getArchiveWorkspace(
        category: _selectedCategory,
        operatorId: _selectedOperatorId,
        startDate: _selectedDateRange?.start,
        endDate: _selectedDateRange?.end,
        search: _searchQuery,
        includeCancelled: _includeCancelled,
        includeInternal: _includeInternal,
        page: 1,
        pageSize: ArchiveService.defaultPageSize,
      );
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _items = result.items;
        if (result.operators.isNotEmpty) {
          _operators = result.operators;
          if (_selectedOperatorId != 'all' &&
              !_operators.any((o) => o.id == _selectedOperatorId)) {
            _selectedOperatorId = 'all';
          }
        }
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
            ? 'Impossible de charger l\'archive ($errMsg).'
            : 'Mode hors-ligne ou erreur réseau — affichage du cache.';
        if (_items.isNotEmpty) _fromCache = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || _items.length >= _totalCount) return;
    setState(() => _isLoadingMore = true);
    try {
      final nextPage = _currentPage + 1;
      final result = await _archiveService.getArchiveWorkspace(
        category: _selectedCategory,
        operatorId: _selectedOperatorId,
        startDate: _selectedDateRange?.start,
        endDate: _selectedDateRange?.end,
        search: _searchQuery,
        includeCancelled: _includeCancelled,
        includeInternal: _includeInternal,
        page: nextPage,
        pageSize: ArchiveService.defaultPageSize,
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

  void _onSearchChanged(String val) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _searchQuery = val.trim());
      _loadWorkspace(resetPage: true);
    });
  }

  Future<void> _selectDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year, now.month, now.day),
      initialDateRange:
          _selectedDateRange ??
          DateTimeRange(
            start: now.subtract(const Duration(days: 30)),
            end: now,
          ),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: Color(0xFF0F172A),
              onPrimary: Colors.white,
              surface: Colors.white,
              onSurface: Color(0xFF0F172A),
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null && mounted) {
      setState(() => _selectedDateRange = picked);
      _loadWorkspace(resetPage: true);
    }
  }

  void _openEntryModal(ArchiveEntryItem entry) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ArchiveEntryDetailSheet(
        entry: entry,
        archiveService: _archiveService,
        currencyFormat: _currencyFormat,
        dateTimeFormat: _dateTimeFormat,
      ),
    );
  }

  ({Color accent, Color badgeBg, Color badgeFg, IconData icon}) _styleFor(
    ArchiveEntryItem entry,
  ) {
    if (entry.isCancelled) {
      return (
        accent: const Color(0xFF94A3B8),
        badgeBg: const Color(0xFFFEE2E2),
        badgeFg: const Color(0xFFB91C1C),
        icon: Icons.block_rounded,
      );
    }
    switch (entry.docKind) {
      case 'sale':
        return (
          accent: const Color(0xFF10B981),
          badgeBg: const Color(0xFFECFDF5),
          badgeFg: const Color(0xFF047857),
          icon: Icons.shopping_cart_outlined,
        );
      case 'purchase':
        return (
          accent: const Color(0xFF4F46E5),
          badgeBg: const Color(0xFFEEF2FF),
          badgeFg: const Color(0xFF4338CA),
          icon: Icons.inventory_2_outlined,
        );
      case 'sale_return':
      case 'purchase_return':
        return (
          accent: const Color(0xFF7C3AED),
          badgeBg: const Color(0xFFF5F3FF),
          badgeFg: const Color(0xFF6D28D9),
          icon: Icons.assignment_return_outlined,
        );
      case 'customer_payment':
        return (
          accent: const Color(0xFF0284C7),
          badgeBg: const Color(0xFFE0F2FE),
          badgeFg: const Color(0xFF0369A1),
          icon: Icons.south_west_rounded,
        );
      case 'supplier_payment':
        return (
          accent: const Color(0xFFD97706),
          badgeBg: const Color(0xFFFEF3C7),
          badgeFg: const Color(0xFFB45309),
          icon: Icons.north_east_rounded,
        );
      case 'expense':
        return (
          accent: const Color(0xFFDC2626),
          badgeBg: const Color(0xFFFEE2E2),
          badgeFg: const Color(0xFFB91C1C),
          icon: Icons.payments_outlined,
        );
      case 'stock_adjustment':
        return (
          accent: const Color(0xFF0D9488),
          badgeBg: const Color(0xFFCCFBF1),
          badgeFg: const Color(0xFF0F766E),
          icon: Icons.tune_rounded,
        );
      case 'internal_fifo':
        return (
          accent: const Color(0xFF475569),
          badgeBg: const Color(0xFFF1F5F9),
          badgeFg: const Color(0xFF334155),
          icon: Icons.sync_alt_rounded,
        );
      case 'devis':
      case 'bon_commande':
        return (
          accent: const Color(0xFF0F766E),
          badgeBg: const Color(0xFFF0FDFA),
          badgeFg: const Color(0xFF115E59),
          icon: Icons.request_quote_outlined,
        );
      default:
        return (
          accent: const Color(0xFF4F46E5),
          badgeBg: const Color(0xFFF1F5F9),
          badgeFg: const Color(0xFF334155),
          icon: Icons.receipt_long_outlined,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF0F172A),
        elevation: 0,
        scrolledUnderElevation: 1,
        title: const Text(
          'Archive Institution',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        actions: [
          if (_isAdmin)
            IconButton(
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => _loadWorkspace(resetPage: true),
            ),
        ],
      ),
      body: !_isAdmin
          ? _buildRestrictedView()
          : Column(
              children: [
                OfflineBanner(
                  isAdmin: true,
                  onReconnect: () => _loadWorkspace(resetPage: true),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _loadWorkspace(resetPage: true),
                    child: CustomScrollView(
                      controller: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverToBoxAdapter(child: _buildExecutiveHeader()),
                        SliverToBoxAdapter(child: _buildFilterBar()),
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
                                return _buildEntryCard(_items[index]);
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
              'Accès réservé à l\'administrateur',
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

  Widget _buildExecutiveHeader() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 10),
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
              const Expanded(
                child: Text(
                  'JOURNAL OPÉRATIONNEL GLOBAL',
                  style: TextStyle(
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
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: _buildHeaderKpi(
                  'Actives',
                  '${_summary.activeCount}',
                  const Color(0xFF34D399),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 4,
                child: _buildHeaderKpi(
                  'Volume actif',
                  _currencyFormat.format(_summary.activeVolume),
                  Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _buildHeaderKpi(
                  'Annulées',
                  '${_summary.cancelledCount}',
                  _summary.cancelledCount > 0
                      ? const Color(0xFFFCA5A5)
                      : const Color(0xFFCBD5E1),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderKpi(String label, String value, Color valueColor) {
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
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    final dateLabel = _selectedDateRange == null
        ? 'Dates'
        : '${_shortDateFormat.format(_selectedDateRange!.start)} - ${_shortDateFormat.format(_selectedDateRange!.end)}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Search box
          TextField(
            controller: _searchController,
            onChanged: _onSearchChanged,
            decoration: InputDecoration(
              hintText: 'Rechercher client, fournisseur, opérateur, #REF...',
              hintStyle: const TextStyle(fontSize: 13, color: Color(0xFF94A3B8)),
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
          const SizedBox(height: 10),

          // Operator Dropdown + Dates picker
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedOperatorId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: 'all',
                      child: Text(
                        'Tous les opérateurs',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                    ..._operators.map(
                      (op) => DropdownMenuItem(
                        value: op.id,
                        child: Text(
                          op.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    if (val == null) return;
                    setState(() => _selectedOperatorId = val);
                    _loadWorkspace(resetPage: true);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: InkWell(
                  onTap: _selectDateRange,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: _selectedDateRange != null
                          ? const Color(0xFFEEF2FF)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _selectedDateRange != null
                            ? const Color(0xFF4F46E5)
                            : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.calendar_month_rounded,
                          size: 16,
                          color: _selectedDateRange != null
                              ? const Color(0xFF4F46E5)
                              : const Color(0xFF475569),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            dateLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: _selectedDateRange != null
                                  ? const Color(0xFF4F46E5)
                                  : const Color(0xFF0F172A),
                            ),
                          ),
                        ),
                        if (_selectedDateRange != null) ...[
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () {
                              setState(() => _selectedDateRange = null);
                              _loadWorkspace(resetPage: true);
                            },
                            child: const Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: Color(0xFFDC2626),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Category chips (scrollable without clipping text)
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _categoryTabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final tab = _categoryTabs[index];
                final selected = _selectedCategory == tab.$1;
                return ChoiceChip(
                  label: Text(tab.$2),
                  selected: selected,
                  showCheckmark: false,
                  onSelected: (_) {
                    if (_selectedCategory == tab.$1) return;
                    setState(() => _selectedCategory = tab.$1);
                    _loadWorkspace(resetPage: true);
                  },
                  selectedColor: const Color(0xFF0F172A),
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : const Color(0xFF334155),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: selected
                          ? const Color(0xFF0F172A)
                          : const Color(0xFFE2E8F0),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),

          // Visibility toggles (off by default)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilterChip(
                label: Text(
                  'Annulées (${_summary.cancelledCount})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _includeCancelled
                        ? const Color(0xFFB91C1C)
                        : const Color(0xFF475569),
                  ),
                ),
                selected: _includeCancelled,
                selectedColor: const Color(0xFFFEE2E2),
                checkmarkColor: const Color(0xFFB91C1C),
                backgroundColor: Colors.white,
                side: BorderSide(
                  color: _includeCancelled
                      ? const Color(0xFFFCA5A5)
                      : const Color(0xFFE2E8F0),
                ),
                onSelected: (v) {
                  setState(() => _includeCancelled = v);
                  _loadWorkspace(resetPage: true);
                },
              ),
              FilterChip(
                label: Text(
                  'Régul. FIFO (${_summary.internalCount})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _includeInternal
                        ? const Color(0xFF4338CA)
                        : const Color(0xFF475569),
                  ),
                ),
                selected: _includeInternal,
                selectedColor: const Color(0xFFEEF2FF),
                checkmarkColor: const Color(0xFF4338CA),
                backgroundColor: Colors.white,
                side: BorderSide(
                  color: _includeInternal
                      ? const Color(0xFFC7D2FE)
                      : const Color(0xFFE2E8F0),
                ),
                onSelected: (v) {
                  setState(() => _includeInternal = v);
                  _loadWorkspace(resetPage: true);
                },
              ),
            ],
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
          const Icon(
            Icons.error_outline_rounded,
            color: Color(0xFFDC2626),
            size: 18,
          ),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.inbox_outlined,
              size: 52,
              color: Color(0xFF94A3B8),
            ),
            const SizedBox(height: 12),
            Text(
              'Aucune opération trouvée',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Colors.grey.shade700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryCard(ArchiveEntryItem entry) {
    final style = _styleFor(entry);
    final amountText = _currencyFormat.format(entry.totalAmount);
    final Color amountColor;
    if (entry.isCancelled) {
      amountColor = const Color(0xFF94A3B8);
    } else if (entry.isNegativeAmount) {
      amountColor = const Color(0xFFDC2626);
    } else {
      amountColor = const Color(0xFF0F172A);
    }

    return Material(
      color: entry.isCancelled ? const Color(0xFFF8FAFC) : Colors.white,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openEntryModal(entry),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(
              color: entry.isCancelled
                  ? const Color(0xFFE2E8F0)
                  : const Color(0xFFE2E8F0),
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 4, color: style.accent),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(13),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: style.badgeBg,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                style.icon,
                                size: 20,
                                color: style.badgeFg,
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF0F172A),
                                          borderRadius: BorderRadius.circular(
                                            5,
                                          ),
                                        ),
                                        child: Text(
                                          entry.docRef,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: style.badgeBg,
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Text(
                                          entry.frenchTypeLabel,
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: style.badgeFg,
                                          ),
                                        ),
                                      ),
                                      if (entry.isCancelled)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFFEE2E2),
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                          ),
                                          child: const Text(
                                            'ANNULÉE',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w800,
                                              color: Color(0xFFB91C1C),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    entry.partyName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: entry.isCancelled
                                          ? const Color(0xFF64748B)
                                          : const Color(0xFF0F172A),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Par : ${entry.operatorName}${entry.registerLabel != null ? ' • ${entry.registerLabel}' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF64748B),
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
                                  entry.isNegativeAmount
                                      ? '-$amountText'
                                      : amountText,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                    color: amountColor,
                                    decoration: entry.isCancelled
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _dateTimeFormat.format(entry.createdAt),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF94A3B8),
                                  ),
                                ),
                              ],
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
}

class _ArchiveEntryDetailSheet extends StatefulWidget {
  final ArchiveEntryItem entry;
  final ArchiveService archiveService;
  final NumberFormat currencyFormat;
  final DateFormat dateTimeFormat;

  const _ArchiveEntryDetailSheet({
    required this.entry,
    required this.archiveService,
    required this.currencyFormat,
    required this.dateTimeFormat,
  });

  @override
  State<_ArchiveEntryDetailSheet> createState() =>
      _ArchiveEntryDetailSheetState();
}

class _ArchiveEntryDetailSheetState extends State<_ArchiveEntryDetailSheet> {
  bool _loadingDetails = false;
  bool _generatingPdf = false;
  ArchiveEntryDetailsResult? _details;
  String? _detailError;

  @override
  void initState() {
    super.initState();
    if (widget.entry.entryTable == 'transaction' ||
        widget.entry.entryTable == 'pre_order') {
      _fetchDetails();
    }
  }

  Future<void> _fetchDetails() async {
    setState(() {
      _loadingDetails = true;
      _detailError = null;
    });
    try {
      final res = await widget.archiveService.getEntryDetails(
        entryId: widget.entry.id,
        entryTable: widget.entry.entryTable,
      );
      if (!mounted) return;
      setState(() {
        _details = res;
        _loadingDetails = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _detailError = e.toString().replaceFirst('Exception: ', '');
        _loadingDetails = false;
      });
    }
  }

  Future<void> _generateAndOpenPdf({required bool share}) async {
    if (_generatingPdf || !widget.entry.isPrintable) return;
    setState(() => _generatingPdf = true);
    try {
      final details = _details ??
          await widget.archiveService.getEntryDetails(
            entryId: widget.entry.id,
            entryTable: widget.entry.entryTable,
          );
      final receiptItems =
          details.items.map((i) => i.toReceiptItemMap()).toList();
      double itemsSubtotal = 0.0;
      for (final item in receiptItems) {
        itemsSubtotal += (item['total_price'] as num?)?.toDouble() ?? 0.0;
      }

      final entry = widget.entry;
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: entry.docRef,
        profile: {
          'name': entry.partyName,
          'phone': entry.partyPhone ?? '',
        },
        items: receiptItems,
        totalAmount: itemsSubtotal > 0 ? itemsSubtotal : entry.totalAmount,
        paidAmount: entry.amountPaid,
        previousDebt: entry.debtBefore,
        discount: details.discount,
        paymentMethod: entry.paymentMethod,
        isCopy: true,
        isSupplierReceipt: entry.isSupplierDoc,
        isDebtPaymentOnly: entry.isDebtPaymentOnly,
        isReturnReceipt: entry.isReturnDoc,
        isPreOrder: entry.isPreOrderDoc,
        preOrderType: entry.isPreOrderDoc ? entry.docKind : null,
        validUntil: details.validUntil,
        parentTransactionId: entry.parentDocRef,
        exactDebtAfter: entry.debtAfter,
        allocationLabel: entry.isDebtPaymentOnly
            ? entry.allocationReceiptLabel
            : null,
      );

      if (share) {
        await Share.shareXFiles(
          [XFile(pdfFile.path)],
          text: '${entry.docRef} — ${entry.partyName}',
        );
      } else {
        await OpenFilex.open(pdfFile.path);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erreur génération PDF : $e'),
          backgroundColor: const Color(0xFFDC2626),
        ),
      );
    } finally {
      if (mounted) setState(() => _generatingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final items = _details?.items ?? const [];

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.86,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0F172A),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                entry.docRef,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            Text(
                              entry.frenchTypeLabel,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF4F46E5),
                              ),
                            ),
                            if (entry.isCancelled)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFEE2E2),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  'ANNULÉE',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFB91C1C),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          entry.partyName,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0F172A),
                          ),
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
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                children: [
                  _buildMetaRow(
                    'Date & heure',
                    widget.dateTimeFormat.format(entry.createdAt),
                  ),
                  _buildMetaRow('Opérateur', entry.operatorName),
                  _buildMetaRow('Mode de paiement', entry.paymentMethod),
                  if (entry.registerLabel != null)
                    _buildMetaRow('Caisse', entry.registerLabel!),
                  if (entry.parentDocRef != null)
                    _buildMetaRow('Document lié', entry.parentDocRef!),
                  _buildMetaRow(
                    'Montant total',
                    widget.currencyFormat.format(entry.totalAmount),
                  ),
                  if (!entry.isPreOrderDoc &&
                      entry.docKind != 'expense' &&
                      entry.docKind != 'stock_adjustment' &&
                      entry.docKind != 'internal_fifo') ...[
                    _buildMetaRow(
                      'Montant réglé',
                      widget.currencyFormat.format(entry.amountPaid),
                    ),
                    _buildMetaRow(
                      'Solde avant → après',
                      '${widget.currencyFormat.format(entry.debtBefore)} → ${widget.currencyFormat.format(entry.debtAfter)}',
                    ),
                  ],
                  if (entry.isCancelled && entry.cancellationReason != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFFECACA)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.info_outline_rounded,
                            size: 17,
                            color: Color(0xFFDC2626),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Motif annulation : ${entry.cancellationReason}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF991B1B),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (entry.notes != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Text(
                        'Notes : ${entry.notes}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                    ),
                  ],
                  if (_loadingDetails) ...[
                    const SizedBox(height: 18),
                    const Center(child: CircularProgressIndicator()),
                  ] else if (_detailError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _detailError!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                  ] else if (items.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      'Articles (${items.length})',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...items.map(
                      (item) => Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.productName,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF0F172A),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${item.quantity.toStringAsFixed(item.quantity == item.quantity.roundToDouble() ? 0 : 2)} × ${widget.currencyFormat.format(item.unitPrice)}${item.discountPercent > 0 ? ' (-${item.discountPercent.toStringAsFixed(0)}%)' : ''}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF64748B),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              widget.currencyFormat.format(item.totalPrice),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: entry.isPrintable
                  ? Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _generatingPdf
                                ? null
                                : () => _generateAndOpenPdf(share: true),
                            icon: const Icon(Icons.share_outlined, size: 18),
                            label: const Text('Partager'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton.icon(
                            onPressed: _generatingPdf
                                ? null
                                : () => _generateAndOpenPdf(share: false),
                            icon: _generatingPdf
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.picture_as_pdf_outlined,
                                    size: 18,
                                  ),
                            label: Text(
                              _generatingPdf ? 'Génération...' : 'Reçu PDF',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0F172A),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.receipt_long_outlined,
                          size: 16,
                          color: Color(0xFF94A3B8),
                        ),
                        SizedBox(width: 6),
                        Text(
                          'Opération interne sans reçu PDF client',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetaRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 135,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF64748B),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
