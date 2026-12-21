import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:ui';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'providers/cart_provider.dart';
import 'providers/locale_provider.dart';
import 'providers/theme_provider.dart';
import 'services/storage_service.dart';
import 'services/connectivity_service.dart';
import 'services/driver_permission_service.dart';
import 'services/product_service.dart';
import 'services/sync_service.dart';
import 'screens/driver_dashboard_screen.dart';
import 'screens/driver_home_screen.dart';
import 'screens/driver_targets_screen.dart';
import 'screens/auth_wrapper.dart';
import 'screens/today_sales_screen.dart';
import 'screens/admin_dashboard_screen.dart';
import 'screens/admin_audit_backup_screen.dart';
import 'screens/admin_directory_screen.dart';
import 'screens/admin_cash_register_screen.dart';
import 'screens/sales_volume_detail_screen.dart';
import 'screens/unified_cash_overview_screen.dart';
import 'screens/cash_register_history_screen.dart';
import 'screens/dashboard_screen.dart';
import 'l10n/app_localizations.dart';
import 'widgets/config_error_app.dart';
import 'utils/constants.dart';

import 'utils/http_overrides.dart';
import 'env/env.dart';

Future<void> main() async {
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = GlobalHttpOverrides();
    await initializeDateFormatting('fr_DZ', null);

    await StorageService().init();

    try {
      await dotenv.load(fileName: '.env');
    } catch (e) {
      runApp(
        ConfigErrorApp(
          errorMessage:
              'FAILED TO LOAD .env CONFIGURATION!\n\n'
              'Please verify that .env exists and is declared in pubspec.yaml assets.\n'
              'Details: $e',
        ),
      );
      return;
    }

    // VALIDATION: Check for obviously wrong keys
    final apiKey = Env.supabaseAnonKey;
    final supabaseUrl = Env.supabaseUrl;

    if (apiKey.isEmpty || supabaseUrl.isEmpty || apiKey.startsWith('sb_')) {
      runApp(
        const ConfigErrorApp(
          errorMessage:
              'INVALID SUPABASE CONFIGURATION!\n\n'
              'Please check your .env file.\n'
              'SUPABASE_URL and SUPABASE_ANON_KEY are required.',
        ),
      );
      return;
    }

    await Supabase.initialize(
      url: supabaseUrl,
      anonKey: apiKey,
    );
    // Staff-only SyncService & SupplierService start in AuthWrapper after role confirmation.

    bool firebaseInitialized = false;
    if (!kIsWeb && !Platform.isWindows && !Platform.isLinux) {
      try {
        await Firebase.initializeApp();
        firebaseInitialized = true;
        // Pass all uncaught "fatal" errors from the framework to Crashlytics
        FlutterError.onError =
            FirebaseCrashlytics.instance.recordFlutterFatalError;

        // Pass errors outside of Flutter framework (e.g., inside async calls) to Crashlytics
        PlatformDispatcher.instance.onError = (error, stack) {
          FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
          return true;
        };
      } catch (e) {
        debugPrint('Firebase initialization warning: $e');
      }
    } else {
      debugPrint('Skipping Firebase initialization on this platform');
    }

    FlutterError.onError ??= (details) {
      FlutterError.presentError(details);
    };

    runApp(const MyApp());
    // Keep reference to avoid unused local warning when Firebase isn't configured
    if (!firebaseInitialized) {
      debugPrint('Running without Firebase Crashlytics');
    }
  }, (error, stackTrace) {
    debugPrint('runZonedGuarded caught error: $error');
    if (!kIsWeb && !Platform.isWindows && !Platform.isLinux && Firebase.apps.isNotEmpty) {
      FirebaseCrashlytics.instance.recordError(error, stackTrace, fatal: true);
    }
  });
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  StreamSubscription<String>? _blockedPermSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DriverPermissionService().onBuyingPriceRevoked =
        () => ProductService().purgeLocalBuyingPrices();
    _setupConnectivityListener();
    _blockedPermSub = SyncService().blockedPermissionStream.listen((reason) {
      scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            'Synchronisation bloquée : droit révoqué ($reason).',
          ),
          backgroundColor: const Color(0xFFDC2626),
          duration: const Duration(seconds: 6),
        ),
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null &&
          StorageService().getUserRoleForUser(user.id) ==
              AppConstants.roleDriver) {
        DriverPermissionService().refreshPermissions();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _blockedPermSub?.cancel();
    super.dispose();
  }

  void _setupConnectivityListener() {
    _connectivitySub =
        ConnectivityService().connectivityStream.listen((results) {
      final isConnected = results.any((res) => res != ConnectivityResult.none);
      if (isConnected) {
        final user = Supabase.instance.client.auth.currentUser;
        if (user != null &&
            StorageService().getUserRoleForUser(user.id) ==
                AppConstants.roleDriver) {
          DriverPermissionService().refreshPermissions();
        }
      }
      scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            isConnected
                ? 'Connexion rétablie'
                : 'Mode hors ligne activé',
          ),
          backgroundColor: isConnected ? Colors.green : Colors.orange,
          duration: const Duration(seconds: 4),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (ctx) => CartProvider()..loadFromPrefs(),
        ),
        ChangeNotifierProvider(create: (ctx) => LocaleProvider()..loadLocale()),
        ChangeNotifierProvider(create: (ctx) => ThemeProvider()..loadTheme()),
      ],
      child: Consumer2<LocaleProvider, ThemeProvider>(
        builder: (context, localeProvider, themeProvider, child) {
          return MaterialApp(
            scaffoldMessengerKey: scaffoldMessengerKey,
            title: 'Connect',
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF4F46E5),
                brightness: Brightness.light,
              ),
              appBarTheme: const AppBarTheme(
                centerTitle: true,
                elevation: 0,
                scrolledUnderElevation: 0,
                backgroundColor: Colors.white,
                foregroundColor: Color(0xFF0F172A),
              ),
              scaffoldBackgroundColor: const Color(0xFFF1F5F9),
              cardTheme: CardThemeData(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                color: Colors.white,
              ),
              inputDecorationTheme: InputDecorationTheme(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFF4F46E5), width: 1.5),
                ),
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
              ),
            ),
            darkTheme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF4F46E5),
                brightness: Brightness.dark,
                surface: const Color(0xFF0B1120),
              ),
              appBarTheme: const AppBarTheme(
                centerTitle: true,
                elevation: 0,
                scrolledUnderElevation: 0,
                backgroundColor: Color(0xFF0F172A),
                foregroundColor: Colors.white,
              ),
              scaffoldBackgroundColor: const Color(0xFF0B1120),
              cardTheme: CardThemeData(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                ),
                color: const Color(0xFF1E293B),
              ),
              inputDecorationTheme: InputDecorationTheme(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFF6366F1), width: 1.5),
                ),
                filled: true,
                fillColor: const Color(0xFF0F172A),
              ),
            ),
            themeMode: themeProvider.themeMode,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en'), Locale('ar'), Locale('fr')],
            locale: localeProvider.locale,
            home: const AuthWrapper(),
            onGenerateRoute: (settings) {
              final uid = Supabase.instance.client.auth.currentUser?.id;
              final role = uid != null
                  ? StorageService().getUserRoleForUser(uid)
                  : null;
              final routeName = settings.name ?? '/';

              if (role == AppConstants.roleAdmin) {
                const adminRoutes = {
                  '/',
                  '/admin_dashboard',
                  '/admin_cash_register',
                  '/admin_sales_volume',
                  '/unified_cash_overview',
                  '/cash_register_history',
                  '/admin_audit_backup',
                  '/admin_directory',
                };
                if (!adminRoutes.contains(routeName)) {
                  return MaterialPageRoute(
                    builder: (context) => const AdminDashboardScreen(),
                  );
                }
              } else if (role == AppConstants.roleDriver) {
                const driverRoutes = {
                  '/',
                  '/driver_home',
                  '/driver_dashboard',
                  '/driver_targets',
                  '/today_sales',
                  '/cash_register_history',
                };
                if (!driverRoutes.contains(routeName)) {
                  return MaterialPageRoute(
                    builder: (context) => const DriverHomeScreen(),
                  );
                }
              } else {
                const customerRoutes = {'/', '/dashboard'};
                if (!customerRoutes.contains(routeName)) {
                  return MaterialPageRoute(
                    builder: (context) => role == AppConstants.roleCustomer
                        ? const DashboardScreen()
                        : const AuthWrapper(),
                  );
                }
              }

              // Define routes
              WidgetBuilder? builder;
              switch (settings.name) {
                case '/driver_dashboard':
                  builder = (context) => const DriverDashboardScreen();
                  break;
                case '/driver_home':
                  builder = (context) => const DriverHomeScreen();
                  break;
                case '/driver_targets':
                  builder = (context) => const DriverTargetsScreen();
                  break;
                case '/today_sales':
                  builder = (context) => const TodaySalesScreen();
                  break;
                case '/dashboard':
                  builder = (context) => const DashboardScreen();
                  break;
                case '/admin_dashboard':
                  builder = (context) => const AdminDashboardScreen();
                  break;
                case '/admin_cash_register':
                  builder = (context) => const AdminCashRegisterScreen();
                  break;
                case '/admin_sales_volume':
                  builder = (context) => const SalesVolumeDetailScreen();
                  break;
                case '/unified_cash_overview':
                  builder = (context) => const UnifiedCashOverviewScreen();
                  break;
                case '/admin_audit_backup':
                  builder = (context) => const AdminAuditBackupScreen();
                  break;
                case '/admin_directory':
                  builder = (context) => const AdminDirectoryScreen();
                  break;
                case '/cash_register_history':
                  final args = settings.arguments as Map<String, dynamic>?;
                  if (args != null) {
                    if (role == AppConstants.roleDriver &&
                        args['driverId'] != null &&
                        args['driverId'] != uid) {
                      builder = (context) => const DriverHomeScreen();
                    } else {
                      builder = (context) => CashRegisterHistoryScreen(
                        registerId: args['registerId'],
                        ownerName: args['ownerName'],
                        driverId: args['driverId'],
                      );
                    }
                  }
                  break;
              }

              if (builder != null) {
                return MaterialPageRoute(builder: builder, settings: settings);
              }
              return null;
            },
          );
        },
      ),
    );
  }
}
