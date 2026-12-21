import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/database_service.dart';
import '../services/storage_service.dart';
import '../services/sync_service.dart';
import '../widgets/offline_banner.dart';

class SyncStatusScreen extends StatefulWidget {
  const SyncStatusScreen({super.key});

  @override
  State<SyncStatusScreen> createState() => _SyncStatusScreenState();
}

class _SyncStatusScreenState extends State<SyncStatusScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  final DatabaseService _db = DatabaseService();
  List<Map<String, dynamic>> _items = [];
  bool _isAdmin = false;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    final uid = Supabase.instance.client.auth.currentUser?.id;
    _isAdmin = (uid != null ? StorageService().getUserRoleForUser(uid) : null) ==
        'admin';
    _loadSyncQueue();
  }

  Future<void> _loadSyncQueue() async {
    setState(() => _isLoading = true);
    try {
      final items = await _db.query(
        'sync_queue',
        orderBy: 'id DESC',
        limit: 100,
      );
      if (!mounted) return;
      setState(() => _items = items);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur chargement file : $e'),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _forceSyncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(content: Text('Synchronisation en cours...')),
    );
    await SyncService().processSyncQueue();
    await _loadSyncQueue();
    if (!mounted) return;
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Cycle de synchronisation terminé.'),
        backgroundColor: _emerald600,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: const Text(
          'État de Synchronisation',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadSyncQueue,
          ),
          IconButton(
            tooltip: 'Forcer la synchronisation',
            icon: const Icon(Icons.sync_rounded),
            onPressed: _forceSyncNow,
          ),
          IconButton(
            tooltip: 'Réinitialiser l\'état sync',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: () {
              SyncService().resetSyncState();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('État de synchronisation réinitialisé.'),
                ),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: _isAdmin, onReconnect: _loadSyncQueue),
          if (_items.any((e) => e['status'] == 'BLOCKED_PERMISSION'))
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _crimson600.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _crimson600.withValues(alpha: 0.35)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.gpp_bad_rounded, color: _crimson600, size: 20),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Certaines opérations hors ligne ont été bloquées suite à la révocation de vos droits par l\'administrateur.',
                      style: TextStyle(
                        color: _crimson600,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.cloud_done_outlined,
                              size: 54,
                              color: _emerald600.withValues(alpha: 0.7),
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              'File d\'attente vide — tout est synchronisé.',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(14),
                        itemCount: _items.length,
                        itemBuilder: (context, index) {
                          final item = _items[index];
                          final status =
                              item['status']?.toString() ?? 'PENDING';
                          final error = item['last_error']?.toString();
                          final rawData = item['data']?.toString() ?? '{}';
                          dynamic decoded;
                          try {
                            decoded = json.decode(rawData);
                          } catch (_) {
                            decoded = rawData;
                          }

                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: isDark ? _slate900 : Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isDark
                                    ? Colors.white10
                                    : const Color(0xFFE2E8F0),
                              ),
                            ),
                            child: ExpansionTile(
                              leading: _getStatusIcon(status, error),
                              title: Text(
                                '${item['table_name']} • ${item['action']}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: isDark ? Colors.white : _slate900,
                                ),
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'ID : ${item['record_id']} • ${item['timestamp']}',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: Color(0xFF64748B),
                                    ),
                                  ),
                                  if (status == 'BLOCKED_PERMISSION') ...[
                                    const SizedBox(height: 4),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _crimson600.withValues(
                                          alpha: 0.12,
                                        ),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: const Text(
                                        'Bloqué (Droit révoqué)',
                                        style: TextStyle(
                                          color: _crimson600,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (error != null &&
                                          error.isNotEmpty) ...[
                                        Container(
                                          padding: const EdgeInsets.all(10),
                                          width: double.infinity,
                                          decoration: BoxDecoration(
                                            color:
                                                _crimson600.withValues(alpha: 0.1),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            'Erreur : $error',
                                            style: const TextStyle(
                                              color: _crimson600,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                      ],
                                      const Text(
                                        'Données :',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                          color: _indigo600,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        width: double.infinity,
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? _slate800
                                              : const Color(0xFFF8FAFC),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          const JsonEncoder.withIndent('  ')
                                              .convert(decoded),
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _getStatusIcon(String status, String? error) {
    if (status == 'SYNCED') {
      return const Icon(Icons.check_circle_rounded, color: _emerald600);
    }
    if (status == 'BLOCKED_PERMISSION') {
      return const Icon(Icons.gpp_bad_rounded, color: _crimson600);
    }
    if (error != null && error.isNotEmpty) {
      return const Icon(Icons.error_rounded, color: _crimson600);
    }
    return const Icon(Icons.pending_rounded, color: _amber600);
  }
}
