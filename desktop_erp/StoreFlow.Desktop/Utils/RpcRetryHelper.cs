using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using Postgrest.Exceptions;
using Postgrest.Responses;
using Supabase;

namespace StoreFlow.Desktop.Utils
{
    /// <summary>
    /// Bounded jittered backoff retry helper strictly for idempotent RPC calls carrying p_client_request_id.
    /// </summary>
    internal static class RpcRetryHelper
    {
        private const int MaxRetries = 2;
        private static readonly int[] BaseDelaysMs = { 150, 400 };
        private static readonly int[] JitterCapsMs = { 60, 100 };

        public static async Task<BaseResponse> ExecuteIdempotentRpcAsync(
            Client client,
            string rpcName,
            Dictionary<string, object?> parameters,
            CancellationToken cancellationToken = default)
        {
            ArgumentNullException.ThrowIfNull(client);
            if (string.IsNullOrWhiteSpace(rpcName))
                throw new ArgumentException("RPC name is required.", nameof(rpcName));

            var args = parameters ?? new Dictionary<string, object?>();
            bool hasClientRequestId = args.TryGetValue("p_client_request_id", out var reqObj) &&
                                      !string.IsNullOrWhiteSpace(reqObj?.ToString());

            // Never automatically retry writes that lack an idempotency key.
            if (!hasClientRequestId)
            {
                return await client.Rpc(rpcName, args);
            }

            for (int attempt = 0; ; attempt++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                try
                {
                    return await client.Rpc(rpcName, args);
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch (Exception ex) when (attempt < MaxRetries && IsTransientLockContention(ex))
                {
                    int jitter = Random.Shared.Next(0, JitterCapsMs[attempt] + 1);
                    int delayMs = BaseDelaysMs[attempt] + jitter;
                    await Task.Delay(delayMs, cancellationToken);
                }
            }
        }

        public static bool IsTransientLockContention(Exception? ex)
        {
            for (var cur = ex; cur != null; cur = cur.InnerException)
            {
                if (ContainsLockContentionSignal(cur.Message))
                    return true;

                if (cur is PostgrestException pgEx && ContainsLockContentionSignal(pgEx.Content))
                    return true;
            }
            return false;
        }

        private static bool ContainsLockContentionSignal(string? text)
        {
            if (string.IsNullOrWhiteSpace(text)) return false;

            return text.Contains("55P03", StringComparison.OrdinalIgnoreCase)
                || text.Contains("lock_not_available", StringComparison.OrdinalIgnoreCase)
                || text.Contains("lock timeout", StringComparison.OrdinalIgnoreCase)
                || text.Contains("could not obtain lock", StringComparison.OrdinalIgnoreCase)
                || text.Contains("40P01", StringComparison.OrdinalIgnoreCase)
                || text.Contains("deadlock detected", StringComparison.OrdinalIgnoreCase);
        }
    }
}
