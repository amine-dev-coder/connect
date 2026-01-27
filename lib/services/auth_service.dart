import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/constants.dart';
import 'storage_service.dart';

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

  Future<AuthResponse> signIn(String email, String password) async {
    return await _supabase.auth.signInWithPassword(
      email: email,
      password: password,
    );
  }

  Future<AuthResponse> signUp(String email, String password) async {
    return await _supabase.auth.signUp(
      email: email,
      password: password,
    );
  }

  Future<void> signOut() async {
    await _supabase.auth.signOut();
    await StorageService().clearUserRole();
  }

  Future<void> resetPassword(String email) async {
    await _supabase.auth.resetPasswordForEmail(email);
  }

  Future<void> signInWithOtp(String phone) async {
    await _supabase.auth.signInWithOtp(
      phone: phone,
      shouldCreateUser: true,
    );
  }

  Future<AuthResponse> verifyOTP(String phone, String token) async {
    return await _supabase.auth.verifyOTP(
      phone: phone,
      token: token,
      type: OtpType.sms,
    );
  }

  // --- Profile / Role Logic ---

  Future<Map<String, dynamic>?> getUserProfile(String userId) async {
    try {
      final data = await _supabase
          .from(AppConstants.tableProfiles)
          .select()
          .eq('id', userId)
          .single();
      return data;
    } catch (e) {
      // Return null or rethrow depending on strictness.
      // For now, logging and returning null allows handling "profile not found".
      return null;
    }
  }

  /// Returns the role string (e.g. 'admin', 'driver', 'customer')
  /// Defaults to 'customer' if profile missing or no role specified.
  Future<String> getUserRole() async {
    final user = currentUser;
    if (user == null) {
      await StorageService().clearUserRole();
      return AppConstants.roleCustomer;
    }

    // 1. Check local storage first (for offline support)
    final localRole = StorageService().getUserRole();
    if (localRole != null) {
      return localRole;
    }

    // 2. Fallback to Supabase if online
    final profile = await getUserProfile(user.id);
    final role = profile?['role'] ?? AppConstants.roleCustomer;

    // 3. Persist fetched role locally
    await StorageService().saveUserRole(role);

    return role;
  }
}
