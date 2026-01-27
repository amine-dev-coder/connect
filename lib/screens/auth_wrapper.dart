import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/notification_service.dart';
import 'login_screen.dart';
import 'dashboard_screen.dart';
import 'driver_dashboard_screen.dart';
import 'admin_dashboard_screen.dart';
import 'driver_home_screen.dart';
import 'reset_password_screen.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: Supabase.instance.client.auth.onAuthStateChange,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          final event = snapshot.data!.event;
          if (event == AuthChangeEvent.passwordRecovery) {
            return const ResetPasswordScreen();
          }
        }

        final session = AuthService().currentSession;
        if (session != null) {
          return FutureBuilder<String>(
            future: AuthService().getUserRole(),
            builder: (context, roleSnapshot) {
              if (roleSnapshot.connectionState == ConnectionState.waiting) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }

              // Determine screen based on role
              if (roleSnapshot.hasData) {
                NotificationService.initialize();
                final role = roleSnapshot.data!;

                switch (role) {
                  case AppConstants.roleAdmin:
                    return const AdminDashboardScreen();
                  case AppConstants.roleDriver:
                    return const DriverHomeScreen();
                  default:
                    return const DashboardScreen();
                }
              }

              // Fallback if something fails
              return const LoginScreen();
            },
          );
        } else {
          return const LoginScreen();
        }
      },
    );
  }
}
