import ParlanceCore

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
#if canImport(Darwin)
  import Dispatch
#else
  // Linux's Dispatch has no Sendable annotations.
  @preconcurrency import Dispatch
#endif
#if canImport(os)
  import os
#endif

/// Subscribes for interrupt counts and returns a function that removes the subscription.
public struct CLIInterruptSource: Sendable {
  public let subscribe: @Sendable (@escaping @Sendable (UInt) -> Void) -> @Sendable () -> Void

  public init(
    subscribe: @escaping @Sendable (@escaping @Sendable (UInt) -> Void) -> @Sendable () -> Void
  ) {
    self.subscribe = subscribe
  }

  public static let none = Self { _ in {} }

  static let process = Self { receive in
    let previous = signal(SIGINT, SIG_IGN)
    // A parent that ignores SIGINT (a background job of a script) keeps it ignored for `pl` too.
    // C function pointers are not Equatable; compare their addresses (SIG_IGN is address 1).
    let address = { (handler: sig_t?) in handler.map { unsafeBitCast($0, to: Int.self) } }
    if address(previous) == address(SIG_IGN) { return {} }
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    #if canImport(Darwin)
      source.setEventHandler { [weak source] in
        if let source { receive(source.data) }
      }
    #else
      // DispatchSourceSignal is not class-bound here, so it cannot be captured weakly; the
      // returned closure's cancel() releases the handler and with it the cycle.
      source.setEventHandler { receive(source.data) }
    #endif
    source.activate()
    return {
      source.cancel()
      signal(SIGINT, previous)
    }
  }
}

extension CLIInterruptSource {
  /// Requests to end the process that `pl` does not otherwise handle: a kill, or the terminal
  /// going away. The subscriber runs once, then the signal is delivered again with its default
  /// action, so the process ends as it would have. A signal the parent had ignored stays ignored.
  static let termination = Self { receive in
    let address = { (handler: sig_t?) in handler.map { unsafeBitCast($0, to: Int.self) } }
    var undo: [@Sendable () -> Void] = []
    for number in [SIGTERM, SIGHUP] {
      let previous = signal(number, SIG_IGN)
      if address(previous) == address(SIG_IGN) { continue }
      let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
      source.setEventHandler {
        receive(1)
        signal(number, SIG_DFL)
        kill(getpid(), number)
      }
      source.activate()
      undo.append {
        source.cancel()
        signal(number, previous)
      }
    }
    let restore = undo
    return { for step in restore { step() } }
  }
}

/// One command owns the subscription. Sequential operations can replace the active token,
/// but an interrupt permanently closes registration for that command.
final class CLIInterruptHandler: Sendable {
  private struct State {
    var token: LLMCancellation?
    var received: UInt = 0
    var interrupted = false
    var cancelled = false
    var completed = false
  }
  private let state: OSAllocatedUnfairLock<State>
  private let unsubscribe: @Sendable () -> Void

  init(
    source: CLIInterruptSource, exitImmediately: @escaping @Sendable (Int32) -> Void,
    onInterrupt: @escaping @Sendable () -> Void = {},
    beforeImmediateExit: @escaping @Sendable () -> Void = {}
  ) {
    let state = OSAllocatedUnfairLock(initialState: State())
    self.state = state
    unsubscribe = source.subscribe { count in
      guard count > 0 else { return }
      let action = state.withLock { state -> (LLMCancellation?, Bool) in
        let second = state.received > 0 || count > 1
        state.received += count
        // A committed outcome stays; only a second interrupt (say, while output is blocked) exits.
        guard !state.completed else { return (nil, second) }
        state.interrupted = true
        return (state.token, second)
      }
      // A coalesced second interrupt takes the immediate path as well. Exit/cancellation must
      // precede best-effort UI cleanup, which must not hold up the signal callback.
      if action.1 {
        beforeImmediateExit()
        exitImmediately(130)
      }
      action.0?.cancel()
      onInterrupt()
    }
  }

  func beginOperation() throws -> LLMCancellation {
    try state.withLock { state in
      guard !state.interrupted && !state.completed else { throw LLMError.aborted }
      precondition(state.token == nil)
      let token = LLMCancellation()
      state.token = token
      return token
    }
  }

  /// Closes registration and cancels the active request when a watcher loses its input file.
  func cancelOperations() {
    let token = state.withLock {
      $0.completed = true
      $0.cancelled = true
      return $0.token
    }
    token?.cancel()
  }

  func endOperation() { state.withLock { $0.token = nil } }

  /// Commits the command's terminal outcome before output. Later signals cannot change it; a
  /// second interrupt still exits immediately.
  /// The return value gives interruption precedence over a concurrently buffered result.
  func complete() -> Bool {
    state.withLock {
      $0.completed = true
      $0.token = nil
      return $0.interrupted
    }
  }

  var isCancelled: Bool { state.withLock { $0.interrupted || $0.cancelled } }

  var isInterrupted: Bool { state.withLock { $0.interrupted } }

  func stop() {
    _ = complete()
    unsubscribe()
  }
}
