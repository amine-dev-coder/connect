import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import '../providers/theme_provider.dart';
import '../providers/locale_provider.dart';
import '../screens/auth_wrapper.dart';

class BrandedAppBar extends StatelessWidget implements PreferredSizeWidget {
  final Widget? title;
  final bool showBackButton;
  final bool showToggles;
  final List<Widget>? actions;
  final bool? centerTitle;
  final Widget? leading;
  final double? leadingWidth;
  final bool showDrawer;
  final PreferredSizeWidget? bottom;

  const BrandedAppBar({
    super.key,
    this.title,
    this.showBackButton = true,
    this.showToggles = false,
    this.actions,
    this.centerTitle,
    this.leading,
    this.leadingWidth,
    this.showDrawer = false,
    this.bottom,
  });

  @override
  Size get preferredSize =>
      Size.fromHeight(kToolbarHeight + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context);
    final localeProvider = Provider.of<LocaleProvider>(context);

    final languageToggle = PopupMenuButton<String>(
      icon: const Icon(Icons.language),
      onSelected: (String code) {
        localeProvider.setLocale(Locale(code));
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        const PopupMenuItem<String>(
          value: 'en',
          child: Text('English'),
        ),
        const PopupMenuItem<String>(
          value: 'ar',
          child: Text('العربية'),
        ),
        const PopupMenuItem<String>(
          value: 'fr',
          child: Text('Français'),
        ),
      ],
    );

    return AppBar(
      centerTitle: centerTitle ?? false,
      leadingWidth: leadingWidth ?? 100,
      bottom: bottom,
      leading: leading ??
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showDrawer)
                IconButton(
                  icon: const Icon(Icons.menu),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                )
              else if (showBackButton && Navigator.of(context).canPop())
                IconButton(
                  icon: const Icon(Icons.arrow_back_ios_new),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              IconButton(
                icon: const Icon(Icons.home_outlined),
                onPressed: () {
                  // Use pushAndRemoveUntil to reset navigation stack to the AuthWrapper
                  // This will automatically route to the correct home screen based on role.
                  Navigator.of(context).pushAndRemoveUntil(
                    MaterialPageRoute(
                        builder: (context) => const AuthWrapper()),
                    (route) => false,
                  );
                },
                tooltip: 'Home',
              ),
            ],
          ),
      actions: [
        if (actions != null) ...actions!,
        if (showToggles) ...[
          IconButton(
            icon: Icon(themeProvider.themeMode == ThemeMode.dark
                ? Icons.light_mode
                : Icons.dark_mode),
            onPressed: () {
              themeProvider
                  .toggleTheme(themeProvider.themeMode != ThemeMode.dark);
            },
          ),
          languageToggle,
        ],
      ],
      title: title ??
          (leading != null
              ? const SizedBox.shrink()
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SvgPicture.asset(
                      'assets/logo/app_icon.svg',
                      height: 32,
                      width: 32,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'CONNECT',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2.0,
                          fontSize: 20,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                )),
    );
  }
}
