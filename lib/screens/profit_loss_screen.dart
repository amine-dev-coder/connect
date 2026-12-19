import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/admin_dashboard_service.dart';
import '../services/executive_pdf_service.dart';
import '../services/financial_service.dart';
import '../services/storage_service.dart';
import '../utils/date_logic.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

enum Timeframe { today, thisWeek, thisMonth, thisYear, allTime, custom }

class ProfitLossScreen extends StatefulWidget {
  final Timeframe initialTimeframe;
  final DateTimeRange? initialCustomRange;

  const ProfitLossScreen({
    super.key,
    this.initialTimeframe = Timeframe.thisMonth,
    this.initialCustomRange,
  });

  @override
  State<ProfitLossScreen> createState() => _ProfitLossScreenState();
}

class _ProfitLossScreenState extends State<ProfitLossScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  final FinancialService _financialService = FinancialService();
  final AdminDashboardService _dashboardService = AdminDashboardService();
  late Timeframe _selectedTimeframe;
  bool _isAuthorizedAdmin = false;
  ProfitLossReport? _report;
  AdminDashboardWorkspace _workspace = const AdminDashboardWorkspace();
  late DateTime _currentStartDate;
  late DateTime _currentEndDate;
  bool _isLoading = true;
  bool _isExportingPdf = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedTimeframe = (widget.initialTimeframe == Timeframe.custom &&
            widget.initialCustomRange == null)
        ? Timeframe.thisMonth
        : widget.initialTimeframe;
    _checkRoleAndLoad();
  }

  void _checkRoleAndLoad() {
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

  String get _periodCode {
    switch (_selectedTimeframe) {
      case Timeframe.today:
        return 'today';
      case Timeframe.thisWeek:
        return 'week';
      case Timeframe.thisMonth:
        return 'month';
      case Timeframe.thisYear:
        return 'year';
      case Timeframe.custom:
        return 'custom';
      case Timeframe.allTime:
        return 'all';
    }
  }

  Future<void> _loadData() async {
    if (!_isAuthorizedAdmin) return;
    setState(() {
      _isLoading = _report == null;
      _error = null;
    });

    try {
      final range = DateLogic.getRangeForPeriod(
        _periodCode,
        customStart: widget.initialCustomRange?.start,
        customEnd: widget.initialCustomRange?.end,
      );
      final startDate = range['start'] ?? DateTime(2000, 1, 1);
      final endDate = range['end'] ?? DateLogic.dzNow();
      _currentStartDate = startDate;
      _currentEndDate = endDate;

      final cached = await _financialService.getCachedProfitAndLoss(
        startDate,
        endDate,
      );
      final cachedWs =
          await _dashboardService.getCachedWorkspace(startDate, endDate);
      if (cached != null && mounted) {
        setState(() {
          _report = cached;
          if (cachedWs != null) _workspace = cachedWs;
          _isLoading = false;
        });
      }

      final results = await Future.wait<dynamic>([
        _financialService.getProfitAndLoss(startDate, endDate),
        _dashboardService
            .getWorkspace(startDate, endDate)
            .catchError((_) => _workspace),
      ]);
      final report = results[0] as ProfitLossReport;
      final ws = results[1] as AdminDashboardWorkspace;
      if (mounted) {
        setState(() {
          _report = report;
          _workspace = ws;
          _isLoading = false;
          _error = null;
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

  String _getTimeframeLabel(Timeframe timeframe) {
    switch (timeframe) {
      case Timeframe.today:
        return 'Aujourd\'hui';
      case Timeframe.thisWeek:
        return 'Cette semaine';
      case Timeframe.thisMonth:
        return 'Ce mois';
      case Timeframe.thisYear:
        return 'Cette année';
      case Timeframe.allTime:
        return 'Tout';
      case Timeframe.custom:
        return 'Personnalisé';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(
          title: const Text('Compte de Résultat (P&L)'),
          backgroundColor: isDark ? _slate900 : Colors.white,
          foregroundColor: isDark ? Colors.white : _slate900,
          elevation: 0,
        ),
        body: const Center(
          child: Text(
            'Accès réservé à l\'administrateur',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: const Text(
          'Compte de Résultat (P&L)',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        scrolledUnderElevation: 1,
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadData,
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: true, onReconnect: _loadData),
          _buildFilterBar(isDark),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : (_error != null && _report == null)
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: _crimson600,
                                size: 42,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Erreur : $_error',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: _crimson600),
                              ),
                              const SizedBox(height: 14),
                              ElevatedButton.icon(
                                onPressed: _loadData,
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Réessayer'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _slate900,
                                  foregroundColor: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _report == null
                        ? const Center(child: Text('Aucune donnée.'))
                        : RefreshIndicator(
                            onRefresh: _loadData,
                            child: SingleChildScrollView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildExecutiveHeader(_report!),
                                  const SizedBox(height: 14),
                                  _buildRevenueSection(_report!.revenue, isDark),
                                  _buildCogsSection(
                                    _report!.cogs,
                                    _report!.summary.grossProfit,
                                    isDark,
                                  ),
                                  _buildExpensesSection(
                                    _report!.expenses,
                                    isDark,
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

  Widget _buildFilterBar(bool isDark) {
    final visible = Timeframe.values.where(
      (tf) => tf != Timeframe.custom || widget.initialCustomRange != null,
    );
    return Container(
      color: isDark ? _slate900 : Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: visible.map((tf) {
            final isSelected = _selectedTimeframe == tf;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(_getTimeframeLabel(tf)),
                selected: isSelected,
                showCheckmark: false,
                selectedColor: _slate900,
                backgroundColor: isDark ? _slate800 : const Color(0xFFF1F5F9),
                labelStyle: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                  color: isSelected
                      ? Colors.white
                      : (isDark ? Colors.white70 : const Color(0xFF475569)),
                ),
                onSelected: (_) {
                  if (_selectedTimeframe == tf) return;
                  setState(() => _selectedTimeframe = tf);
                  _loadData();
                },
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                side: BorderSide.none,
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Future<void> _exportExecutivePdf() async {
    final report = _report;
    if (report == null || _isExportingPdf) return;
    setState(() => _isExportingPdf = true);

    try {
      AdminDashboardWorkspace ws = _workspace;
      try {
        ws = await _dashboardService.getWorkspace(
          _currentStartDate,
          _currentEndDate,
        );
      } catch (_) {}

      final file = await ExecutivePdfService.generateProfitLossExecutivePdf(
        report: report,
        workspace: ws,
        periodLabel: _getTimeframeLabel(_selectedTimeframe),
        startDate: _currentStartDate,
        endDate: _currentEndDate,
      );
      if (!mounted) return;
      await Share.shareXFiles(
        [XFile(file.path)],
        text:
            'Rapport Financier Exécutif (${_getTimeframeLabel(_selectedTimeframe)})',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur export PDF : $e'),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingPdf = false);
    }
  }

  Widget _buildExecutiveHeader(ProfitLossReport report) {
    final netProfit = report.summary.netProfit;
    final isProfit = netProfit >= 0;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [_slate900, _slate800],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'RÉSULTAT NET EXPLOITATION (FIFO)',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ),
              Material(
                color: _indigo600,
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  onTap: _isExportingPdf ? null : _exportExecutivePdf,
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isExportingPdf)
                          const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        else
                          const Icon(
                            Icons.picture_as_pdf_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                        const SizedBox(width: 5),
                        const Text(
                          'Exporter PDF',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (report.isFromCache ? _amber600 : _emerald600)
                      .withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  report.isFromCache ? 'Cache' : 'Synchronisé',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: report.isFromCache
                        ? const Color(0xFFFBBF24)
                        : const Color(0xFF34D399),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            formatCurrency(netProfit),
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: isProfit
                  ? const Color(0xFF34D399)
                  : const Color(0xFFFCA5A5),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHeaderStat(
                  'Ventes nettes',
                  formatCurrency(report.revenue.netSales),
                  Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderStat(
                  'Marge brute',
                  formatCurrency(report.summary.grossProfit),
                  report.summary.grossProfit >= 0
                      ? const Color(0xFF34D399)
                      : const Color(0xFFFCA5A5),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildHeaderStat(
                  'Charges',
                  formatCurrency(report.expenses.totalExpenses),
                  const Color(0xFFFCA5A5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderStat(String label, String val, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
            style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              val,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard({
    required String title,
    required IconData icon,
    required List<Widget> children,
    required Color accent,
    required bool isDark,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(14)),
            ),
            child: Row(
              children: [
                Icon(icon, color: accent, size: 19),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(15),
            child: Column(children: children),
          ),
        ],
      ),
    );
  }

  Widget _buildLineItem(
    String label,
    double amount, {
    required bool isDark,
    bool isTotal = false,
    bool isNegative = false,
  }) {
    final textColor = isDark ? Colors.white : _slate900;
    final subColor = isDark ? Colors.white70 : const Color(0xFF475569);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: isTotal ? 14.5 : 13,
                fontWeight: isTotal ? FontWeight.w800 : FontWeight.w500,
                color: isTotal ? textColor : subColor,
              ),
            ),
          ),
          Text(
            isNegative ? '-${formatCurrency(amount)}' : formatCurrency(amount),
            style: TextStyle(
              fontSize: isTotal ? 15 : 13.5,
              fontWeight: isTotal ? FontWeight.w800 : FontWeight.w600,
              color: isNegative ? _crimson600 : textColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDivider(bool isDark) {
    return Divider(
      height: 16,
      color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
    );
  }

  Widget _buildRevenueSection(RevenueData data, bool isDark) {
    return _buildSectionCard(
      title: 'Revenus & Chiffre d\'Affaires',
      icon: Icons.trending_up_rounded,
      accent: _emerald600,
      isDark: isDark,
      children: [
        _buildLineItem('Ventes brutes', data.grossSales, isDark: isDark),
        if (data.salesReturns > 0)
          _buildLineItem(
            'Avoirs clients (retours)',
            data.salesReturns,
            isDark: isDark,
            isNegative: true,
          ),
        _buildLineItem(
          'Ventes nettes',
          data.netSales,
          isDark: isDark,
          isTotal: true,
        ),
        _buildDivider(isDark),
        if (data.customerReturnFees > 0)
          _buildLineItem(
            'Frais / écarts retours clients',
            data.customerReturnFees,
            isDark: isDark,
          ),
        if (data.inventoryGains > 0)
          _buildLineItem(
            'Surplus d\'inventaire (+)',
            data.inventoryGains,
            isDark: isDark,
          ),
        if (data.otherIncome > 0)
          _buildLineItem('Autres revenus', data.otherIncome, isDark: isDark),
        _buildLineItem(
          'Total revenus',
          data.totalRevenue,
          isDark: isDark,
          isTotal: true,
        ),
      ],
    );
  }

  Widget _buildCogsSection(CogsData data, double grossProfit, bool isDark) {
    return _buildSectionCard(
      title: 'Coût des Marchandises Vendues (FIFO)',
      icon: Icons.inventory_2_outlined,
      accent: _indigo600,
      isDark: isDark,
      children: [
        _buildLineItem('Coût brut FIFO', data.grossCogs, isDark: isDark),
        if (data.returnsCogs > 0)
          _buildLineItem(
            'Coût retourné en stock',
            data.returnsCogs,
            isDark: isDark,
            isNegative: true,
          ),
        if (data.cogsVariance != 0)
          _buildLineItem(
            'Ajustement écart FIFO',
            data.cogsVariance,
            isDark: isDark,
          ),
        _buildDivider(isDark),
        _buildLineItem(
          'Coût net FIFO',
          data.netCogs,
          isDark: isDark,
          isTotal: true,
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: (grossProfit >= 0 ? _emerald600 : _crimson600)
                .withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Marge Brute FIFO',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: grossProfit >= 0 ? _emerald600 : _crimson600,
                ),
              ),
              Text(
                formatCurrency(grossProfit),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: grossProfit >= 0 ? _emerald600 : _crimson600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildExpensesSection(ExpensesData data, bool isDark) {
    return _buildSectionCard(
      title: 'Charges & Pertes',
      icon: Icons.receipt_long_outlined,
      accent: _crimson600,
      isDark: isDark,
      children: [
        _buildLineItem(
          'Dépenses d\'exploitation',
          data.operatingExpenses,
          isDark: isDark,
        ),
        _buildLineItem(
          'Pertes d\'inventaire (-)',
          data.inventoryLosses,
          isDark: isDark,
        ),
        _buildLineItem(
          'Écarts retours fournisseurs',
          data.supplierReturnVariances,
          isDark: isDark,
        ),
        _buildDivider(isDark),
        _buildLineItem(
          'Total des charges',
          data.totalExpenses,
          isDark: isDark,
          isTotal: true,
        ),
      ],
    );
  }
}
