import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/connectivity_service.dart';
import '../services/expenses_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';

class ExpensesDetailScreen extends StatefulWidget {
  final String initialPeriod;
  final DateTimeRange? initialCustomRange;
  const ExpensesDetailScreen({
    super.key,
    this.initialPeriod = 'all',
    this.initialCustomRange,
  });

  @override
  State<ExpensesDetailScreen> createState() => _ExpensesDetailScreenState();
}

class _ExpensesDetailScreenState extends State<ExpensesDetailScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _slate600 = Color(0xFF475569);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);
  static const Color _rose600 = Color(0xFFE11D48);

  static const int _pageSize = 30;

  final ExpensesService _expensesService = ExpensesService();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  Timer? _searchDebounce;
  bool _isAuthorizedAdmin = false;
  late String _selectedPeriod;
  String? _selectedCategoryId;
  bool _includeReversed = false;
  String _searchQuery = '';

  ExpenseWorkspaceSummary _summary = ExpenseWorkspaceSummary.empty;
  List<ExpenseCategoryBreakdown> _categoryBreakdown = [];
  List<ExpenseWorkspaceItem> _items = [];
  List<ExpenseRegisterOption> _openRegisters = [];
  List<ExpenseCategoryOption> _categories = [];
  int _totalCount = 0;
  int _currentPage = 1;
  bool _hasMore = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasLoadedOnce = false;
  bool _isFromCache = false;
  String? _errorMessage;

  static const List<({String code, String label})> _periodOptions = [
    (code: 'today', label: 'Aujourd\'hui'),
    (code: 'week', label: 'Semaine (Sam)'),
    (code: 'month', label: 'Ce Mois'),
    (code: 'year', label: 'Cette Année'),
    (code: 'all', label: 'Tout'),
  ];

  @override
  void initState() {
    super.initState();
    _selectedPeriod = _normalizePeriod(widget.initialPeriod);
    _scrollController.addListener(_onScroll);
    _checkAuthorizationAndLoad();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _normalizePeriod(String raw) {
    if (raw == 'custom' && widget.initialCustomRange != null) return 'custom';
    for (final p in _periodOptions) {
      if (p.code == raw) return raw;
    }
    return 'all';
  }

  void _checkAuthorizationAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    if (role == 'admin') {
      _isAuthorizedAdmin = true;
      _loadFirstPage();
    } else {
      _isAuthorizedAdmin = false;
      _isLoading = false;
    }
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 220) {
      if (!_isLoading && !_isLoadingMore && _hasMore && !_isFromCache) {
        _loadMore();
      }
    }
  }

  void _onSearchChanged(String value) {
    _searchQuery = value;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _loadFirstPage();
    });
  }

  Future<void> _loadFirstPage() async {
    if (!_isAuthorizedAdmin) return;

    final bool canUseCache =
        _selectedCategoryId == null &&
        _searchQuery.trim().isEmpty &&
        !_includeReversed;

    if (canUseCache) {
      final cached = await _expensesService.getCachedExpensesWorkspace(
        _selectedPeriod,
      );
      if (cached != null && mounted) {
        setState(() {
          _summary = cached.summary;
          _categoryBreakdown = cached.categoryBreakdown;
          _items = cached.items;
          _openRegisters = cached.openRegisters;
          _categories = cached.categories;
          _totalCount = cached.totalCount;
          _hasMore = cached.hasMore;
          _isFromCache = true;
          _hasLoadedOnce = true;
          _isLoading = false;
          _errorMessage = null;
        });
      } else if (mounted) {
        setState(() {
          _isLoading = true;
          _errorMessage = null;
        });
      }
    } else if (mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final result = await _expensesService.getExpensesWorkspace(
        period: _selectedPeriod,
        customStart: widget.initialCustomRange?.start,
        customEnd: widget.initialCustomRange?.end,
        categoryId: _selectedCategoryId,
        search: _searchQuery,
        includeReversed: _includeReversed,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _categoryBreakdown = result.categoryBreakdown;
        _items = result.items;
        _openRegisters = result.openRegisters;
        _categories = result.categories;
        _totalCount = result.totalCount;
        _currentPage = 1;
        _hasMore = result.hasMore;
        _isFromCache = result.isFromCache;
        _hasLoadedOnce = true;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);
    final int nextPage = _currentPage + 1;

    try {
      final result = await _expensesService.getExpensesWorkspace(
        period: _selectedPeriod,
        customStart: widget.initialCustomRange?.start,
        customEnd: widget.initialCustomRange?.end,
        categoryId: _selectedCategoryId,
        search: _searchQuery,
        includeReversed: _includeReversed,
        page: nextPage,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _currentPage = nextPage;
        _totalCount = result.totalCount;
        _hasMore = result.hasMore;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: _crimson600,
        ),
      );
    }
  }

  Future<void> _openAddExpenseSheet() async {
    if (!await ConnectivityService().isConnected()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Connexion internet requise pour enregistrer une dépense.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    if (!mounted) return;

    final bool? created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddExpenseSheet(
        categories: _categories,
        openRegisters: _openRegisters,
        expensesService: _expensesService,
      ),
    );

    if (created == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Dépense enregistrée et caisse débitée.'),
          backgroundColor: _emerald600,
        ),
      );
      await _loadFirstPage();
    }
  }

  Future<void> _openItemDetailsSheet(ExpenseWorkspaceItem item) async {
    final bool? reversed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ExpenseDetailsSheet(
        item: item,
        openRegisters: _openRegisters,
        expensesService: _expensesService,
      ),
    );

    if (reversed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Dépense contre-passée et fonds restitués en caisse.'),
          backgroundColor: _emerald600,
        ),
      );
      await _loadFirstPage();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAuthorizedAdmin) {
      return Scaffold(
        appBar: const BrandedAppBar(
          title: Text(
            'Détails des Dépenses',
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
                const Icon(
                  Icons.lock_outline_rounded,
                  size: 56,
                  color: _crimson600,
                ),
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
          'Détails des Dépenses',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        showToggles: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Actualiser',
            onPressed: _loadFirstPage,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openAddExpenseSheet,
        backgroundColor: _indigo600,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text(
          'Nouvelle Dépense',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: true, onReconnect: _loadFirstPage),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadFirstPage,
              child: ListView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                children: [
                  _buildPeriodChips(isDark),
                  const SizedBox(height: 12),
                  _buildExecutiveHeader(),
                  if (_categoryBreakdown.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _buildCategoryBreakdownRow(isDark),
                  ],
                  const SizedBox(height: 12),
                  _buildSearchAndToggle(isDark),
                  const SizedBox(height: 12),
                  if (_errorMessage != null && !_hasLoadedOnce)
                    _buildErrorBanner()
                  else if (_errorMessage != null && _hasLoadedOnce) ...[
                    _buildInlineWarningBanner(),
                    const SizedBox(height: 10),
                  ],
                  if (_isLoading && !_hasLoadedOnce)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_errorMessage == null && _items.isEmpty)
                    _buildEmptyState(isDark)
                  else ...[
                    ..._items.map((item) => _buildExpenseCard(item, isDark)),
                    if (_isLoadingMore)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 14),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodChips(bool isDark) {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _periodOptions.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final p = _periodOptions[index];
          final selected = _selectedPeriod == p.code;
          return ChoiceChip(
            label: Text(p.label),
            selected: selected,
            onSelected: (_) {
              if (_selectedPeriod != p.code) {
                setState(() => _selectedPeriod = p.code);
                _loadFirstPage();
              }
            },
            selectedColor: _indigo600,
            backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
            side: BorderSide(
              color: selected
                  ? _indigo600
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
        },
      ),
    );
  }

  Widget _buildExecutiveHeader() {
    final s = _summary;
    final double prevDiff = s.totalAmount - s.periodPrevTotal;
    final String diffText = s.periodPrevTotal > 0
        ? '${prevDiff >= 0 ? '+' : ''}${((prevDiff / s.periodPrevTotal) * 100).toStringAsFixed(1)}% vs préc.'
        : 'Aucune dépense préc.';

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
                'TOTAL DÉPENSES (ACTIF)',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: _isFromCache
                      ? _amber600.withValues(alpha: 0.25)
                      : _emerald600.withValues(alpha: 0.25),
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
            formatCurrency(s.totalAmount),
            style: const TextStyle(
              color: Color(0xFFFDA4AF),
              fontSize: 23,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '${s.expenseCount} dépense(s) • $diffText',
            style: const TextStyle(color: Colors.white60, fontSize: 11.5),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHeaderPill(
                  'Moyenne / op.',
                  formatCurrency(s.avgAmount),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Top Catégorie',
                  s.topCategoryAmount > 0
                      ? '${s.topCategoryName} (${s.topCategorySharePct.toStringAsFixed(0)}%)'
                      : 'Aucune',
                  highlightColor: const Color(0xFFFCD34D),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Ce Mois',
                  formatCurrency(s.currentMonthTotal),
                  highlightColor: const Color(0xFFA5B4FC),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderPill(
    String label,
    String value, {
    Color highlightColor = Colors.white,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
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
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: highlightColor,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryBreakdownRow(bool isDark) {
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          ChoiceChip(
            label: Text('Toutes (${_summary.expenseCount})'),
            selected: _selectedCategoryId == null,
            onSelected: (_) {
              if (_selectedCategoryId != null) {
                setState(() => _selectedCategoryId = null);
                _loadFirstPage();
              }
            },
            selectedColor: _rose600,
            backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
            labelStyle: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: _selectedCategoryId == null
                  ? Colors.white
                  : (isDark ? Colors.white70 : _slate800),
            ),
          ),
          const SizedBox(width: 6),
          ..._categoryBreakdown.map((cat) {
            final selected = _selectedCategoryId == cat.categoryId;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(
                  '${cat.categoryName} (${cat.sharePct.toStringAsFixed(0)}%)',
                ),
                selected: selected,
                onSelected: (_) {
                  if (cat.categoryId == null) return;
                  setState(() {
                    _selectedCategoryId = selected ? null : cat.categoryId;
                  });
                  _loadFirstPage();
                },
                selectedColor: _rose600,
                backgroundColor: isDark
                    ? const Color(0xFF161B22)
                    : Colors.white,
                labelStyle: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? Colors.white
                      : (isDark ? Colors.white70 : _slate800),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildSearchAndToggle(bool isDark) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _searchController,
            onChanged: _onSearchChanged,
            decoration: InputDecoration(
              hintText: 'Rechercher libellé, catégorie, caisse...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        _onSearchChanged('');
                      },
                    )
                  : null,
              filled: true,
              fillColor: isDark ? const Color(0xFF161B22) : Colors.white,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 11,
              ),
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
        ),
        const SizedBox(width: 8),
        FilterChip(
          label: Text(
            'Annulées (${_summary.reversedCount})',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: _includeReversed
                  ? Colors.white
                  : (isDark ? Colors.white70 : _slate600),
            ),
          ),
          selected: _includeReversed,
          selectedColor: _slate600,
          backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
          onSelected: (v) {
            setState(() => _includeReversed = v);
            _loadFirstPage();
          },
        ),
      ],
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Column(
        children: [
          const Icon(Icons.error_outline_rounded, color: _crimson600, size: 32),
          const SizedBox(height: 8),
          Text(
            _errorMessage ?? 'Erreur lors du chargement.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _crimson600,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: _loadFirstPage,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Réessayer'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _indigo600,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineWarningBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFDE68A)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, size: 18, color: _amber600),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _errorMessage!,
              style: const TextStyle(fontSize: 12, color: _amber600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF161B22) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        children: [
          Icon(
            Icons.receipt_long_outlined,
            size: 48,
            color: Colors.grey.shade400,
          ),
          const SizedBox(height: 10),
          Text(
            'Aucune dépense pour cette sélection ($_totalCount)',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: isDark ? Colors.white70 : _slate600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpenseCard(ExpenseWorkspaceItem item, bool isDark) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final Color accent = item.isReversed ? _slate600 : _rose600;

    return Opacity(
      opacity: item.isReversed ? 0.65 : 1.0,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: border),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: () => _openItemDetailsSheet(item),
            borderRadius: BorderRadius.circular(14),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(width: 4, color: accent),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(13),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    item.expenseCategoryName,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _indigo600.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    item.registerLabel,
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: _indigo600,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                if (item.isReversed)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _slate600.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Text(
                                      'Contre-passée',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: _slate600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.cleanDisplayTitle,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w800,
                                          color: isDark
                                              ? Colors.white
                                              : _slate900,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${DateFormat('dd/MM/yyyy HH:mm').format(item.timestamp.toLocal())} • Par : ${item.driverName}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: Color(0xFF64748B),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '-${formatCurrency(item.amount)}',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w900,
                                    color: accent,
                                    decoration: item.isReversed
                                        ? TextDecoration.lineThrough
                                        : null,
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
        ),
      ),
    );
  }
}

class _AddExpenseSheet extends StatefulWidget {
  final List<ExpenseCategoryOption> categories;
  final List<ExpenseRegisterOption> openRegisters;
  final ExpensesService expensesService;

  const _AddExpenseSheet({
    required this.categories,
    required this.openRegisters,
    required this.expensesService,
  });

  @override
  State<_AddExpenseSheet> createState() => _AddExpenseSheetState();
}

class _AddExpenseSheetState extends State<_AddExpenseSheet> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _crimson600 = Color(0xFFDC2626);

  late final TextEditingController _titleController;
  late final TextEditingController _amountController;

  String? _selectedCategoryId;
  String? _selectedRegisterId;
  bool _submitting = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController();
    _amountController = TextEditingController();
    if (widget.categories.isNotEmpty) {
      _selectedCategoryId = widget.categories.first.id;
    }
    if (widget.openRegisters.isNotEmpty) {
      _selectedRegisterId = widget.openRegisters.first.id;
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  ExpenseRegisterOption? get _selectedRegister {
    for (final r in widget.openRegisters) {
      if (r.id == _selectedRegisterId) return r;
    }
    return null;
  }

  Future<void> _submit() async {
    final String cleanTitle = _titleController.text.trim();
    final double? amount = double.tryParse(
      _amountController.text.trim().replaceAll(',', '.'),
    );

    if (amount == null || amount <= 0) {
      setState(() => _inlineError = 'Le montant doit être supérieur à zéro.');
      return;
    }

    final reg = _selectedRegister;
    if (reg == null) {
      setState(
        () => _inlineError = 'Veuillez sélectionner une caisse ouverte.',
      );
      return;
    }
    if (amount > reg.currentBalance) {
      setState(
        () => _inlineError =
            'Solde caisse insuffisant (${formatCurrency(reg.currentBalance)} disponibles).',
      );
      return;
    }

    setState(() {
      _submitting = true;
      _inlineError = null;
    });

    try {
      await widget.expensesService.logExpense(
        amount,
        cleanTitle,
        expenseCategoryId: _selectedCategoryId,
        registerId: _selectedRegisterId,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _inlineError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF161B22) : Colors.white;
    final reg = _selectedRegister;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Nouvelle Dépense',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : _slate900,
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _selectedCategoryId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Catégorie',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                items: widget.categories
                    .map(
                      (c) => DropdownMenuItem(
                        value: c.id,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) => setState(() {
                  _selectedCategoryId = v;
                  _inlineError = null;
                }),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedRegisterId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Caisse débitée',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                items: widget.openRegisters
                    .map(
                      (r) => DropdownMenuItem(
                        value: r.id,
                        child: Text(r.label, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) => setState(() {
                  _selectedRegisterId = v;
                  _inlineError = null;
                }),
              ),
              if (reg != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Solde disponible : ${formatCurrency(reg.currentBalance)}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: _indigo600,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _amountController,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Montant (DA)',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onChanged: (_) => setState(() => _inlineError = null),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _titleController,
                decoration: InputDecoration(
                  labelText: 'Libellé / Motif (optionnel)',
                  hintText: 'Ex: Facture Sonelgaz, Carburant...',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onChanged: (_) => setState(() => _inlineError = null),
              ),
              if (_inlineError != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Text(
                    _inlineError!,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _crimson600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _submitting
                          ? null
                          : () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Annuler'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _indigo600,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'Valider la Dépense',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExpenseDetailsSheet extends StatefulWidget {
  final ExpenseWorkspaceItem item;
  final List<ExpenseRegisterOption> openRegisters;
  final ExpensesService expensesService;

  const _ExpenseDetailsSheet({
    required this.item,
    required this.openRegisters,
    required this.expensesService,
  });

  @override
  State<_ExpenseDetailsSheet> createState() => _ExpenseDetailsSheetState();
}

class _ExpenseDetailsSheetState extends State<_ExpenseDetailsSheet> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _crimson600 = Color(0xFFDC2626);
  static const Color _rose600 = Color(0xFFE11D48);

  late final TextEditingController _reasonController;
  bool _reversing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _reasonController = TextEditingController();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _confirmReversal() async {
    setState(() {
      _reversing = true;
      _error = null;
    });

    try {
      await widget.expensesService.reverseExpense(
        cashTxId: widget.item.id,
        reason: _reasonController.text.trim().isEmpty
            ? 'Annulation Admin'
            : _reasonController.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _reversing = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF161B22) : Colors.white;
    final item = widget.item;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.docRef,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: _rose600,
                          ),
                        ),
                        Text(
                          item.cleanDisplayTitle,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: isDark ? Colors.white : _slate900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '-${formatCurrency(item.amount)}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: _rose600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _infoRow('Catégorie', item.expenseCategoryName),
              _infoRow('Caisse', item.registerLabel),
              _infoRow('Opérateur', item.driverName),
              _infoRow(
                'Date',
                DateFormat('dd/MM/yyyy HH:mm').format(item.timestamp.toLocal()),
              ),
              if (item.isReversed) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    item.reversalTitle ?? 'Dépense déjà contre-passée.',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF475569),
                    ),
                  ),
                ),
              ] else ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _reasonController,
                  decoration: InputDecoration(
                    labelText: 'Motif de contre-passation (optionnel)',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: const TextStyle(
                      color: _crimson600,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _reversing ? null : _confirmReversal,
                    icon: _reversing
                        ? const SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.undo_rounded, size: 18),
                    label: const Text(
                      'Contre-passer / Annuler la dépense',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _crimson600,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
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
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
          ),
          Text(
            value,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
