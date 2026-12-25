import 'dart:async';
import 'dart:math';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Bounded jittered backoff retry helper strictly for idempotent RPC calls
/// carrying a non-empty `p_client_request_id` (mirrors `RpcRetryHelper.cs`).
class RpcRetryHelper {
  RpcRetryHelper._();

  static const int maxRetries = 2;
  static const List<int> _baseDelaysMs = [150, 400];
  static const List<int> _jitterCapsMs = [60, 100];
  static final Random _random = Random();

  static Future<dynamic> executeIdempotentRpc(
    SupabaseClient client,
    String rpcName, {
    required Map<String, dynamic> params,
    Duration? timeout,
  }) async {
    final trimmedName = rpcName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(rpcName, 'rpcName', 'RPC name is required.');
    }

    final reqId = params['p_client_request_id']?.toString().trim() ?? '';
    // Never automatically retry writes that lack an idempotency key.
    if (reqId.isEmpty) {
      final call = client.rpc(trimmedName, params: params);
      return timeout != null ? await call.timeout(timeout) : await call;
    }

    for (var attempt = 0; ; attempt++) {
      try {
        final call = client.rpc(trimmedName, params: params);
        return timeout != null ? await call.timeout(timeout) : await call;
      } catch (e) {
        if (attempt >= maxRetries || !isTransientLockContention(e)) {
          rethrow;
        }
        final jitter = _random.nextInt(_jitterCapsMs[attempt] + 1);
        final delayMs = _baseDelaysMs[attempt] + jitter;
        await Future<void>.delayed(Duration(milliseconds: delayMs));
      }
    }
  }

  static bool isTransientLockContention(Object error) {
    if (error is TimeoutException) return false;

    if (error is PostgrestException) {
      if (_containsLockContentionSignal(error.code)) return true;
      if (_containsLockContentionSignal(error.message)) return true;
      if (_containsLockContentionSignal(error.details?.toString())) return true;
      if (_containsLockContentionSignal(error.hint)) return true;
    }

    return _containsLockContentionSignal(error.toString());
  }

  static bool _containsLockContentionSignal(String? text) {
    if (text == null || text.trim().isEmpty) return false;
    final lower = text.toLowerCase();
    return lower.contains('55p03') ||
        lower.contains('lock_not_available') ||
        lower.contains('lock timeout') ||
        lower.contains('could not obtain lock') ||
        lower.contains('40p01') ||
        lower.contains('deadlock detected');
  }
}
