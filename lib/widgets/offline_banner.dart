import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../services/connectivity_service.dart';

class OfflineBanner extends StatefulWidget {
  final bool isAdmin;
  final VoidCallback? onReconnect;

  const OfflineBanner({
    super.key,
    this.isAdmin = false,
    this.onReconnect,
  });

  @override
  State<OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<OfflineBanner> {
  final ConnectivityService _connectivity = ConnectivityService();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  bool _isOffline = false;

  @override
  void initState() {
    super.initState();
    _checkInitial();
    _sub = _connectivity.connectivityStream.listen((results) {
      final online = results.any((res) => res != ConnectivityResult.none);
      final nextOffline = !online;
      if (!mounted) return;
      final wasOffline = _isOffline;
      if (nextOffline != _isOffline) {
        setState(() => _isOffline = nextOffline);
      }
      if (wasOffline && online) {
        widget.onReconnect?.call();
      }
    });
  }

  Future<void> _checkInitial() async {
    final connected = await _connectivity.isConnected();
    if (mounted && _isOffline != !connected) {
      setState(() => _isOffline = !connected);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isOffline) return const SizedBox.shrink();

    final title = widget.isAdmin
        ? 'Mode Hors-Ligne (Admin)'
        : 'Mode Hors-Ligne (Vendeur)';
    final subtitle = widget.isAdmin
        ? 'Consultation en cache uniquement — écritures financières désactivées.'
        : 'Catalogue & brouillons Devis/BC actifs. Achats, dettes, caisse & avoirs nécessitent Internet.';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        border: Border(
          bottom: BorderSide(color: Colors.amber.shade300),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.cloud_off_rounded,
            color: Colors.amber.shade900,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.amber.shade900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.amber.shade800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
