using System;
using System.Threading;

namespace StoreFlow.Desktop.Utils
{
    /// <summary>
    /// Thread-safe, idempotent cancellation and disposal helpers for ViewModels.
    /// </summary>
    internal static class DisposeHelper
    {
        /// <summary>
        /// Atomically detaches, cancels, and disposes a <see cref="CancellationTokenSource"/> reference.
        /// Safe to call multiple times or concurrently.
        /// </summary>
        public static void CancelAndDispose(ref CancellationTokenSource? cts)
        {
            var current = Interlocked.Exchange(ref cts, null);
            if (current == null) return;

            try { current.Cancel(); } catch (ObjectDisposedException) { }
            try { current.Dispose(); } catch (ObjectDisposedException) { }
        }

        /// <summary>
        /// Atomically swaps in a fresh <see cref="CancellationTokenSource"/> and cancels/disposes the previous one.
        /// </summary>
        public static CancellationTokenSource ReplaceCts(ref CancellationTokenSource? cts)
        {
            var next = new CancellationTokenSource();
            var prev = Interlocked.Exchange(ref cts, next);
            if (prev != null)
            {
                try { prev.Cancel(); } catch (ObjectDisposedException) { }
                try { prev.Dispose(); } catch (ObjectDisposedException) { }
            }
            return next;
        }
    }
}
