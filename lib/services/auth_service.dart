import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';
import 'database_service.dart';
import 'storage_service.dart';
import 'driver_permission_service.dart';
import 'connectivity_service.dart';
import 'local_storage_service.dart';
import 'persistent_cache_service.dart';
import 'notification_service.dart';
import 'profile_service.dart';
import 'supplier_service.dart';
import 'sync_service.dart';
import '../providers/cart_provider.dart';

class AuthService {
  final SupabaseClient _supabase = Supabase.instance.client;

  static final AuthService _instance = AuthService._internal();
  factory AuthService() => _instance;
  AuthService._internal();

  // --- Streams & Getters ---
  Stream<AuthState> get onAuthStateChange => _supabase.auth.onAuthStateChange;
  User? get currentUser => _supabase.auth.currentUser;
  Session? get currentSession => _supabase.auth.currentSession;

  // --- Auth Actions ---

  Future<void> _verifyActiveAccountAndCacheRole(String uid) async {
    try {
      final profile = await getUserProfileStrict(uid);
      if (profile == null) {
        await signOut();
        throw Exception('Profil utilisateur introuvable.');
      }
      if (profile['is_active'] == false) {
        await signOut();
        throw Exception('Ce compte a été désactivé par l\'administrateur.');
      }
      final serverRole =
          profile['role']?.toString().trim().toLowerCase() ?? '';
      final resolvedRole =
          serverRole.isNotEmpty ? serverRole : AppConstants.roleCustomer;
      await _saveVerifiedRole(resolvedRole, uid, verifiedFromServer: true);
      if (resolvedRole == AppConstants.roleDriver) {
        await DriverPermissionService().ensureInitializedForDriver(uid);
      } else if (resolvedRole == AppConstants.roleCustomer) {
        await DriverPermissionService().clearOnSignOut();
      }
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('désactivé') || msg.contains('introuvable')) {
        rethrow;
      }
      await signOut();
      throw Exception(
        'Vérification du statut du compte impossible. Vérifiez votre connexion Internet.',
      );
    }
  }

  Future<AuthResponse> signIn(String email, String password) async {
    final res = await _supabase.auth.signInWithPassword(
      email: email,
      password: password,
    );
    final uid = res.user?.id;
    if (uid != null) {
      await _verifyActiveAccountAndCacheRole(uid);
    }
    return res;
  }

  Future<AuthResponse> signUp(
    String email,
    String password, {
    Map<String, dynamic>? data,
  }) async {
    return await _supabase.auth.signUp(
      email: email,
      password: password,
      data: data,
    );
  }

  Future<void> signOut() async {
    await NotificationService.clearOnSignOut();
    try {
      await _supabase.auth.signOut();
    } catch (_) {}
    await StorageService().clearUserRole();
    await DriverPermissionService().clearOnSignOut();
    await StorageService().clearSavedCarts();
    CartProvider.resetActive();
    ProfileService.clearMemoryCache();
    SupplierService.clearMemoryCache();
    SyncService().resetOnSignOut();
    await LocalStorageService().clearAllCachedArchives();
    await PersistentCacheService().clearAllUserCaches();
    await DatabaseService().clearUserSessionData();
  }

  Future<void> resetPassword(String email) async {
    await _supabase.auth.resetPasswordForEmail(email);
  }

  Future<void> signInWithOtp(String phone) async {
    await _supabase.auth.signInWithOtp(phone: phone, shouldCreateUser: true);
  }

  Future<AuthResponse> verifyOTP(String phone, String token) async {
    final res = await _supabase.auth.verifyOTP(
      phone: phone,
      token: token,
      type: OtpType.sms,
    );
    final uid = res.user?.id;
    if (uid != null) {
      await _verifyActiveAccountAndCacheRole(uid);
    }
    return res;
  }

  // --- Profile / Role Logic ---

  /// Strict profile fetch that distinguishes missing rows (`null`) from
  /// network/timeout/server errors (rethrows) so callers never downgrade
  /// cached roles offline.
  Future<Map<String, dynamic>?> getUserProfileStrict(String userId) async {
    try {
      final data = await _supabase
          .from(AppConstants.tableProfiles)
          .select('id, name, email, phone, address, wilaya_id, commune_id, role, is_active, created_at, total_debt')
          .eq('id', userId)
          .single()
          .timeout(const Duration(seconds: 8));
      return data;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST116') {
        return null;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> getUserProfile(String userId) async {
    try {
      return await getUserProfileStrict(userId);
    } catch (e) {
      debugPrint("AuthService: Error in getUserProfile for userId $userId: $e");
      return null;
    }
  }

  Future<void> _saveVerifiedRole(
    String role,
    String userId, {
    required bool verifiedFromServer,
  }) async {
    final existing = StorageService().getUserRoleForUser(userId);
    if (!verifiedFromServer &&
        role == AppConstants.roleCustomer &&
        (existing == AppConstants.roleAdmin || existing == AppConstants.roleDriver)) {
      return;
    }
    await StorageService().saveUserRole(
      role,
      userId: userId,
      verifiedFromServer: verifiedFromServer,
    );
  }

  /// Emits the current user's role safely offline-first:
  /// 1. Immediately emits cached role matching [user.id] (if any).
  /// 2. Silently refreshes from Supabase only when online, never overwriting
  ///    a cached `'admin'`/`'driver'` role with `'customer'` on network error.
  /// 3. Refreshes on reconnect and subscribes to live profile role changes.
  Stream<String> get userRoleStream {
    final user = currentUser;
    if (user == null) {
      return Stream.value(AppConstants.roleCustomer);
    }

    final controller = StreamController<String>.broadcast();

    void setupListener() async {
      String? lastEmittedRole = StorageService().getUserRoleForUser(user.id);
      if (lastEmittedRole != null && !controller.isClosed) {
        controller.add(lastEmittedRole);
      }

      Future<void> refreshRoleFromServer() async {
        final isConnected = await ConnectivityService().isConnected();
        if (!isConnected) {
          if (lastEmittedRole == null ||
              StorageService().isCachedRoleStale(user.id)) {
            await signOut();
          }
          return;
        }

        try {
          final profile = await getUserProfileStrict(user.id);
          if (profile != null) {
            if (profile['is_active'] == false) {
              await signOut();
              return;
            }
            final serverRole =
                profile['role']?.toString().trim().toLowerCase() ?? '';
            final resolvedRole = serverRole.isNotEmpty
                ? serverRole
                : AppConstants.roleCustomer;
            await _saveVerifiedRole(
              resolvedRole,
              user.id,
              verifiedFromServer: true,
            );
            if (!controller.isClosed && resolvedRole != lastEmittedRole) {
              lastEmittedRole = resolvedRole;
              controller.add(resolvedRole);
            }
          } else {
            await signOut();
          }
        } catch (e) {
          debugPrint("AuthService: Preserving role '$lastEmittedRole' on offline/fetch error: $e");
          if (lastEmittedRole == null ||
              StorageService().isCachedRoleStale(user.id)) {
            await signOut();
          }
        }
      }

      bool receivedStreamEvent = false;

      final connSub = ConnectivityService().connectivityStream.listen((results) {
        final online = results.any((res) => res != ConnectivityResult.none);
        if (online && !receivedStreamEvent) {
          refreshRoleFromServer();
        }
      });

      final subscription = _supabase
          .from(AppConstants.tableProfiles)
          .stream(primaryKey: ['id'])
          .eq('id', user.id)
          .listen(
            (data) {
              receivedStreamEvent = true;
              // Ignore stale events if active user changed
              if (_supabase.auth.currentUser?.id != user.id) return;
              if (data.isNotEmpty) {
                if (data.first['is_active'] == false) {
                  signOut();
                  return;
                }
                final rawRole = data.first['role']?.toString().trim().toLowerCase();
                if (rawRole != null && rawRole.isNotEmpty) {
                  _saveVerifiedRole(rawRole, user.id, verifiedFromServer: true);
                  if (!controller.isClosed && rawRole != lastEmittedRole) {
                    lastEmittedRole = rawRole;
                    controller.add(rawRole);
                  }
                }
              } else {
                signOut();
              }
            },
            onError: (error) {
              debugPrint("AuthService: Real-time role subscription warning: $error");
              if (!receivedStreamEvent) {
                refreshRoleFromServer();
              }
            },
          );

      // If offline and no valid/non-stale cached role exists, fail closed cleanly;
      // if online without cached role, stream delivers the initial snapshot.
      if ((lastEmittedRole == null ||
              StorageService().isCachedRoleStale(user.id)) &&
          !await ConnectivityService().isConnected()) {
        await signOut();
      }

      controller.onCancel = () {
        connSub.cancel();
        subscription.cancel();
        controller.close();
      };
    }

    setupListener();
    return controller.stream;
  }

  /// Returns the role string (e.g. 'admin', 'driver', 'customer')
  /// Preserves cached role on offline/network errors and defaults to 'customer' only if uncached.
  Future<String> getUserRole() async {
    final user = currentUser;
    if (user == null) {
      await StorageService().clearUserRole();
    await DriverPermissionService().clearOnSignOut();
      return AppConstants.roleCustomer;
    }

    final isConnected = await ConnectivityService().isConnected();
    final localRole = StorageService().getUserRoleForUser(user.id);

    if (isConnected) {
      try {
        final profile = await getUserProfileStrict(user.id);
        if (profile != null) {
          if (profile['is_active'] == false) {
            await signOut();
            return AppConstants.roleCustomer;
          }
          final serverRole = profile['role']?.toString().trim().toLowerCase() ?? '';
          final role = serverRole.isNotEmpty ? serverRole : AppConstants.roleCustomer;

          await _saveVerifiedRole(role, user.id, verifiedFromServer: true);
          return role;
        } else {
          await signOut();
          return AppConstants.roleCustomer;
        }
      } catch (e) {
        debugPrint("AuthService: Preserving cached role '$localRole' on error: $e");
      }
    }

    if (localRole == null || StorageService().isCachedRoleStale(user.id)) {
      await signOut();
      return AppConstants.roleCustomer;
    }
    return localRole;
  }
}
