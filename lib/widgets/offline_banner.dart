import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../services/connectivity_service.dart';
import '../services/storage_service.dart';
import '../utils/constants.dart';

class OfflineBanner extends StatefulWidget {
  final bool isAdmin;
  final bool? isCustomer;
  final VoidCallback? onReconnect;

  const OfflineBanner({
    super.key,
    this.isAdmin = false,
    this.isCustomer,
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

    final currentRole = StorageService().getUserRole()?.toLowerCase();
    final bool effectiveAdmin =
        widget.isAdmin || currentRole == AppConstants.roleAdmin;
    final bool effectiveCustomer = widget.isCustomer ??
        (!effectiveAdmin && currentRole != AppConstants.roleDriver);

    final String title = effectiveAdmin
        ? 'Mode Hors-Ligne (Admin)'
        : effectiveCustomer
            ? 'Mode Hors-Ligne (Client)'
            : 'Mode Hors-Ligne (Vendeur)';
    final String subtitle = effectiveAdmin
        ? 'Consultation en cache uniquement — écritures financières désactivées.'
        : effectiveCustomer
            ? 'Consultation du catalogue et des commandes en cache uniquement.'
            : 'Catalogue & brouillons Devis/BC actifs. Achats, dettes, caisse & avoirs nécessitent Internet.';

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF2D220B) : const Color(0xFFFFFBEB);
    final borderColor =
        isDark ? const Color(0xFF78350F) : const Color(0xFFFDE68A);
    final titleColor =
        isDark ? const Color(0xFFFCD34D) : const Color(0xFF92400E);
    final subtitleColor =
        isDark ? const Color(0xFFFDE68A) : const Color(0xFFB45309);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        border: Border(
          bottom: BorderSide(color: borderColor),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.cloud_off_rounded,
            color: titleColor,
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
                    color: titleColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: subtitleColor,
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
