import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';
import 'profile_service.dart';
import 'supplier_service.dart';

class DirectoryCounts {
  final int staffCount;
  final int activeStaffCount;
  final int customerCount;
  final int supplierCount;

  const DirectoryCounts({
    this.staffCount = 0,
    this.activeStaffCount = 0,
    this.customerCount = 0,
    this.supplierCount = 0,
  });

  factory DirectoryCounts.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const DirectoryCounts();
    return DirectoryCounts(
      staffCount: (json['staff_count'] as num?)?.toInt() ?? 0,
      activeStaffCount: (json['active_staff_count'] as num?)?.toInt() ?? 0,
      customerCount: (json['customer_count'] as num?)?.toInt() ?? 0,
      supplierCount: (json['supplier_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class DirectoryMember {
  final String id;
  final String name;
  final String? email;
  final String? phone;
  final String? address;
  final String role;
  final bool isActive;
  final int? wilayaId;
  final String? wilayaName;
  final int? communeId;
  final String? communeName;
  final String? contactName;
  final String? rc;
  final String? nif;
  final double totalDebt;

  const DirectoryMember({
    required this.id,
    required this.name,
    this.email,
    this.phone,
    this.address,
    required this.role,
    this.isActive = true,
    this.wilayaId,
    this.wilayaName,
    this.communeId,
    this.communeName,
    this.contactName,
    this.rc,
    this.nif,
    this.totalDebt = 0.0,
  });

  factory DirectoryMember.fromJson(Map<String, dynamic> json) {
    return DirectoryMember(
      id: json['id']?.toString() ?? '',
      name: (json['name']?.toString() ?? '').trim(),
      email: json['email']?.toString(),
      phone: json['phone']?.toString(),
      address: json['address']?.toString(),
      role: json['role']?.toString() ?? 'customer',
      isActive: json['is_active'] as bool? ?? true,
      wilayaId: (json['wilaya_id'] as num?)?.toInt(),
      wilayaName: json['wilaya_name']?.toString(),
      communeId: (json['commune_id'] as num?)?.toInt(),
      communeName: json['commune_name']?.toString(),
      contactName: json['contact_name']?.toString(),
      rc: json['rc']?.toString(),
      nif: json['nif']?.toString(),
      totalDebt: (json['total_debt'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AdminDirectoryWorkspace {
  final DirectoryCounts counts;
  final List<DirectoryMember> items;
  final int totalCount;
  final int page;
  final bool hasMore;
  final bool isFromCache;

  const AdminDirectoryWorkspace({
    this.counts = const DirectoryCounts(),
    this.items = const [],
    this.totalCount = 0,
    this.page = 1,
    this.hasMore = false,
    this.isFromCache = false,
  });

  factory AdminDirectoryWorkspace.fromJson(
    Map<String, dynamic> json, {
    bool isFromCache = false,
  }) {
    final itemsRaw = json['items'] as List<dynamic>? ?? const [];
    return AdminDirectoryWorkspace(
      counts: json['counts'] is Map
          ? DirectoryCounts.fromJson(
              Map<String, dynamic>.from(json['counts'] as Map),
            )
          : const DirectoryCounts(),
      items: itemsRaw
          .whereType<Map>()
          .map((e) => DirectoryMember.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      page: (json['page'] as num?)?.toInt() ?? 1,
      hasMore: json['has_more'] as bool? ?? false,
      isFromCache: isFromCache,
    );
  }
}

class AdminDirectoryService {
  static final AdminDirectoryService _instance =
      AdminDirectoryService._internal();
  factory AdminDirectoryService() => _instance;
  AdminDirectoryService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final PersistentCacheService _cache = PersistentCacheService();

  String _cacheKey(String tab) => 'admin_directory_tab_$tab';

  Future<AdminDirectoryWorkspace?> getCachedWorkspace(String tab) async {
    try {
      final raw = await _cache.getCache(_cacheKey(tab));
      if (raw is Map) {
        return AdminDirectoryWorkspace.fromJson(
          Map<String, dynamic>.from(raw),
          isFromCache: true,
        );
      }
    } catch (e) {
      debugPrint('AdminDirectoryService cache read error: $e');
    }
    return null;
  }

  Future<AdminDirectoryWorkspace> getWorkspace({
    required String tab,
    String? search,
    int page = 1,
    int pageSize = 30,
  }) async {
    final isDefault = (search == null || search.trim().isEmpty) && page == 1;
    if (!await _connectivity.isConnected()) {
      final cached = await getCachedWorkspace(tab);
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : répertoire indisponible.');
    }

    try {
      final response = await _supabase.rpc(
        'get_admin_directory_workspace',
        params: {
          'p_tab': tab,
          'p_search': search?.trim().isNotEmpty == true ? search!.trim() : null,
          'p_page': page,
          'p_page_size': pageSize,
        },
      ).timeout(const Duration(seconds: 12));

      final map = Map<String, dynamic>.from(response as Map);
      if (isDefault) {
        await _cache.setCache(_cacheKey(tab), map);
      }
      return AdminDirectoryWorkspace.fromJson(map, isFromCache: false);
    } catch (e) {
      if (isDefault) {
        final cached = await getCachedWorkspace(tab);
        if (cached != null) return cached;
      }
      rethrow;
    }
  }

  Future<void> updateStaffMember({
    required String userId,
    String? role,
    bool? isActive,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour modifier l\'équipe.');
    }
    await _supabase.rpc(
      'admin_update_staff_member',
      params: {
        'p_user_id': userId,
        'p_role': role,
        'p_is_active': isActive,
      },
    ).timeout(const Duration(seconds: 10));
  }

  Future<DirectoryMember> upsertParty({
    String? id,
    required String partyType,
    required String name,
    String? phone,
    String? address,
    int? wilayaId,
    int? communeId,
    String? contactName,
    String? rc,
    String? nif,
  }) async {
    if (!await _connectivity.isConnected()) {
      throw Exception('Connexion internet requise pour enregistrer ce tiers.');
    }
    final res = await _supabase.rpc(
      'admin_upsert_party_profile',
      params: {
        'p_id': id,
        'p_party_type': partyType,
        'p_name': name.trim(),
        'p_phone': phone?.trim(),
        'p_address': address?.trim(),
        'p_wilaya_id': wilayaId,
        'p_commune_id': communeId,
        'p_contact_name': contactName?.trim(),
        'p_rc': rc?.trim(),
        'p_nif': nif?.trim(),
      },
    ).timeout(const Duration(seconds: 10));

    // Refresh incremental caches quietly in background
    if (partyType == 'customer') {
      ProfileService().syncCustomers();
    } else if (partyType == 'supplier') {
      SupplierService().syncSuppliers();
    }

    return DirectoryMember.fromJson(Map<String, dynamic>.from(res as Map));
  }
}
