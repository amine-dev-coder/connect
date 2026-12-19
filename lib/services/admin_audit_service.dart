import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/date_logic.dart';
import 'connectivity_service.dart';
import 'persistent_cache_service.dart';

class BackupJobRecord {
  final String id;
  final String action;
  final String status;
  final String? backupFilename;
  final String? preRestoreFilename;
  final String requestedByName;
  final String? errorMessage;
  final DateTime? createdAt;
  final DateTime? completedAt;

  const BackupJobRecord({
    required this.id,
    required this.action,
    required this.status,
    this.backupFilename,
    this.preRestoreFilename,
    this.requestedByName = 'Système',
    this.errorMessage,
    this.createdAt,
    this.completedAt,
  });

  factory BackupJobRecord.fromJson(Map<String, dynamic> json) {
    return BackupJobRecord(
      id: json['id']?.toString() ?? '',
      action: json['action']?.toString() ?? 'backup',
      status: json['status']?.toString() ?? 'unknown',
      backupFilename: json['backup_filename']?.toString(),
      preRestoreFilename: json['pre_restore_filename']?.toString(),
      requestedByName:
          json['requested_by_name']?.toString().trim().isNotEmpty == true
              ? json['requested_by_name'].toString().trim()
              : 'Système',
      errorMessage: json['error_message']?.toString(),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      completedAt: json['completed_at'] != null
          ? DateTime.tryParse(json['completed_at'].toString())
          : null,
    );
  }
}

class BackupHealthSummary {
  final String healthStatus;
  final String healthMessage;
  final double? ageHours;
  final int totalBackups30d;
  final int failedJobs30d;
  final BackupJobRecord? latestCompleted;
  final BackupJobRecord? latestJob;
  final List<BackupJobRecord> recentJobs;

  const BackupHealthSummary({
    this.healthStatus = 'warning',
    this.healthMessage = 'État inconnu',
    this.ageHours,
    this.totalBackups30d = 0,
    this.failedJobs30d = 0,
    this.latestCompleted,
    this.latestJob,
    this.recentJobs = const [],
  });

  factory BackupHealthSummary.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const BackupHealthSummary();
    final recentRaw = json['recent_jobs'] as List<dynamic>? ?? const [];
    return BackupHealthSummary(
      healthStatus: json['health_status']?.toString() ?? 'warning',
      healthMessage:
          json['health_message']?.toString() ?? 'État de sauvegarde inconnu',
      ageHours: (json['age_hours'] as num?)?.toDouble(),
      totalBackups30d: (json['total_backups_30d'] as num?)?.toInt() ?? 0,
      failedJobs30d: (json['failed_jobs_30d'] as num?)?.toInt() ?? 0,
      latestCompleted: json['latest_completed'] is Map
          ? BackupJobRecord.fromJson(
              Map<String, dynamic>.from(json['latest_completed'] as Map),
            )
          : null,
      latestJob: json['latest_job'] is Map
          ? BackupJobRecord.fromJson(
              Map<String, dynamic>.from(json['latest_job'] as Map),
            )
          : null,
      recentJobs: recentRaw
          .whereType<Map>()
          .map((e) => BackupJobRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class AuditOperatorOption {
  final String id;
  final String name;
  final String role;

  const AuditOperatorOption({
    required this.id,
    required this.name,
    required this.role,
  });

  factory AuditOperatorOption.fromJson(Map<String, dynamic> json) {
    return AuditOperatorOption(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Système',
      role: json['role']?.toString() ?? '',
    );
  }
}

class AuditLogEntry {
  final String id;
  final String source;
  final String entityType;
  final String? entityId;
  final String docRef;
  final String actionType;
  final String? operatorId;
  final String operatorName;
  final String? oldStatus;
  final String? newStatus;
  final String? reason;
  final Map<String, dynamic> metadata;
  final DateTime? occurredAt;

  const AuditLogEntry({
    required this.id,
    required this.source,
    required this.entityType,
    this.entityId,
    required this.docRef,
    required this.actionType,
    this.operatorId,
    required this.operatorName,
    this.oldStatus,
    this.newStatus,
    this.reason,
    this.metadata = const {},
    this.occurredAt,
  });

  factory AuditLogEntry.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['metadata'];
    return AuditLogEntry(
      id: json['id']?.toString() ?? '',
      source: json['source']?.toString() ?? 'transactions',
      entityType: json['entity_type']?.toString() ?? 'transaction',
      entityId: json['entity_id']?.toString(),
      docRef: json['doc_ref']?.toString() ?? '#TX',
      actionType: json['action_type']?.toString() ?? 'EVENT',
      operatorId: json['operator_id']?.toString(),
      operatorName: json['operator_name']?.toString() ?? 'Système',
      oldStatus: json['old_status']?.toString(),
      newStatus: json['new_status']?.toString(),
      reason: json['reason']?.toString(),
      metadata: rawMeta is Map
          ? Map<String, dynamic>.from(rawMeta)
          : const {},
      occurredAt: json['occurred_at'] != null
          ? DateTime.tryParse(json['occurred_at'].toString())
          : null,
    );
  }
}

class AdminAuditWorkspace {
  final BackupHealthSummary backupHealth;
  final int totalCount;
  final int txEventsCount;
  final int cashEventsCount;
  final List<AuditOperatorOption> operators;
  final List<String> actionTypes;
  final List<AuditLogEntry> logs;
  final int page;
  final bool hasMore;
  final bool isFromCache;

  const AdminAuditWorkspace({
    this.backupHealth = const BackupHealthSummary(),
    this.totalCount = 0,
    this.txEventsCount = 0,
    this.cashEventsCount = 0,
    this.operators = const [],
    this.actionTypes = const [],
    this.logs = const [],
    this.page = 1,
    this.hasMore = false,
    this.isFromCache = false,
  });

  factory AdminAuditWorkspace.fromJson(
    Map<String, dynamic> json, {
    bool isFromCache = false,
  }) {
    final summary = json['audit_summary'] is Map
        ? Map<String, dynamic>.from(json['audit_summary'] as Map)
        : const <String, dynamic>{};
    final opsRaw = summary['operators'] as List<dynamic>? ?? const [];
    final actRaw = summary['action_types'] as List<dynamic>? ?? const [];
    final logsRaw = json['logs'] as List<dynamic>? ?? const [];

    return AdminAuditWorkspace(
      backupHealth: json['backup_health'] is Map
          ? BackupHealthSummary.fromJson(
              Map<String, dynamic>.from(json['backup_health'] as Map),
            )
          : const BackupHealthSummary(),
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      txEventsCount: (summary['tx_events_count'] as num?)?.toInt() ?? 0,
      cashEventsCount: (summary['cash_events_count'] as num?)?.toInt() ?? 0,
      operators: opsRaw
          .whereType<Map>()
          .map((e) => AuditOperatorOption.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      actionTypes: actRaw.map((e) => e.toString()).toList(),
      logs: logsRaw
          .whereType<Map>()
          .map((e) => AuditLogEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      page: (json['page'] as num?)?.toInt() ?? 1,
      hasMore: json['has_more'] as bool? ?? false,
      isFromCache: isFromCache,
    );
  }
}

class AdminAuditService {
  static final AdminAuditService _instance = AdminAuditService._internal();
  factory AdminAuditService() => _instance;
  AdminAuditService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final ConnectivityService _connectivity = ConnectivityService();
  final PersistentCacheService _cache = PersistentCacheService();

  static const String _baseCacheKey = 'admin_audit_health_default_v1';

  Future<AdminAuditWorkspace?> getCachedWorkspace() async {
    try {
      final raw = await _cache.getCache(_baseCacheKey);
      if (raw is Map) {
        return AdminAuditWorkspace.fromJson(
          Map<String, dynamic>.from(raw),
          isFromCache: true,
        );
      }
    } catch (e) {
      debugPrint('AdminAuditService cache read error: $e');
    }
    return null;
  }

  Future<AdminAuditWorkspace> getWorkspace({
    String source = 'all',
    String? action,
    String? operatorId,
    DateTime? startDate,
    DateTime? endDate,
    String? search,
    int page = 1,
    int pageSize = 25,
  }) async {
    final isDefaultQuery = source == 'all' &&
        (action == null || action.isEmpty) &&
        (operatorId == null || operatorId.isEmpty) &&
        startDate == null &&
        endDate == null &&
        (search == null || search.trim().isEmpty) &&
        page == 1;

    if (!await _connectivity.isConnected()) {
      final cached = await getCachedWorkspace();
      if (cached != null) return cached;
      throw Exception('Mode hors-ligne : aucune donnée d\'audit en cache.');
    }

    try {
      final response = await _supabase.rpc(
        'get_admin_audit_and_health_workspace',
        params: {
          'p_source': source,
          'p_action': action,
          'p_operator_id': operatorId,
          'p_start_date':
              startDate != null ? DateLogic.toDzSqlDate(startDate) : null,
          'p_end_date': endDate != null ? DateLogic.toDzSqlDate(endDate) : null,
          'p_search': search?.trim().isNotEmpty == true ? search!.trim() : null,
          'p_page': page,
          'p_page_size': pageSize,
        },
      ).timeout(const Duration(seconds: 12));

      final map = Map<String, dynamic>.from(response as Map);
      if (isDefaultQuery) {
        await _cache.setCache(_baseCacheKey, map);
      }
      return AdminAuditWorkspace.fromJson(map, isFromCache: false);
    } catch (e) {
      if (isDefaultQuery) {
        final cached = await getCachedWorkspace();
        if (cached != null) return cached;
      }
      rethrow;
    }
  }
}
