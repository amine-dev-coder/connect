import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/enums.dart';
import '../models/profile.dart';
import '../utils/constants.dart';
import 'connectivity_service.dart';
import 'database_service.dart';
import 'persistent_cache_service.dart';
import 'rpc_retry_helper.dart';

String cleanDebtPartyName(String? raw) {
  if (raw == null) return '';
  return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}

double _toDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0.0;
}

int _toInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

String? _cleanNullable(dynamic value) {
  if (value == null) return null;
  final s = value.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.isEmpty ? null : s;
}

class DebtSummary {
  final double totalDebt;
  final int debtorCount;
  final int openInvoicesCount;
  final int overdue30Count;
  final double overdue30Total;
  final int overdue60Count;
  final double overdue60Total;
  final int advanceCreditCount;
  final double advanceCreditTotal;
  final double reconciledOpenInvoicesTotal;

  const DebtSummary({
    this.totalDebt = 0.0,
    this.debtorCount = 0,
    this.openInvoicesCount = 0,
    this.overdue30Count = 0,
    this.overdue30Total = 0.0,
    this.overdue60Count = 0,
    this.overdue60Total = 0.0,
    this.advanceCreditCount = 0,
    this.advanceCreditTotal = 0.0,
    this.reconciledOpenInvoicesTotal = 0.0,
  });

  factory DebtSummary.fromJson(Map<String, dynamic> json) {
    return DebtSummary(
      totalDebt: _toDouble(json['total_debt']),
      debtorCount: _toInt(json['debtor_count']),
      openInvoicesCount: _toInt(json['open_invoices_count']),
      overdue30Count: _toInt(json['overdue_30_count']),
      overdue30Total: _toDouble(json['overdue_30_total']),
      overdue60Count: _toInt(json['overdue_60_count']),
      overdue60Total: _toDouble(json['overdue_60_total']),
      advanceCreditCount: _toInt(json['advance_credit_count']),
      advanceCreditTotal: _toDouble(json['advance_credit_total']),
      reconciledOpenInvoicesTotal: _toDouble(
        json['reconciled_open_invoices_total'],
      ),
    );
  }
}

class DebtOpenRegister {
  final String id;
  final String type;
  final String? driverId;
  final String driverName;
  final String shortLabel;
  final double currentBalance;
  final String? date;

  const DebtOpenRegister({
    required this.id,
    required this.type,
    this.driverId,
    required this.driverName,
    required this.shortLabel,
    required this.currentBalance,
    this.date,
  });

  bool get isAdmin => type == 'admin';

  factory DebtOpenRegister.fromJson(Map<String, dynamic> json) {
    return DebtOpenRegister(
      id: json['id']?.toString() ?? '',
      type: json['type']?.toString() ?? 'driver',
      driverId: json['driver_id']?.toString(),
      driverName: _cleanNullable(json['driver_name']) ?? 'Système',
      shortLabel: _cleanNullable(json['short_label']) ?? 'Caisse',
      currentBalance: _toDouble(json['current_balance']),
      date: json['date']?.toString(),
    );
  }
}

class DebtOpenInvoice {
  final String id;
  final String docRef;
  final DateTime createdAt;
  final double totalAmount;
  final double amountPaid;
  final double remainingAmount;
  final int ageDays;
  final String driverName;

  const DebtOpenInvoice({
    required this.id,
    required this.docRef,
    required this.createdAt,
    required this.totalAmount,
    required this.amountPaid,
    required this.remainingAmount,
    required this.ageDays,
    required this.driverName,
  });

  factory DebtOpenInvoice.fromJson(Map<String, dynamic> json) {
    final parsedDate = DateTime.tryParse(json['created_at']?.toString() ?? '');
    return DebtOpenInvoice(
      id: json['id']?.toString() ?? '',
      docRef: json['doc_ref']?.toString() ?? '',
      createdAt: (parsedDate ?? DateTime.now()).toLocal(),
      totalAmount: _toDouble(json['total_amount']),
      amountPaid: _toDouble(json['amount_paid']),
      remainingAmount: _toDouble(json['remaining_amount']),
      ageDays: _toInt(json['age_days']),
      driverName: _cleanNullable(json['driver_name']) ?? 'Bureau',
    );
  }
}

class DebtPartyItem {
  final String id;
  final String name;
  final String? phone;
  final String? email;
  final String? address;
  final int? wilayaId;
  final String? wilayaName;
  final double totalDebt;
  final String? rc;
  final String? nif;
  final String? contactName;
  final int openInvoicesCount;
  final double reconciledOpenInvoicesTotal;
  final DateTime? oldestUnpaidDate;
  final int maxAgeDays;
  final DateTime? lastPaymentDate;
  final double? lastPaymentAmount;
  final List<DebtOpenInvoice> openInvoices;

  const DebtPartyItem({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.address,
    this.wilayaId,
    this.wilayaName,
    required this.totalDebt,
    this.rc,
    this.nif,
    this.contactName,
    required this.openInvoicesCount,
    required this.reconciledOpenInvoicesTotal,
    this.oldestUnpaidDate,
    required this.maxAgeDays,
    this.lastPaymentDate,
    this.lastPaymentAmount,
    required this.openInvoices,
  });

  double get unallocatedBalance => double.parse(
    (totalDebt - reconciledOpenInvoicesTotal).toStringAsFixed(2),
  );

  bool get hasUnallocatedBalance => unallocatedBalance.abs() >= 0.01;

  String get initials {
    final cleaned = cleanDebtPartyName(name);
    if (cleaned.isEmpty) return '?';
    final parts = cleaned.split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.length >= 2) {
      return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
    }
    return cleaned.substring(0, cleaned.length >= 2 ? 2 : 1).toUpperCase();
  }

  Profile toProfile(String partyType) {
    return Profile(
      id: id,
      name: name,
      email: email ?? '',
      phone: phone,
      address: address,
      wilayaId: wilayaId,
      role: UserRoleExtension.fromMap(partyType),
      createdAt: oldestUnpaidDate ?? DateTime.now(),
      totalDebt: totalDebt,
    );
  }

  factory DebtPartyItem.fromJson(Map<String, dynamic> json) {
    final rawInvoices = json['open_invoices'] as List<dynamic>? ?? const [];
    return DebtPartyItem(
      id: json['id']?.toString() ?? '',
      name: cleanDebtPartyName(json['name']?.toString()),
      phone: _cleanNullable(json['phone']),
      email: _cleanNullable(json['email']),
      address: _cleanNullable(json['address']),
      wilayaId: json['wilaya_id'] != null
          ? int.tryParse(json['wilaya_id'].toString())
          : null,
      wilayaName: _cleanNullable(json['wilaya_name']),
      totalDebt: _toDouble(json['total_debt']),
      rc: _cleanNullable(json['rc']),
      nif: _cleanNullable(json['nif']),
      contactName: _cleanNullable(json['contact_name']),
      openInvoicesCount: _toInt(json['open_invoices_count']),
      reconciledOpenInvoicesTotal: _toDouble(
        json['reconciled_open_invoices_total'],
      ),
      oldestUnpaidDate: json['oldest_unpaid_date'] != null
          ? DateTime.tryParse(json['oldest_unpaid_date'].toString())?.toLocal()
          : null,
      maxAgeDays: _toInt(json['max_age_days']),
      lastPaymentDate: json['last_payment_date'] != null
          ? DateTime.tryParse(json['last_payment_date'].toString())?.toLocal()
          : null,
      lastPaymentAmount: json['last_payment_amount'] != null
          ? _toDouble(json['last_payment_amount'])
          : null,
      openInvoices: rawInvoices
          .whereType<Map>()
          .map((e) => DebtOpenInvoice.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class DebtsWorkspaceResult {
  final DebtSummary summary;
  final int totalCount;
  final double filteredDebtSum;
  final List<DebtPartyItem> items;
  final List<DebtOpenRegister> openRegisters;
  final bool fromCache;

  const DebtsWorkspaceResult({
    required this.summary,
    required this.totalCount,
    required this.filteredDebtSum,
    required this.items,
    required this.openRegisters,
    this.fromCache = false,
  });

  factory DebtsWorkspaceResult.fromJson(
    Map<String, dynamic> json, {
    bool fromCache = false,
  }) {
    final summaryMap = json['summary'] is Map
        ? Map<String, dynamic>.from(json['summary'] as Map)
        : <String, dynamic>{};
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    final rawRegisters = json['open_registers'] as List<dynamic>? ?? const [];

    return DebtsWorkspaceResult(
      summary: DebtSummary.fromJson(summaryMap),
      totalCount: _toInt(json['total_count']),
      filteredDebtSum: _toDouble(json['filtered_debt_sum']),
      items: rawItems
          .whereType<Map>()
          .map((e) => DebtPartyItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      openRegisters: rawRegisters
          .whereType<Map>()
          .map((e) => DebtOpenRegister.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      fromCache: fromCache,
    );
  }
}

class PartyPaymentHistoryItem {
  final String id;
  final String docRef;
  final DateTime createdAt;
  final double amount;
  final String paymentMethod;
  final String source;
  final String? parentTransactionId;
  final String? parentDocRef;
  final double debtBefore;
  final double debtAfter;
  final String? notes;
  final String driverName;

  const PartyPaymentHistoryItem({
    required this.id,
    required this.docRef,
    required this.createdAt,
    required this.amount,
    required this.paymentMethod,
    required this.source,
    this.parentTransactionId,
    this.parentDocRef,
    required this.debtBefore,
    required this.debtAfter,
    this.notes,
    required this.driverName,
  });

  bool get isExclusive => source == 'exclusive_payment';

  String get imputationLabel {
    if (isExclusive && parentDocRef != null && parentDocRef!.isNotEmpty) {
      return 'Exclusif $parentDocRef';
    }
    return 'Imputation FIFO';
  }

  factory PartyPaymentHistoryItem.fromJson(Map<String, dynamic> json) {
    final parsed = DateTime.tryParse(json['created_at']?.toString() ?? '');
    return PartyPaymentHistoryItem(
      id: json['id']?.toString() ?? '',
      docRef: json['doc_ref']?.toString() ?? '',
      createdAt: (parsed ?? DateTime.now()).toLocal(),
      amount: _toDouble(json['amount']),
      paymentMethod: _cleanNullable(json['payment_method']) ?? 'Espèces',
      source: _cleanNullable(json['source']) ?? 'fifo_payment',
      parentTransactionId: json['parent_transaction_id']?.toString(),
      parentDocRef: _cleanNullable(json['parent_doc_ref']),
      debtBefore: _toDouble(json['debt_before']),
      debtAfter: _toDouble(json['debt_after']),
      notes: _cleanNullable(json['notes']),
      driverName: _cleanNullable(json['driver_name']) ?? 'Bureau',
    );
  }
}

class PartyDebtDetailsResult {
  final DebtPartyItem party;
  final List<PartyPaymentHistoryItem> recentPayments;
  final List<DebtOpenRegister> openRegisters;
  final bool fromCache;

  const PartyDebtDetailsResult({
    required this.party,
    required this.recentPayments,
    required this.openRegisters,
    this.fromCache = false,
  });

  factory PartyDebtDetailsResult.fromJson(
    Map<String, dynamic> json, {
    bool fromCache = false,
  }) {
    final partyMap = json['party'] is Map
        ? Map<String, dynamic>.from(json['party'] as Map)
        : <String, dynamic>{};
    final rawPayments = json['recent_payments'] as List<dynamic>? ?? const [];
    final rawRegisters = json['open_registers'] as List<dynamic>? ?? const [];

    return PartyDebtDetailsResult(
      party: DebtPartyItem.fromJson(partyMap),
      recentPayments: rawPayments
          .whereType<Map>()
          .map(
            (e) =>
                PartyPaymentHistoryItem.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      openRegisters: rawRegisters
          .whereType<Map>()
          .map((e) => DebtOpenRegister.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      fromCache: fromCache,
    );
  }
}

class DebtPaymentResult {
  final bool success;
  final String transactionId;
  final double oldDebt;
  final double newDebt;
  final double amountAllocated;
  final String? registerId;
  final String? message;

  const DebtPaymentResult({
    required this.success,
    required this.transactionId,
    required this.oldDebt,
    required this.newDebt,
    required this.amountAllocated,
    this.registerId,
    this.message,
  });
}

class DebtService {
  final SupabaseClient _supabase = Supabase.instance.client;
  final PersistentCacheService _persistentCache = PersistentCacheService();
  final ConnectivityService _connectivity = ConnectivityService();

  static final DebtService _instance = DebtService._internal();
  factory DebtService() => _instance;
  DebtService._internal();

  static const int defaultPageSize = 30;

  String _workspaceCacheKey(String partyType) => 'debts_workspace_$partyType';
  String _partyDetailCacheKey(String partyType, String partyId) =>
      'party_debt_detail_${partyType}_$partyId';

  Future<void> _invalidatePaymentCaches({
    required String partyType,
    required String partyId,
    required double? newDebt,
    String? actorId,
  }) async {
    try {
      await _persistentCache.clearCache(_workspaceCacheKey(partyType));
      await _persistentCache.clearCache(
        _partyDetailCacheKey(partyType, partyId),
      );
      await _persistentCache.clearCache('admin_register_snapshot');
      await _persistentCache.clearCache('system_open_registers');
      if (actorId != null && actorId.isNotEmpty) {
        await _persistentCache.clearCache('driver_dashboard_workspace_$actorId');
        await _persistentCache.clearCache('driver_kpi_progress_$actorId');
      }
      if (newDebt != null && partyId.isNotEmpty) {
        final db = await DatabaseService().database;
        await db.update(
          DbConstants.profiles,
          {'total_debt': newDebt},
          where: 'id = ?',
          whereArgs: [partyId],
        );
      }
    } catch (e) {
      debugPrint('DebtService cache invalidation warning: $e');
    }
  }

  Future<DebtsWorkspaceResult?> getCachedWorkspace(String partyType) async {
    try {
      final cached = await _persistentCache.getCache(
        _workspaceCacheKey(partyType),
      );
      if (cached is Map) {
        return DebtsWorkspaceResult.fromJson(
          Map<String, dynamic>.from(cached),
          fromCache: true,
        );
      }
    } catch (e) {
      debugPrint('Error reading cached debts workspace: $e');
    }
    return null;
  }

  Future<DebtsWorkspaceResult> getDebtsWorkspace({
    required String partyType,
    String filterMode = 'debtors',
    String? search,
    String sortBy = 'debt_desc',
    int minAgeDays = 0,
    int page = 1,
    int pageSize = defaultPageSize,
  }) async {
    final trimmedSearch = search?.trim();
    final response = await _supabase.rpc(
      'get_debts_workspace',
      params: {
        'p_party_type': partyType,
        'p_filter_mode': filterMode,
        'p_search': (trimmedSearch == null || trimmedSearch.isEmpty)
            ? null
            : trimmedSearch,
        'p_sort_by': sortBy,
        'p_min_age_days': minAgeDays,
        'p_page': page,
        'p_page_size': pageSize,
      },
    );

    if (response is! Map) {
      throw Exception('Réponse workspace dettes invalide.');
    }

    final map = Map<String, dynamic>.from(response);
    final result = DebtsWorkspaceResult.fromJson(map);

    final isDefaultView =
        page == 1 &&
        filterMode == 'debtors' &&
        (trimmedSearch == null || trimmedSearch.isEmpty) &&
        sortBy == 'debt_desc' &&
        minAgeDays == 0;
    if (isDefaultView) {
      await _persistentCache.setCache(_workspaceCacheKey(partyType), map);
    }

    return result;
  }

  Future<PartyDebtDetailsResult?> getCachedPartyDebtDetails({
    required String partyId,
    required String partyType,
  }) async {
    try {
      final cached = await _persistentCache.getCache(
        _partyDetailCacheKey(partyType, partyId),
      );
      if (cached is Map) {
        return PartyDebtDetailsResult.fromJson(
          Map<String, dynamic>.from(cached),
          fromCache: true,
        );
      }
    } catch (e) {
      debugPrint('Error reading cached party debt detail: $e');
    }
    return null;
  }

  Future<PartyDebtDetailsResult> getPartyDebtDetails({
    required String partyId,
    required String partyType,
  }) async {
    final response = await _supabase.rpc(
      'get_party_debt_details',
      params: {'p_party_id': partyId, 'p_party_type': partyType},
    );

    if (response is! Map) {
      throw Exception('Réponse fiche tiers invalide.');
    }

    final map = Map<String, dynamic>.from(response);
    await _persistentCache.setCache(
      _partyDetailCacheKey(partyType, partyId),
      map,
    );
    return PartyDebtDetailsResult.fromJson(map);
  }

  /// Compatibility wrapper backed by the paginated workspace RPC.
  Future<List<Profile>> getDebtors(String partyType) async {
    final connected = await _connectivity.isConnected();
    if (!connected) {
      final cached = await getCachedWorkspace(partyType);
      if (cached != null) {
        return cached.items.map((e) => e.toProfile(partyType)).toList();
      }
      return [];
    }
    final workspace = await getDebtsWorkspace(
      partyType: partyType,
      filterMode: 'debtors',
      page: 1,
      pageSize: 100,
    );
    return workspace.items.map((e) => e.toProfile(partyType)).toList();
  }

  /// Exact total debt using server-side aggregate RPC (strictly scoped by role).
  Future<double> getTotalDebt(String partyType) async {
    final rpcName = partyType == 'customer'
        ? 'get_total_customer_debts'
        : 'get_total_supplier_debts';
    final res = await _supabase.rpc(rpcName);
    return _toDouble(res);
  }

  /// Server-atomic FIFO debt collection (customer) or debt settlement (supplier).
  Future<DebtPaymentResult> recordPaymentDetailed({
    required String partyId,
    required String partyType,
    required double paymentAmount,
    double discount = 0.0,
    required String paymentMethod,
    String? notes,
    required String driverId,
    String? registerId,
    String? clientRequestId,
  }) async {
    final isConnected = await _connectivity.isConnected();
    if (!isConnected) {
      throw Exception(
        'Connexion Internet requise pour enregistrer un paiement.',
      );
    }

    final actorId = _supabase.auth.currentUser?.id ?? driverId;
    if (actorId.isEmpty) {
      throw Exception('Session expirée : veuillez vous reconnecter.');
    }

    final effectiveRequestId =
        (clientRequestId != null && clientRequestId.trim().isNotEmpty)
        ? clientRequestId.trim()
        : const Uuid().v4();

    final response = await RpcRetryHelper.executeIdempotentRpc(
      _supabase,
      'process_payment_allocation',
      params: {
        'p_party_id': partyId,
        'p_party_type': partyType,
        'p_amount': paymentAmount,
        'p_discount': discount,
        'p_payment_method': paymentMethod,
        'p_notes': notes,
        'p_driver_id': actorId,
        if (registerId != null && registerId.isNotEmpty)
          'p_register_id': registerId,
        'p_client_request_id': effectiveRequestId,
      },
    );

    if (response is! Map) {
      throw Exception('Réponse serveur invalide lors du paiement.');
    }

    final map = Map<String, dynamic>.from(response);
    if (map['success'] != true) {
      throw Exception(
        map['message']?.toString() ?? 'Échec de l\'enregistrement du paiement.',
      );
    }

    final newDebt = _toDouble(map['new_debt']);
    await _invalidatePaymentCaches(
      partyType: partyType,
      partyId: partyId,
      newDebt: newDebt,
      actorId: actorId,
    );

    return DebtPaymentResult(
      success: true,
      transactionId: map['transaction_id']?.toString() ?? '',
      oldDebt: _toDouble(map['old_debt']),
      newDebt: newDebt,
      amountAllocated: _toDouble(map['amount_allocated'] ?? paymentAmount),
      registerId: map['register_id']?.toString() ?? registerId,
      message: map['message']?.toString(),
    );
  }

  /// Preserves existing boolean signature for TransactionService callers.
  Future<bool> recordPayment({
    required String partyId,
    required String partyType,
    required double paymentAmount,
    double discount = 0.0,
    required String paymentMethod,
    String? notes,
    required String driverId,
    String? registerId,
    String? clientRequestId,
  }) async {
    final res = await recordPaymentDetailed(
      partyId: partyId,
      partyType: partyType,
      paymentAmount: paymentAmount,
      discount: discount,
      paymentMethod: paymentMethod,
      notes: notes,
      driverId: driverId,
      registerId: registerId,
      clientRequestId: clientRequestId,
    );
    return res.success;
  }

  /// Targeted invoice-specific exclusive payment (customer or supplier).
  Future<DebtPaymentResult> executeExclusivePayment({
    required String partyType,
    required String transactionId,
    required double amount,
    required String paymentMethod,
    required String userId,
    String reason = 'Paiement exclusif',
    String? registerId,
  }) async {
    final isConnected = await _connectivity.isConnected();
    if (!isConnected) {
      throw Exception('Connexion Internet requise pour un paiement exclusif.');
    }

    final actorId = _supabase.auth.currentUser?.id ?? userId;
    if (actorId.isEmpty) {
      throw Exception('Session expirée : veuillez vous reconnecter.');
    }

    final rpcName = partyType == 'supplier'
        ? 'execute_supplier_exclusive_payment'
        : 'execute_exclusive_payment';
    final effectiveRequestId = const Uuid().v4();

    final response = await RpcRetryHelper.executeIdempotentRpc(
      _supabase,
      rpcName,
      params: {
        'p_transaction_id': transactionId,
        'p_amount': amount,
        'p_payment_method': paymentMethod,
        'p_user_id': actorId,
        'p_reason': reason.trim().isEmpty ? 'Paiement exclusif' : reason.trim(),
        if (registerId != null && registerId.isNotEmpty)
          'p_register_id': registerId,
        'p_client_request_id': effectiveRequestId,
      },
    );

    if (response is! Map) {
      throw Exception('Réponse serveur invalide lors du paiement exclusif.');
    }

    final map = Map<String, dynamic>.from(response);
    if (map['success'] != true) {
      throw Exception(
        map['message']?.toString() ?? 'Échec du paiement exclusif.',
      );
    }

    final newDebt = _toDouble(map['new_debt']);
    final resolvedPartyId = map['party_id']?.toString() ?? '';
    if (resolvedPartyId.isNotEmpty) {
      await _invalidatePaymentCaches(
        partyType: partyType,
        partyId: resolvedPartyId,
        newDebt: newDebt,
        actorId: actorId,
      );
    } else {
      await _persistentCache.clearCache(_workspaceCacheKey(partyType));
      await _persistentCache.clearCache('driver_dashboard_workspace_$actorId');
      await _persistentCache.clearCache('driver_kpi_progress_$actorId');
    }

    return DebtPaymentResult(
      success: true,
      transactionId: map['transaction_id']?.toString() ?? '',
      oldDebt: _toDouble(map['old_debt']),
      newDebt: newDebt,
      amountAllocated: amount,
      registerId: registerId,
      message: map['message']?.toString(),
    );
  }
}
