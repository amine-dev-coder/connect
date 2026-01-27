import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/profile.dart';
import '../models/enums.dart';

class ProfileService {
  final SupabaseClient _client = Supabase.instance.client;

  Future<Profile?> getProfile(String userId) async {
    try {
      final dynamic data =
          await _client.from('profiles').select().eq('id', userId).single();
      return Profile.fromJson(data as Map<String, dynamic>);
    } catch (e) {
      // Return null or rethrow based on app needs.
      return null;
    }
  }

  Future<void> updateProfile(Profile profile) async {
    await _client.from('profiles').update({
      'name': profile.name,
      'phone': profile.phone,
      'address': profile.address,
    }).eq('id', profile.id);
  }

  Future<Profile?> getOrCreateWalkInCustomer() async {
    try {
      // 1. Try to find existing "Walk-in" customer by email
      final dynamic data = await _client
          .from('profiles')
          .select()
          .eq('email', 'walkin@storeflow.com')
          .maybeSingle();

      if (data != null) {
        return Profile.fromJson(data as Map<String, dynamic>);
      }

      return null;
    } catch (e) {
      return null;
    }
  }

  Future<List<Profile>> searchProfiles(String query, {UserRole? role}) async {
    if (query.isEmpty) return [];

    try {
      var queryBuilder = _client
          .from('profiles')
          .select()
          .or('name.ilike.%$query%,phone.ilike.%$query%');

      if (role != null) {
        queryBuilder = queryBuilder.eq('role', role.toMap);
      }

      final data = await queryBuilder.limit(10);

      return (data as List).map((e) => Profile.fromJson(e)).toList();
    } catch (e) {
      print('Error searching profiles: $e');
      return [];
    }
  }
}
