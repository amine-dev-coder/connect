import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import 'providers/cart_provider.dart';
import 'providers/locale_provider.dart';
import 'providers/theme_provider.dart';
import 'services/storage_service.dart';
import 'services/notification_service.dart';
import 'services/sync_service.dart';
import 'services/connectivity_service.dart';
import 'screens/driver_dashboard_screen.dart';
import 'screens/driver_home_screen.dart';
import 'screens/auth_wrapper.dart';
import 'l10n/app_localizations.dart';
import 'widgets/config_error_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: ".env");
  await StorageService().init();

  // VALIDATION: Check for obviously wrong keys
  final apiKey = dotenv.env['SUPABASE_ANON_KEY'] ?? '';
  final supabaseUrl = dotenv.env['SUPABASE_URL'] ?? '';

  if (apiKey.isEmpty || supabaseUrl.isEmpty || apiKey.startsWith('sb_')) {
    runApp(const ConfigErrorApp(
      errorMessage: 'INVALID SUPABASE CONFIGURATION!\n\n'
          'Please check your .env file.\n'
          'SUPABASE_URL and SUPABASE_ANON_KEY are required.',
    ));
    return;
  }

  await Supabase.initialize(
    url: supabaseUrl,
    anonKey: apiKey,
  );

  // Initialize Sync Service for offline support
  SyncService().init();

  try {
    await Firebase.initializeApp();
    // Pass all uncaught "fatal" errors from the framework to Crashlytics
    FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;

    // Pass errors outside of Flutter framework (e.g., inside async calls) to Crashlytics
    PlatformDispatcher.instance.onError = (error, stack) {
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
      return true;
    };
  } catch (e) {
    debugPrint('Firebase initialization warning: $e');
  }

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    _setupConnectivityListener();
  }

  void _setupConnectivityListener() {
    ConnectivityService().connectivityStream.listen((results) {
      final isConnected = results.any((res) => res != ConnectivityResult.none);
      _messengerKey.currentState?.showSnackBar(
        SnackBar(
          content:
              Text(isConnected ? 'Back Online' : 'You are working offline'),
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
            create: (ctx) => CartProvider()..loadFromPrefs()),
        ChangeNotifierProvider(create: (ctx) => LocaleProvider()..loadLocale()),
        ChangeNotifierProvider(create: (ctx) => ThemeProvider()..loadTheme()),
      ],
      child: Consumer2<LocaleProvider, ThemeProvider>(
        builder: (context, localeProvider, themeProvider, child) {
          return MaterialApp(
            scaffoldMessengerKey: _messengerKey,
            title: 'Connect',
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF4859F2),
                brightness: Brightness.light,
              ),
              appBarTheme: const AppBarTheme(
                centerTitle: true,
                elevation: 0,
                scrolledUnderElevation: 0,
                backgroundColor: Colors.white,
                foregroundColor: Color(0xFF1A1A1A),
              ),
              scaffoldBackgroundColor: const Color(0xFFF8F9FE),
              cardTheme: CardThemeData(
                elevation: 2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                color: Colors.white,
              ),
              inputDecorationTheme: InputDecorationTheme(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: const Color(0xFFF1F4FF),
              ),
            ),
            darkTheme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF4859F2),
                brightness: Brightness.dark,
                surface: const Color(0xFF0F1115),
              ),
              appBarTheme: const AppBarTheme(
                centerTitle: true,
                elevation: 0,
                scrolledUnderElevation: 0,
                backgroundColor: Color(0xFF161B22),
              ),
              scaffoldBackgroundColor: const Color(0xFF0F1115),
              cardTheme: CardThemeData(
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.05)),
                ),
                color: const Color(0xFF161B22),
              ),
              inputDecorationTheme: InputDecorationTheme(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: const Color(0xFF1C2128),
              ),
            ),
            themeMode: themeProvider.themeMode,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale('en'),
              Locale('ar'),
              Locale('fr'),
            ],
            locale: localeProvider.locale,
            home: const AuthWrapper(),
            routes: {
              '/driver_dashboard': (context) => const DriverDashboardScreen(),
              '/driver_home': (context) => const DriverHomeScreen(),
            },
          );
        },
      ),
    );
  }
}
