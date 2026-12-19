import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/profile.dart';
import '../models/enums.dart';
import 'profile_service.dart';

class CustomerService {
  final _client = Supabase.instance.client;
  final _profileService = ProfileService();

  /// Search customers with live Supabase query and offline fallback.
  Future<List<Profile>> searchCustomers(String query) async {
    if (query.trim().isEmpty) return [];

    try {
      debugPrint('CustomerService: Searching live Supabase for "$query"...');

      // 1. Attempt Live Supabase Query
      final response = await _client
          .from('profiles')
          .select(
            'id, name, phone, address, total_debt, email, role, created_at',
          )
          .eq('role', 'customer')
          .ilike('name', '%$query%')
          .limit(10)
          .timeout(const Duration(seconds: 5));

      debugPrint('CustomerService: Raw response type: ${response.runtimeType}');
      debugPrint('CustomerService: Raw response: $response');

      final List<dynamic> data = response as List<dynamic>;
      debugPrint('CustomerService: Found ${data.length} raw results.');

      final List<Profile> customers = [];
      for (var json in data) {
        try {
          customers.add(Profile.fromJson(json as Map<String, dynamic>));
        } catch (parseError) {
          debugPrint(
            'CustomerService: ERROR parsing profile JSON: $parseError',
          );
          debugPrint('CustomerService: Problematic JSON: $json');
        }
      }

      debugPrint(
        'CustomerService: Successfully parsed ${customers.length} results.',
      );
      return customers;
    } catch (e) {
      debugPrint(
        'CustomerService: Live search failed ($e). Falling back to local cache.',
      );

      // 2. Fallback to Local Cache (ProfileService already handles this)
      final localResults = await _profileService.searchProfiles(
        query,
        role: UserRole.customer,
      );
      debugPrint(
        'CustomerService: Local cache returned ${localResults.length} results.',
      );
      return localResults;
    }
  }

  /// Get a single customer by ID (Online preferred, then offline cache)
  Future<Profile?> getCustomerById(String id) async {
    try {
      final response = await _client
          .from('profiles')
          .select()
          .eq('id', id)
          .single()
          .timeout(const Duration(seconds: 3));
      return Profile.fromJson(response);
    } catch (e) {
      // Fallback to local search if possible
      final local = await _profileService.searchProfiles(
        '',
        role: UserRole.customer,
      );
      try {
        return local.firstWhere((p) => p.id == id);
      } catch (_) {
        return null;
      }
    }
  }
}
