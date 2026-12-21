import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/notification_service.dart';
import 'login_screen.dart';
import 'dashboard_screen.dart';
import 'admin_dashboard_screen.dart';
import 'driver_home_screen.dart';
import 'reset_password_screen.dart';
import '../services/auth_service.dart';
import '../services/storage_service.dart';
import '../services/driver_permission_service.dart';
import '../services/sync_service.dart';
import '../services/supplier_service.dart';
import '../services/profile_service.dart';
import '../utils/constants.dart';

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  Stream<String>? _roleStream;
  String? _lastUserId;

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
          // Only re-initialize the stream if the user has changed
          if (_roleStream == null || _lastUserId != session.user.id) {
            _lastUserId = session.user.id;
            _roleStream = AuthService().userRoleStream;
          }

          final cachedRole = StorageService().getUserRoleForUser(session.user.id);

          return StreamBuilder<String>(
            initialData: cachedRole,
            stream: _roleStream,
            builder: (context, roleSnapshot) {
              final role = roleSnapshot.data ?? cachedRole;

              if (roleSnapshot.connectionState == ConnectionState.waiting &&
                  role == null) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }

              if (role != null) {
                // Initialize notifications once when role is confirmed
                NotificationService.initialize();

                if (role == AppConstants.roleAdmin ||
                    role == AppConstants.roleDriver) {
                  // Gate staff offline sync & customer/supplier directory sync strictly to staff roles
                  SyncService().init();
                  SupplierService().ensureStaffSync();
                  ProfileService().ensureStaffSync();
                }
                if (role == AppConstants.roleDriver) {
                  DriverPermissionService().ensureInitializedForDriver(
                    session.user.id,
                  );
                }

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
          // Clear stream cache on logout
          _roleStream = null;
          _lastUserId = null;
          return const LoginScreen();
        }
      },
    );
  }
}
