import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/cash_register_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import 'cash_register_history_screen.dart';

class UnifiedCashOverviewScreen extends StatefulWidget {
  const UnifiedCashOverviewScreen({super.key});

  @override
  State<UnifiedCashOverviewScreen> createState() =>
      _UnifiedCashOverviewScreenState();
}

class _UnifiedCashOverviewScreenState extends State<UnifiedCashOverviewScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _crimson600 = Color(0xFFDC2626);

  final CashRegisterService _cashService = CashRegisterService();
  List<CashRegisterData> _registers = [];
  bool _isAuthorizedAdmin = false;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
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

  Future<void> _loadData() async {
    if (!_isAuthorizedAdmin) return;
    final cached = await _cashService.getCachedSystemOpenRegisters();
    if (cached != null && mounted) {
      setState(() {
        _registers = cached;
        _isLoading = false;
        _error = null;
      });
    } else {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final results = await _cashService.getSystemOpenRegisters();
      if (mounted) {
        setState(() {
          _registers = results;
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

  double get _totalCash =>
      _registers.fold(0.0, (sum, reg) => sum + reg.expectedBalance);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(title: const Text('Trésorerie Ouverte')),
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
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        title: const Text(
          'Trésorerie Ouverte',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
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
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : (_error != null && _registers.isEmpty)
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
                              Text('Erreur : $_error', textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: _loadData,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _slate900,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Réessayer'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadData,
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            _buildTotalCard(),
                            const SizedBox(height: 20),
                            Text(
                              'CAISSES ACTIVES (${_registers.length})',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.7,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            const SizedBox(height: 10),
                            if (_registers.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  color: isDark ? _slate900 : Colors.white,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: isDark
                                        ? Colors.white10
                                        : const Color(0xFFE2E8F0),
                                  ),
                                ),
                                child: const Center(
                                  child: Text(
                                    'Aucune caisse ouverte trouvée.',
                                    style: TextStyle(color: Color(0xFF64748B)),
                                  ),
                                ),
                              )
                            else
                              ..._registers
                                  .map((reg) => _buildRegisterTile(reg, isDark)),
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [_slate900, _slate800],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: _slate900.withValues(alpha: 0.18),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'LIQUIDITÉ TOTALE DISPONIBLE',
            style: TextStyle(
              color: Color(0xFF94A3B8),
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            formatCurrency(_totalCash),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: _emerald600.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              '${_registers.length} caisse(s) ouverte(s)',
              style: const TextStyle(
                color: Color(0xFF34D399),
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRegisterTile(CashRegisterData reg, bool isDark) {
    final isRegAdmin = reg.driverRole == 'admin';
    final accent = isRegAdmin ? _indigo600 : _emerald600;
    final roleLabel = isRegAdmin ? 'Admin' : 'Livreur';
    final shortId = reg.id.length > 8 ? reg.id.substring(0, 8) : reg.id;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        leading: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            isRegAdmin
                ? Icons.admin_panel_settings_outlined
                : Icons.local_shipping_outlined,
            color: accent,
          ),
        ),
        title: Text(
          reg.driverName ?? 'Opérateur',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: isDark ? Colors.white : _slate900,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                roleLabel,
                style: TextStyle(
                  fontSize: 10.5,
                  color: accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Réf: ${shortId.toUpperCase()}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              formatCurrency(reg.expectedBalance),
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: isDark ? Colors.white : _slate900,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right_rounded, color: Color(0xFF94A3B8)),
          ],
        ),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => CashRegisterHistoryScreen(
              registerId: reg.id,
              ownerName: reg.driverName ?? 'Opérateur',
              driverId: reg.driverId,
            ),
          ),
        ),
      ),
    );
  }
}
