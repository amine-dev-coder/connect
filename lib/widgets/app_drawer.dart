import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/locale_provider.dart';
import '../providers/theme_provider.dart';
import '../services/auth_service.dart';

class AppDrawer extends StatelessWidget {
  final String? role;
  final VoidCallback? onPersonalInfoTap;
  final VoidCallback? onLanguageTap;

  const AppDrawer({
    super.key,
    this.role,
    this.onPersonalInfoTap,
    this.onLanguageTap,
  });

  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _crimson600 = Color(0xFFDC2626);

  void _showLanguageDialog(BuildContext context) {
    final localeProvider = Provider.of<LocaleProvider>(context, listen: false);

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Langue / Language / لغة'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildLanguageOption(
              context,
              localeProvider,
              'Français',
              const Locale('fr'),
            ),
            _buildLanguageOption(
              context,
              localeProvider,
              'English',
              const Locale('en'),
            ),
            _buildLanguageOption(
              context,
              localeProvider,
              'العربية',
              const Locale('ar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLanguageOption(
    BuildContext context,
    LocaleProvider provider,
    String label,
    Locale locale,
  ) {
    final isSelected = provider.locale?.languageCode == locale.languageCode;
    return ListTile(
      title: Text(
        label,
        style: TextStyle(
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
          color: isSelected ? _indigo600 : null,
        ),
      ),
      trailing:
          isSelected ? const Icon(Icons.check, color: _indigo600) : null,
      onTap: () {
        provider.setLocale(locale);
        Navigator.pop(context);
      },
    );
  }

  String _roleBadgeLabel(String? r) {
    switch (r) {
      case 'admin':
        return 'Administrateur';
      case 'driver':
        return 'Livreur / Vendeur';
      default:
        return 'Client';
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final themeProvider = Provider.of<ThemeProvider>(context);
    final isDark = themeProvider.themeMode == ThemeMode.dark;

    return Drawer(
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.only(
              top: MediaQuery.of(context).padding.top + 22,
              bottom: 22,
              left: 20,
              right: 20,
            ),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [_slate900, _slate800],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.16),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(10),
                  child: SvgPicture.asset('assets/logo/app_icon.svg'),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.connect,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _indigo600.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _roleBadgeLabel(role),
                          style: const TextStyle(
                            color: Color(0xFFC7D2FE),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildDrawerItem(
            context,
            icon: Icons.person_outline_rounded,
            label: role == 'admin' ? 'Informations personnelles' : l10n.personalInformation,
            isDark: isDark,
            onTap: () {
              Navigator.pop(context);
              onPersonalInfoTap?.call();
            },
          ),
          _buildDrawerItem(
            context,
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            label: role == 'admin'
                ? (isDark ? 'Mode clair' : 'Mode sombre')
                : (isDark ? l10n.lightMode : l10n.darkMode),
            isDark: isDark,
            onTap: () => themeProvider.toggleTheme(!isDark),
            trailing: Switch(
              value: isDark,
              activeThumbColor: _indigo600,
              onChanged: (value) => themeProvider.toggleTheme(value),
            ),
          ),
          _buildDrawerItem(
            context,
            icon: Icons.language_outlined,
            label: role == 'admin' ? 'Langue' : l10n.language,
            isDark: isDark,
            onTap: () {
              Navigator.pop(context);
              if (onLanguageTap != null) {
                onLanguageTap!();
              } else {
                _showLanguageDialog(context);
              }
            },
          ),
          if (role == 'driver') ...[
            const Divider(),
            _buildDrawerItem(
              context,
              icon: Icons.local_shipping_outlined,
              label: l10n.driverDashboard,
              isDark: isDark,
              onTap: () {
                Navigator.pop(context);
                Navigator.pushNamed(context, '/driver_dashboard');
              },
            ),
            _buildDrawerItem(
              context,
              icon: Icons.track_changes_outlined,
              label: l10n.myTargets,
              isDark: isDark,
              onTap: () {
                Navigator.pop(context);
                Navigator.pushNamed(context, '/driver_targets');
              },
            ),
          ],
          if (role == 'customer') ...[
            const Divider(),
            _buildDrawerItem(
              context,
              icon: Icons.dashboard_outlined,
              label: l10n.customerDashboard,
              isDark: isDark,
              onTap: () {
                Navigator.pop(context);
                Navigator.pushNamed(context, '/dashboard');
              },
            ),
          ],
          const Spacer(),
          const Divider(),
          _buildDrawerItem(
            context,
            icon: Icons.logout_rounded,
            label: role == 'admin' ? 'Déconnexion' : l10n.logout,
            isDark: isDark,
            iconColor: _crimson600,
            textColor: _crimson600,
            onTap: () async {
              Navigator.pop(context);
              await AuthService().signOut();
            },
          ),
          SizedBox(height: MediaQuery.of(context).padding.bottom + 14),
        ],
      ),
    );
  }

  Widget _buildDrawerItem(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool isDark,
    required VoidCallback onTap,
    Widget? trailing,
    Color? iconColor,
    Color? textColor,
  }) {
    return ListTile(
      leading: Icon(
        icon,
        color: iconColor ?? (isDark ? const Color(0xFF94A3B8) : _indigo600),
        size: 24,
      ),
      title: Text(
        label,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
      trailing: trailing,
      onTap: onTap,
    );
  }
}
