import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/admin_audit_service.dart';
import '../services/storage_service.dart';
import '../widgets/offline_banner.dart';

class AdminAuditBackupScreen extends StatefulWidget {
  const AdminAuditBackupScreen({super.key});

  @override
  State<AdminAuditBackupScreen> createState() => _AdminAuditBackupScreenState();
}

class _AdminAuditBackupScreenState extends State<AdminAuditBackupScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  final AdminAuditService _auditService = AdminAuditService();
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  bool _isAuthorizedAdmin = false;
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _showBackupTimeline = false;
  String? _error;

  String _source = 'all';
  String? _selectedOperatorId;
  String? _selectedAction;
  DateTimeRange? _dateRange;

  AdminAuditWorkspace _workspace = const AdminAuditWorkspace();
  final List<AuditLogEntry> _logs = [];
  int _page = 1;
  bool _hasMore = false;

  @override
  void initState() {
    super.initState();
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    if (role == 'admin') {
      _isAuthorizedAdmin = true;
      _loadWorkspace(reset: true);
    } else {
      _isAuthorizedAdmin = false;
      _isLoading = false;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _formatDzDateTime(DateTime? dt) {
    if (dt == null) return '-';
    final dz = dt.toUtc().add(const Duration(hours: 1));
    return DateFormat('dd/MM/yyyy HH:mm').format(dz);
  }

  String _humanActionLabel(String action) {
    switch (action) {
      case 'STOCK_ADJUSTMENT':
        return 'Ajustement Stock';
      case 'CANCEL_STOCK_ADJUSTMENT':
        return 'Annulation Ajust.';
      case 'AVOIR_SETTLEMENT':
        return 'Imputation Avoir';
      case 'AVOIR_SETTLEMENT_REVERSAL':
        return 'Extourne Avoir';
      case 'VALIDATE_AVOIR':
        return 'Validation Avoir';
      case 'RETURNED_TO_BROUILLON':
        return 'Retour Brouillon';
      case 'CONVERTED_TO_SALE':
        return 'Conversion Vente';
      case 'CANCEL_RETURN':
        return 'Annulation Retour';
      case 'EXPENSE_LOGGED':
        return 'Dépense Caisse';
      case 'REOPEN_REGISTER':
        return 'Réouverture Caisse';
      case 'STRICT_CLOSE_REGISTER':
        return 'Clôture Livreur';
      case 'ADMIN_EXCEPTIONAL_CLOSURE':
        return 'Clôture Exceptionnelle';
      case 'STAFF_ROLE_OR_STATUS_UPDATED':
        return 'Gestion Équipe';
      case 'DATA_REPAIR':
        return 'Réparation Données';
      case 'FIFO_ALLOCATION':
        return 'Allocation FIFO';
      case 'CREATED':
        return 'Création';
      case 'UPDATED':
        return 'Mise à jour';
      default:
        return action;
    }
  }

  Color _actionAccent(AuditLogEntry entry) {
    final a = entry.actionType.toUpperCase();
    if (a.contains('CANCEL') || a.contains('REVERSAL')) return _crimson600;
    if (a.contains('CLOSE') || a.contains('EXPENSE')) return _amber600;
    if (entry.source == 'cash_registers') return _amber600;
    if (a.contains('STOCK') || a.contains('FIFO')) return _indigo600;
    return _emerald600;
  }

  Future<void> _loadWorkspace({bool reset = true}) async {
    if (!_isAuthorizedAdmin) return;
    if (reset) {
      setState(() {
        _page = 1;
        _isLoading = _logs.isEmpty && _workspace.logs.isEmpty;
        _error = null;
      });
    } else {
      if (_isLoadingMore || !_hasMore) return;
      setState(() => _isLoadingMore = true);
    }

    try {
      if (reset && _logs.isEmpty) {
        final cached = await _auditService.getCachedWorkspace();
        if (cached != null && mounted) {
          setState(() {
            _workspace = cached;
            _logs
              ..clear()
              ..addAll(cached.logs);
            _hasMore = cached.hasMore;
            _isLoading = false;
          });
        }
      }

      final targetPage = reset ? 1 : _page + 1;
      final res = await _auditService.getWorkspace(
        source: _source,
        action: _selectedAction,
        operatorId: _selectedOperatorId,
        startDate: _dateRange?.start,
        endDate: _dateRange?.end,
        search: _searchCtrl.text,
        page: targetPage,
      );

      if (!mounted) return;
      setState(() {
        _workspace = res;
        if (reset) {
          _logs
            ..clear()
            ..addAll(res.logs);
        } else {
          _logs.addAll(res.logs);
        }
        _page = res.page;
        _hasMore = res.hasMore;
        _isLoading = false;
        _isLoadingMore = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _dateRange,
      locale: const Locale('fr'),
    );
    if (picked != null && mounted) {
      setState(() => _dateRange = picked);
      _loadWorkspace(reset: true);
    }
  }

  void _showLogDetailsModal(AuditLogEntry entry, bool isDark) {
    final prettyJson = const JsonEncoder.withIndent('  ').convert(entry.metadata);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? _slate900 : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          16,
          18,
          24 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${entry.docRef} — ${_humanActionLabel(entry.actionType)}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: isDark ? Colors.white : _slate900,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Opérateur : ${entry.operatorName} • ${_formatDzDateTime(entry.occurredAt)}',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : const Color(0xFF64748B),
              ),
            ),
            if (entry.oldStatus != null || entry.newStatus != null) ...[
              const SizedBox(height: 8),
              Text(
                'Transition : ${entry.oldStatus ?? '-'} -> ${entry.newStatus ?? '-'}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white : _slate800,
                ),
              ),
            ],
            if (entry.reason != null && entry.reason!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Motif : ${entry.reason}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: isDark ? Colors.white70 : _slate800,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'Détails techniques',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 240),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark ? _slate800 : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
                ),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  prettyJson,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    color: isDark ? Colors.white70 : _slate900,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(
          title: const Text('Audit & Sauvegardes'),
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
          'Audit & Sauvegardes',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        scrolledUnderElevation: 1,
        actions: [
          IconButton(
            tooltip: 'Dates',
            icon: Icon(
              Icons.date_range_rounded,
              color: _dateRange != null ? _indigo600 : null,
            ),
            onPressed: _pickDateRange,
          ),
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _loadWorkspace(reset: true),
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: true,
            onReconnect: () => _loadWorkspace(reset: true),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : (_error != null && _logs.isEmpty)
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: _crimson600,
                                size: 40,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                'Erreur : $_error',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: _crimson600),
                              ),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: () => _loadWorkspace(reset: true),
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
                    : RefreshIndicator(
                        onRefresh: () => _loadWorkspace(reset: true),
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                          children: [
                            _buildBackupHealthCard(isDark),
                            const SizedBox(height: 14),
                            _buildFilterPanel(isDark),
                            const SizedBox(height: 12),
                            _buildLogsHeader(isDark),
                            const SizedBox(height: 8),
                            if (_logs.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  color: isDark ? _slate900 : Colors.white,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: const Center(
                                  child: Text(
                                    'Aucune entrée d\'audit trouvée pour ces filtres.',
                                    style: TextStyle(color: Color(0xFF64748B)),
                                  ),
                                ),
                              )
                            else
                              ..._logs.map((entry) => _buildLogCard(entry, isDark)),
                            if (_hasMore) ...[
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _isLoadingMore
                                    ? null
                                    : () => _loadWorkspace(reset: false),
                                icon: _isLoadingMore
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.expand_more_rounded),
                                label: Text(
                                  _isLoadingMore
                                      ? 'Chargement...'
                                      : 'Charger plus (${_logs.length} / ${_workspace.totalCount})',
                                ),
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

  Widget _buildBackupHealthCard(bool isDark) {
    final bh = _workspace.backupHealth;
    final Color statusColor = bh.healthStatus == 'healthy'
        ? _emerald600
        : (bh.healthStatus == 'warning' ? _amber600 : _crimson600);
    final String statusText = bh.healthStatus == 'healthy'
        ? 'Sain'
        : (bh.healthStatus == 'warning' ? 'Attention' : 'Critique');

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
                  'SANTÉ DES SAUVEGARDES CLOUD',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            bh.healthMessage,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _healthStatPill(
                'Dernière OK',
                bh.ageHours != null
                    ? 'il y a ${bh.ageHours!.toStringAsFixed(1)} h'
                    : 'Aucune',
              ),
              const SizedBox(width: 8),
              _healthStatPill('Sauvegardes 30j', '${bh.totalBackups30d}'),
              const SizedBox(width: 8),
              _healthStatPill('Échecs 30j', '${bh.failedJobs30d}'),
            ],
          ),
          if (bh.latestCompleted?.backupFilename != null) ...[
            const SizedBox(height: 10),
            Text(
              'Fichier : ${bh.latestCompleted!.backupFilename}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                color: Color(0xFFCBD5E1),
              ),
            ),
          ],
          if (bh.recentJobs.isNotEmpty) ...[
            const SizedBox(height: 10),
            InkWell(
              onTap: () => setState(() => _showBackupTimeline = !_showBackupTimeline),
              child: Row(
                children: [
                  Text(
                    _showBackupTimeline
                        ? 'Masquer l\'historique des jobs'
                        : 'Voir les ${bh.recentJobs.length} derniers jobs',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFA5B4FC),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _showBackupTimeline
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: const Color(0xFFA5B4FC),
                  ),
                ],
              ),
            ),
            if (_showBackupTimeline) ...[
              const SizedBox(height: 8),
              ...bh.recentJobs.map((job) {
                final ok = job.status == 'completed';
                final failed = job.status == 'failed';
                final c = ok
                    ? const Color(0xFF34D399)
                    : (failed
                        ? const Color(0xFFFCA5A5)
                        : const Color(0xFFFBBF24));
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          ok
                              ? Icons.check_circle_outline_rounded
                              : (failed
                                  ? Icons.error_outline_rounded
                                  : Icons.hourglass_top_rounded),
                          color: c,
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${job.action == 'restore' ? 'Restauration' : 'Sauvegarde'} • ${job.status}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: c,
                                ),
                              ),
                              if (job.backupFilename != null)
                                Text(
                                  job.backupFilename!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    color: Color(0xFFCBD5E1),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Text(
                          _formatDzDateTime(job.createdAt),
                          style: const TextStyle(
                            fontSize: 10,
                            color: Color(0xFF94A3B8),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ],
      ),
    );
  }

  Widget _healthStatPill(String label, String val) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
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
            const SizedBox(height: 2),
            Text(
              val,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterPanel(bool isDark) {
    final surface = isDark ? _slate900 : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: 'Rechercher réf (#FAC, #AJU), opérateur, motif...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        _loadWorkspace(reset: true);
                      },
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              filled: true,
              fillColor: isDark ? _slate800 : const Color(0xFFF1F5F9),
            ),
            onChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(
                const Duration(milliseconds: 350),
                () => _loadWorkspace(reset: true),
              );
            },
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _sourceChip('all', 'Tout (${_workspace.totalCount})', isDark),
                const SizedBox(width: 6),
                _sourceChip(
                  'transactions',
                  'Transactions (${_workspace.txEventsCount})',
                  isDark,
                ),
                const SizedBox(width: 6),
                _sourceChip(
                  'cash_registers',
                  'Caisses (${_workspace.cashEventsCount})',
                  isDark,
                ),
                if (_dateRange != null) ...[
                  const SizedBox(width: 6),
                  InputChip(
                    label: Text(
                      '${DateFormat('dd/MM').format(_dateRange!.start)} - ${DateFormat('dd/MM').format(_dateRange!.end)}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    onDeleted: () {
                      setState(() => _dateRange = null);
                      _loadWorkspace(reset: true);
                    },
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String?>(
                  initialValue: _selectedOperatorId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Opérateur',
                    filled: true,
                    fillColor: isDark ? _slate800 : const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Tous', overflow: TextOverflow.ellipsis),
                    ),
                    ..._workspace.operators.map(
                      (op) => DropdownMenuItem<String?>(
                        value: op.id,
                        child: Text(op.name, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _selectedOperatorId = v);
                    _loadWorkspace(reset: true);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String?>(
                  initialValue: _selectedAction,
                  isExpanded: true,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Action',
                    filled: true,
                    fillColor: isDark ? _slate800 : const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Toutes', overflow: TextOverflow.ellipsis),
                    ),
                    ..._workspace.actionTypes.map(
                      (act) => DropdownMenuItem<String?>(
                        value: act,
                        child: Text(
                          _humanActionLabel(act),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _selectedAction = v);
                    _loadWorkspace(reset: true);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceChip(String code, String label, bool isDark) {
    final selected = _source == code;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: _slate900,
      backgroundColor: isDark ? _slate800 : const Color(0xFFF1F5F9),
      labelStyle: TextStyle(
        fontSize: 11.5,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
        color: selected
            ? Colors.white
            : (isDark ? Colors.white70 : const Color(0xFF475569)),
      ),
      side: BorderSide.none,
      onSelected: (_) {
        if (_source == code) return;
        setState(() => _source = code);
        _loadWorkspace(reset: true);
      },
    );
  }

  Widget _buildLogsHeader(bool isDark) {
    return Row(
      children: [
        Expanded(
          child: Text(
            'JOURNAL D\'AUDIT (${_workspace.totalCount})',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
              color: isDark ? Colors.white60 : const Color(0xFF64748B),
            ),
          ),
        ),
        if (_workspace.isFromCache)
          const Text(
            'Mode cache',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: _amber600,
            ),
          ),
      ],
    );
  }

  Widget _buildLogCard(AuditLogEntry entry, bool isDark) {
    final accent = _actionAccent(entry);
    final bg = isDark ? _slate900 : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: InkWell(
        onTap: () => _showLogDetailsModal(entry, isDark),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _humanActionLabel(entry.actionType),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entry.docRef,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: isDark ? Colors.white : _slate900,
                      ),
                    ),
                  ),
                  Text(
                    _formatDzDateTime(entry.occurredAt),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: isDark ? Colors.white54 : const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.person_outline_rounded,
                    size: 14,
                    color: isDark ? Colors.white54 : const Color(0xFF64748B),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      entry.operatorName,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white70 : _slate800,
                      ),
                    ),
                  ),
                ],
              ),
              if (entry.oldStatus != null || entry.newStatus != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${entry.oldStatus ?? '-'} -> ${entry.newStatus ?? '-'}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: _indigo600,
                  ),
                ),
              ],
              if (entry.reason != null && entry.reason!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  entry.reason!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white60 : const Color(0xFF475569),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
