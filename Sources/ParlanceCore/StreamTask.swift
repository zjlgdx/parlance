import Foundation

#if canImport(os)
  import os
#endif

/// Runs `body` as the producer of a stream whose cancellation by the consumer cancels `cancellation`
/// and the producing task.
///
/// The termination handler is installed before the task starts. A handler installed after the
/// producer has already called `finish()` is never called with `.finished`; it stays on the stream
/// and is called with `.cancelled` when the stream is released, which would cancel `cancellation`
/// after a normal end (#543: a replay read its own completed answer as aborted under load).
func startProducer<Element: Sendable>(
  _ continuation: AsyncThrowingStream<Element, any Error>.Continuation,
  cancellation: LLMCancellation, _ body: @escaping @Sendable () async -> Void
) {
  let task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  continuation.onTermination = { reason in
    guard case .cancelled = reason else { return }
    cancellation.cancel()
    task.withLock { $0 }?.cancel()
  }
  let started = Task { await body() }
  task.withLock { $0 = started }
  // A consumer that went away before the task was stored has cancelled the token already.
  if cancellation.isCancelled { started.cancel() }
}
