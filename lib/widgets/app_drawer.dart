import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../providers/theme_provider.dart';
import '../providers/locale_provider.dart';

class AppDrawer extends StatelessWidget {
  final String? role;
  final VoidCallback onPersonalInfoTap;
  final VoidCallback onLanguageTap;

  const AppDrawer({
    super.key,
    this.role,
    required this.onPersonalInfoTap,
    required this.onLanguageTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final themeProvider = Provider.of<ThemeProvider>(context);
    final localeProvider = Provider.of<LocaleProvider>(context);
    final isDark = themeProvider.themeMode == ThemeMode.dark;

    return Drawer(
      child: Column(
        children: [
          // Header Section
          Container(
            width: double.infinity,
            padding: EdgeInsets.only(
              top: MediaQuery.of(context).padding.top + 24,
              bottom: 24,
              left: 24,
              right: 24,
            ),
            decoration: const BoxDecoration(
              color: Colors.blue, // Using a solid blue as per reference
            ),
            child: Row(
              children: [
                Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.1),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(12),
                  child: SvgPicture.asset(
                    'assets/logo/app_icon.svg',
                  ),
                ),
                const SizedBox(width: 16),
                const Text(
                  'Connect',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Menu Items
          _buildDrawerItem(
            context,
            icon: Icons.person_outline,
            label: l10n.personalInformation,
            onTap: () {
              Navigator.pop(context);
              onPersonalInfoTap();
            },
          ),

          _buildDrawerItem(
            context,
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            label: isDark ? 'Light Mode' : 'Dark Mode',
            onTap: () {
              themeProvider.toggleTheme(!isDark);
            },
            trailing: Switch(
              value: isDark,
              onChanged: (value) {
                themeProvider.toggleTheme(value);
              },
            ),
          ),

          _buildDrawerItem(
            context,
            icon: Icons.language_outlined,
            label: 'Language',
            onTap: () {
              Navigator.pop(context);
              onLanguageTap();
            },
          ),

          if (role == 'driver') ...[
            const Divider(),
            _buildDrawerItem(
              context,
              icon: Icons.local_shipping,
              label: l10n.driverDashboard,
              onTap: () {
                Navigator.pop(context);
                // We use pushReplacement to avoid stacking if already on home
                Navigator.pushNamed(context, '/driver_dashboard');
              },
            ),
          ],
          if (role == 'customer') ...[
            const Divider(),
            _buildDrawerItem(
              context,
              icon: Icons.dashboard,
              label: l10n.customerDashboard,
              onTap: () {
                Navigator.pop(context);
                // We use pushReplacement to avoid stacking if already on home
                Navigator.pushNamed(context, '/dashboard');
              },
            ),
          ],

          const Spacer(),
          const Divider(),

          _buildDrawerItem(
            context,
            icon: Icons.logout,
            label: l10n.logout,
            iconColor: Colors.red,
            textColor: Colors.red,
            onTap: () async {
              Navigator.pop(context);
              await Supabase.instance.client.auth.signOut();
            },
          ),

          SizedBox(height: MediaQuery.of(context).padding.bottom + 16),
        ],
      ),
    );
  }

  Widget _buildDrawerItem(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Widget? trailing,
    Color? iconColor,
    Color? textColor,
  }) {
    return ListTile(
      leading: Icon(icon, color: iconColor ?? Colors.blue, size: 28),
      title: Text(
        label,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w500,
          color: textColor,
        ),
      ),
      trailing: trailing,
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
    );
  }
}
