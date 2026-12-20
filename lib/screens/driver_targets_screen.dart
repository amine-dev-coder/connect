import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../services/kpi_target_service.dart';
import '../services/sync_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class DriverTargetsScreen extends StatefulWidget {
  const DriverTargetsScreen({super.key});

  @override
  State<DriverTargetsScreen> createState() => _DriverTargetsScreenState();
}

class _DriverTargetsScreenState extends State<DriverTargetsScreen> {
  final KpiTargetService _kpiService = KpiTargetService();
  DriverKpiProgress? _progress;
  bool _isLoading = true;
  String? _error;
  RealtimeChannel? _rtChannel;
  StreamSubscription? _syncSub;

  @override
  void initState() {
    super.initState();
    _loadProgress();
    _setupListeners();
  }

  void _setupListeners() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid != null) {
      _rtChannel = _kpiService.subscribeToDriverTargets(uid, _loadProgress);
    }
    _syncSub = SyncService().syncStream.listen((_) {
      _loadProgress();
    });
  }

  @override
  void dispose() {
    _rtChannel?.unsubscribe();
    _syncSub?.cancel();
    super.dispose();
  }

  Future<void> _loadProgress() async {
    try {
      final data = await _kpiService.getDriverProgress();
      if (mounted) {
        setState(() {
          _progress = data;
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  static const List<String> _frMonths = [
    'Janvier', 'Février', 'Mars', 'Avril', 'Mai', 'Juin',
    'Juillet', 'Août', 'Septembre', 'Octobre', 'Novembre', 'Décembre'
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.myTargets),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadProgress,
            tooltip: l10n.refreshData,
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadProgress),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text('${l10n.error}: $_error'))
                    : _progress == null || !_progress!.hasAnyTarget
                        ? _buildEmptyState(l10n)
                        : RefreshIndicator(
                            onRefresh: _loadProgress,
                            child: ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                if (_progress!.hasPendingSync ||
                                    _progress!.isFromCache)
                                  _buildStatusChips(l10n, _progress!),
                                if (_progress!.activeException != null) ...[
                                  _buildChallengeBanner(
                                    l10n,
                                    _progress!.activeException!,
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                if (_progress!.revenue.hasMonthTarget ||
                                    _progress!.revenue.monthActual > 0)
                                  _buildMetricCard(
                                    title: l10n.monthlyRevenueTarget,
                                    metric: _progress!.revenue,
                                    daysRemaining: _progress!.daysRemaining,
                                    accentColor: const Color(0xFF2563EB),
                                    icon: Icons.trending_up,
                                    l10n: l10n,
                                  ),
                                if (_progress!.collections.hasMonthTarget ||
                                    _progress!.collections.monthActual > 0) ...[
                                  const SizedBox(height: 16),
                                  _buildMetricCard(
                                    title: l10n.monthlyCollectionsTarget,
                                    metric: _progress!.collections,
                                    daysRemaining: _progress!.daysRemaining,
                                    accentColor: const Color(0xFF059669),
                                    icon: Icons.payments_outlined,
                                    l10n: l10n,
                                  ),
                                ],
                                const SizedBox(height: 24),
                                Text(
                                  '${l10n.annualBreakdown} (${_progress!.year})',
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ..._progress!.monthlyBreakdown
                                    .where((m) =>
                                        m.revenueTarget > 0 ||
                                        m.collectionsTarget > 0 ||
                                        m.revenueActual > 0 ||
                                        m.collectionsActual > 0 ||
                                        m.monthNum ==
                                            _progress!.asOfDate.month)
                                    .map((m) => _buildMonthlyHistoryTile(m, l10n)),
                              ],
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(AppLocalizations l10n) {
    return RefreshIndicator(
      onRefresh: _loadProgress,
      child: ListView(
        padding: const EdgeInsets.all(32),
        children: [
          const SizedBox(height: 60),
          Icon(Icons.track_changes_outlined, size: 72, color: Colors.grey.shade400),
          const SizedBox(height: 16),
          Text(
            l10n.myTargets,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.noTargetsAssignedYet,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusChips(AppLocalizations l10n, DriverKpiProgress prog) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (prog.hasPendingSync)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.amber.shade300),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sync, size: 15, color: Colors.amber.shade900),
                  const SizedBox(width: 6),
                  Text(
                    '${l10n.pendingSyncLabel} (${prog.pendingSyncCount})',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ],
              ),
            ),
          if (prog.isFromCache)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.grey.shade200,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.cloud_off, size: 15, color: Colors.grey.shade700),
                  const SizedBox(width: 6),
                  Text(
                    l10n.offlineCachedLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade800,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildChallengeBanner(AppLocalizations l10n, DriverActiveChallenge challenge) {
    final title = challenge.metricType == 'Collections'
        ? l10n.monthlyCollectionsTarget
        : l10n.monthlyRevenueTarget;
    final dateRange =
        '${challenge.startDate.day.toString().padLeft(2, '0')}/${challenge.startDate.month.toString().padLeft(2, '0')} → ${challenge.endDate.day.toString().padLeft(2, '0')}/${challenge.endDate.month.toString().padLeft(2, '0')}';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.bolt, color: Colors.amberAccent, size: 22),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${l10n.activeChallenge} • $dateRange',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${challenge.percent.toStringAsFixed(1)}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '$title : ${formatCurrency(challenge.actualValue)} / ${formatCurrency(challenge.targetValue)}',
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: challenge.progressClamped,
              minHeight: 8,
              backgroundColor: Colors.white.withValues(alpha: 0.25),
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.amberAccent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard({
    required String title,
    required DriverMetricProgress metric,
    required int daysRemaining,
    required Color accentColor,
    required IconData icon,
    required AppLocalizations l10n,
  }) {
    final isAhead = metric.hasTodayTarget && metric.todayActual >= metric.todayTarget;
    final paceColor = isAhead ? const Color(0xFF059669) : const Color(0xFFD97706);

    return Card(
      elevation: 1.5,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: accentColor.withValues(alpha: 0.12),
                  child: Icon(icon, color: accentColor, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                if (metric.hasMonthTarget) ...[
                  () {
                    final achieved = metric.monthActual >= metric.monthTarget;
                    final badgeBg = achieved
                        ? const Color(0xFFDCFCE7)
                        : accentColor.withValues(alpha: 0.12);
                    final badgeFg = achieved ? const Color(0xFF15803D) : accentColor;
                    final badgeText = achieved
                        ? '${l10n.goalAchievedLabel} (${metric.monthPercent >= 200 ? '100%+' : '${metric.monthPercent.toStringAsFixed(1)}%'})'
                        : '${metric.monthPercent.toStringAsFixed(1)}%';
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        badgeText,
                        style: TextStyle(
                          color: badgeFg,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    );
                  }(),
                ],
              ],
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(
                    formatCurrency(metric.monthActual),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: accentColor,
                    ),
                  ),
                ),
                if (metric.hasMonthTarget)
                  Text(
                    '/ ${formatCurrency(metric.monthTarget)}',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade600,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
            if (metric.hasMonthTarget) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: metric.monthProgressClamped,
                  minHeight: 10,
                  backgroundColor: Colors.grey.shade200,
                  valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                ),
              ),
              const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      metric.monthActual >= metric.monthTarget
                          ? '${l10n.surplusLabel}: +${formatCurrency(metric.monthActual - metric.monthTarget)}'
                          : '${l10n.remainingToGoal}: ${formatCurrency(metric.remainingToGoal)}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: metric.monthActual >= metric.monthTarget
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: metric.monthActual >= metric.monthTarget
                            ? const Color(0xFF15803D)
                            : Colors.grey.shade700,
                      ),
                    ),
                    Text(
                      l10n.daysRemainingCount(daysRemaining),
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                    ),
                  ],
                ),
            ],
            const Divider(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.todayProgress,
                      style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatCurrency(metric.todayActual),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                if (metric.hasMonthTarget && metric.monthActual < metric.monthTarget)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        l10n.dailyPaceTarget,
                        style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Text(
                            formatCurrency(metric.requiredDailyPace(daysRemaining)),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: paceColor,
                            ),
                          ),
                          if (metric.hasTodayTarget) ...[
                            const SizedBox(width: 6),
                            Icon(
                              isAhead ? Icons.check_circle : Icons.schedule,
                              size: 16,
                              color: paceColor,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMonthlyHistoryTile(DriverMonthlyTargetRow row, AppLocalizations l10n) {
    final monthName = row.monthNum >= 1 && row.monthNum <= 12
        ? _frMonths[row.monthNum - 1]
        : 'M${row.monthNum}';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(monthName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            if (row.revenueTarget > 0 || row.revenueActual > 0) ...[
              const SizedBox(height: 6),
              _buildCompactRow(
                label: l10n.monthlyRevenueTarget,
                actual: row.revenueActual,
                target: row.revenueTarget,
                color: const Color(0xFF2563EB),
              ),
            ],
            if (row.collectionsTarget > 0 || row.collectionsActual > 0) ...[
              const SizedBox(height: 6),
              _buildCompactRow(
                label: l10n.monthlyCollectionsTarget,
                actual: row.collectionsActual,
                target: row.collectionsTarget,
                color: const Color(0xFF059669),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCompactRow({
    required String label,
    required double actual,
    required double target,
    required Color color,
  }) {
    final pct = target > 0 ? (actual / target) * 100.0 : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            Text(
              target > 0
                  ? '${formatCurrency(actual)} / ${formatCurrency(target)} (${pct.toStringAsFixed(0)}%)'
                  : formatCurrency(actual),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
            ),
          ],
        ),
        if (target > 0) ...[
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (actual / target).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: Colors.grey.shade200,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      ],
    );
  }
}
