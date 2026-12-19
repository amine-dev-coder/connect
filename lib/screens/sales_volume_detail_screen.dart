import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/sales_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/offline_banner.dart';
import 'order_details_screen.dart';

class SalesVolumeDetailScreen extends StatefulWidget {
  final String initialPeriod;
  final DateTimeRange? initialCustomRange;
  const SalesVolumeDetailScreen({
    super.key,
    this.initialPeriod = 'all',
    this.initialCustomRange,
  });

  @override
  State<SalesVolumeDetailScreen> createState() =>
      _SalesVolumeDetailScreenState();
}

class _SalesVolumeDetailScreenState extends State<SalesVolumeDetailScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _slate600 = Color(0xFF475569);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  static const int _pageSize = 30;

  final SalesService _salesService = SalesService();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  Timer? _searchDebounce;
  bool _isAuthorizedAdmin = false;
  late String _selectedPeriod;
  String _selectedCategory = 'all'; // 'all', 'sale', 'sale_return'
  bool _includeCancelled = false;
  String _searchQuery = '';

  SalesDetailSummary _summary = SalesDetailSummary.empty;
  List<SalesDetailItem> _items = [];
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
        _selectedCategory == 'all' &&
        _searchQuery.trim().isEmpty &&
        !_includeCancelled;

    if (canUseCache) {
      final cached = await _salesService.getCachedSalesDetailWorkspace(
        _selectedPeriod,
      );
      if (cached != null && mounted) {
        setState(() {
          _summary = cached.summary;
          _items = cached.items;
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
      final result = await _salesService.getSalesDetailWorkspace(
        period: _selectedPeriod,
        customStart: widget.initialCustomRange?.start,
        customEnd: widget.initialCustomRange?.end,
        category: _selectedCategory,
        search: _searchQuery,
        includeCancelled: _includeCancelled,
        page: 1,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _items = result.items;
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
      final result = await _salesService.getSalesDetailWorkspace(
        period: _selectedPeriod,
        customStart: widget.initialCustomRange?.start,
        customEnd: widget.initialCustomRange?.end,
        category: _selectedCategory,
        search: _searchQuery,
        includeCancelled: _includeCancelled,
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

  void _openItemDetails(SalesDetailItem item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OrderDetailsScreen(
          sale: {
            'id': item.id,
            'reference': item.docRef.replaceFirst('#', ''),
            'type': item.category,
            'customer_name': item.partyName,
            'total_amount': item.totalAmount,
            'amount_paid': item.amountPaid,
            'remaining_debt': item.remainingAmount,
            'created_at': item.createdAt.toIso8601String(),
            'notes': item.notes,
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAuthorizedAdmin) {
      return Scaffold(
        appBar: const BrandedAppBar(
          title: Text(
            'Détails des Ventes',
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
          'Détails des Ventes',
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
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: true,
            onReconnect: _loadFirstPage,
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadFirstPage,
              child: ListView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  _buildPeriodChips(isDark),
                  const SizedBox(height: 12),
                  _buildExecutiveHeader(),
                  const SizedBox(height: 14),
                  _buildSearchAndFilters(isDark),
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
                    ..._items.map((item) => _buildTransactionCard(item, isDark)),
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
                'CHIFFRE D\'AFFAIRES NET (ACTIF)',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 10.5,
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
            formatCurrency(s.netSales),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '${s.salesCount} vente(s) • ${s.returnsCount} avoir(s) actif(s)',
            style: const TextStyle(color: Colors.white60, fontSize: 11.5),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHeaderPill('Ventes brutes', formatCurrency(s.grossSales)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Avoirs actifs',
                  s.returns > 0 ? '-${formatCurrency(s.returns)}' : '0,00 DA',
                  highlightColor:
                      s.returns > 0 ? const Color(0xFFFCA5A5) : Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Remises',
                  s.discounts > 0 ? '-${formatCurrency(s.discounts)}' : '0,00 DA',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _buildHeaderPill(
                  'Encaissé',
                  formatCurrency(s.collected),
                  highlightColor: const Color(0xFF6EE7B7),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Crédit client',
                  formatCurrency(s.credit),
                  highlightColor:
                      s.credit > 0 ? const Color(0xFFFCD34D) : Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderPill(
                  'Marge FIFO',
                  formatCurrency(s.grossMargin),
                  highlightColor: s.grossMargin >= 0
                      ? const Color(0xFFA5B4FC)
                      : const Color(0xFFFCA5A5),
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

  Widget _buildSearchAndFilters(bool isDark) {
    return Column(
      children: [
        TextField(
          controller: _searchController,
          onChanged: _onSearchChanged,
          decoration: InputDecoration(
            hintText: 'Rechercher client, vendeur, #FAC ou #AVR...',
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
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 34,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _buildCategoryChip('Toutes ($_totalCount)', 'all', _indigo600, isDark),
                    const SizedBox(width: 6),
                    _buildCategoryChip('Ventes (#FAC)', 'sale', _indigo600, isDark),
                    const SizedBox(width: 6),
                    _buildCategoryChip('Avoirs (#AVR)', 'sale_return', _crimson600, isDark),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            FilterChip(
              label: Text(
                'Annulées (${_summary.cancelledCount})',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: _includeCancelled
                      ? Colors.white
                      : (isDark ? Colors.white70 : _slate600),
                ),
              ),
              selected: _includeCancelled,
              selectedColor: _slate600,
              backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
              onSelected: (v) {
                setState(() => _includeCancelled = v);
                _loadFirstPage();
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCategoryChip(
    String label,
    String code,
    Color activeColor,
    bool isDark,
  ) {
    final selected = _selectedCategory == code;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) {
        if (_selectedCategory != code) {
          setState(() => _selectedCategory = code);
          _loadFirstPage();
        }
      },
      selectedColor: activeColor,
      backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
      side: BorderSide(
        color: selected
            ? activeColor
            : (isDark ? Colors.white12 : const Color(0xFFE2E8F0)),
      ),
      labelStyle: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        color: selected
            ? Colors.white
            : (isDark ? Colors.white70 : _slate800),
      ),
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
          Icon(Icons.receipt_long_outlined,
              size: 48, color: Colors.grey.shade400),
          const SizedBox(height: 10),
          Text(
            'Aucune opération pour cette sélection',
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

  Widget _buildTransactionCard(SalesDetailItem item, bool isDark) {
    final bg = isDark ? const Color(0xFF161B22) : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final Color accent = item.isCancelled
        ? _slate600
        : (item.isReturn ? _crimson600 : _indigo600);

    final String statusText;
    final Color statusColor;
    if (item.isCancelled) {
      statusText = 'Annulée';
      statusColor = _slate600;
    } else if (item.isReturn) {
      statusText = item.amountPaid > 0 ? 'Remboursé' : 'Sur Dette';
      statusColor = _crimson600;
    } else if (item.remainingAmount <= 0.01) {
      statusText = 'Payée';
      statusColor = _emerald600;
    } else if (item.amountPaid > 0) {
      statusText = 'Partielle';
      statusColor = _amber600;
    } else {
      statusText = 'Crédit';
      statusColor = _crimson600;
    }

    return Opacity(
      opacity: item.isCancelled ? 0.65 : 1.0,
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
            onTap: () => _openItemDetails(item),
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
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    item.docRef,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  item.isReturn ? 'Avoir Client' : 'Vente',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: accent,
                                  ),
                                ),
                                const Spacer(),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: statusColor.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    statusText,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: statusColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.partyName,
                                        maxLines: 1,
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
                                        '${DateFormat('dd/MM/yyyy HH:mm').format(item.createdAt.toLocal())} • Par : ${item.createdByName ?? 'Système'}',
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
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '${item.signedNetAmount >= 0 ? '' : ''}${formatCurrency(item.signedNetAmount)}',
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w900,
                                        color: accent,
                                        decoration: item.isCancelled
                                            ? TextDecoration.lineThrough
                                            : null,
                                      ),
                                    ),
                                    if (!item.isReturn && item.discount > 0.01)
                                      Text(
                                        formatCurrency(item.grossAmount),
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          color: Color(0xFF94A3B8),
                                          decoration:
                                              TextDecoration.lineThrough,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            if (!item.isCancelled &&
                                (item.remainingAmount > 0.01 ||
                                    item.notes != null &&
                                        item.notes!.trim().isNotEmpty)) ...[
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  if (item.notes != null &&
                                      item.notes!.trim().isNotEmpty)
                                    Expanded(
                                      child: Text(
                                        item.notes!.trim(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontStyle: FontStyle.italic,
                                          color: Color(0xFF64748B),
                                        ),
                                      ),
                                    ),
                                  if (item.remainingAmount > 0.01) ...[
                                    if (item.notes != null &&
                                        item.notes!.trim().isNotEmpty)
                                      const SizedBox(width: 8),
                                    Text(
                                      'Reste : ${formatCurrency(item.remainingAmount)}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: _crimson600,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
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
