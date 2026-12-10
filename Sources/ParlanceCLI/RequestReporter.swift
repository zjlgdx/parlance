import Foundation
import ParlanceCore

#if canImport(Darwin)
  import Dispatch
#else
  // Linux's Dispatch has no Sendable annotations.
  @preconcurrency import Dispatch
#endif
#if canImport(os)
  import os
#endif

/// Monotonic time and one-second notifications. Tests advance both without sleeping.
public struct CLIRequestClock: Sendable {
  public var now: @Sendable () -> Duration
  public var subscribe: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void
  /// Frame notifications for an animated status line; none unless a clock provides them.
  public var animate: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void = { _ in
    {}
  }

  public init(
    now: @escaping @Sendable () -> Duration,
    subscribe: @escaping @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void
  ) {
    self.now = now
    self.subscribe = subscribe
  }

  public static let inactive = Self(now: { .zero }, subscribe: { _ in {} })

  public static var continuous: Self {
    let origin = ContinuousClock.now
    var clock = Self(
      now: { origin.duration(to: .now) },
      subscribe: { tick in
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler(handler: tick)
        timer.activate()
        return { timer.cancel() }
      })
    clock.animate = { frame in
      let timer = DispatchSource.makeTimerSource(queue: .global())
      timer.schedule(
        deadline: .now() + .milliseconds(50), repeating: .milliseconds(50),
        leeway: .milliseconds(10))
      timer.setEventHandler(handler: frame)
      timer.activate()
      return { timer.cancel() }
    }
    return clock
  }
}

/// What `pl session watch` shows on its last line between blocks.
struct WatchStatus: Equatable, Sendable {
  var text: String
  /// Something is in progress: the text carries a moving band where the terminal allows it.
  var active = false
}

/// How the watch status line may be drawn. Without colour it is plain text and never animated.
struct WatchStatusStyle: Sendable {
  var color: Bool
  var animated: Bool
  var columns: @Sendable () -> Int
}

/// Owns stderr while a command runs. All writes and timer callbacks share the lock so a cleared
/// status cannot be redrawn between clearing it and writing a diagnostic. No request/reply text
/// is retained here; verbose output is assembled only from the metadata below.
/// HTTP metadata: success is `2xx` (the provider checks before streaming), errors with a carried
/// status report that number, and other errors report `none`. Core exposes no exact success status.
/// Known limit: in-stream errors carry mapped provider statuses (e.g. overloaded -> 529), even
/// though the HTTP response that started the stream was 2xx.
final class RequestReporter: Sendable {
  enum Request: String { case fix, quick, digest, document, vocab, domain }
  private struct State {
    var request: Request?
    var started: Duration = .zero
    var waitingSince: Duration = .zero
    var firstToken: Duration?
    var retries = 0
    var retry: (deadline: Duration, cause: LLMErrorCode)?
    var waiting = false
    var status: WatchStatus?
    /// The line on screen carries the moving band, so frames redraw it.
    var moving = false
    var cursorHidden = false
    var visible = false
    var interrupted = false
  }
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let clock: CLIRequestClock
  private let stderr: @Sendable (String) -> Void
  private let tty: Bool
  private let verbose: Bool
  private let preset: String
  private let model: String
  private let reasoningMetadata: String
  private let watch: WatchStatusStyle?

  init(
    environment: CLIEnvironment, provider: ResolvedProvider, verbose: Bool,
    watch: WatchStatusStyle? = nil
  ) {
    self.watch = watch
    clock = environment.requestClock
    stderr = environment.stderr
    tty = environment.stderrIsTTY && environment.variables["TERM"] != "dumb"
    self.verbose = verbose
    preset = Self.safeField(provider.preset.id, key: provider.apiKey)
    model = Self.safeField(provider.model, key: provider.apiKey)
    let marker = provider.reasoning.isSet ? "" : "(default)"
    let effort = provider.effortFromExtraBody ? "(extra_body)" : provider.effectiveEffort + marker
    let thinking =
      provider.thinkingFromExtraBody ? "(extra_body)" : provider.effectiveThinking + marker
    reasoningMetadata =
      "effort=\(effort) thinking=\(thinking) first_text_timeout=\(provider.firstTextTimeout.components.seconds)"
  }

  /// A model outside the preset's profile table gets the minimal request, so thinking is not
  /// lowered; a `[models."<id>"]` entry is the user's acknowledgement.
  static func noteUnknownModel(_ provider: ResolvedProvider, environment: CLIEnvironment) {
    guard !provider.isKnownModel, provider.override == nil else { return }
    let model = safeField(provider.model, key: provider.apiKey)
    environment.stderr(
      "pl: model \(model) has no profile in preset \(provider.preset.id); the first token may be "
        + "slow. Add [models.\"\(model)\"] to config.toml to configure it.\n")
  }

  static func safeField(_ value: String, key: String?) -> String {
    // A field with terminal controls is printed as a fixed marker: rewriting controls can split or
    // rebuild a secret, and real preset or model IDs never contain them. Redactor recognizes common
    // key formats; an arbitrary compatible-provider key also stays private.
    guard sanitized(value) == value else { return "[invalid]" }
    let value =
      key.flatMap { $0.isEmpty ? nil : $0 }.map {
        value.replacingOccurrences(of: $0, with: Redactor.placeholder)
      } ?? value
    return Redactor.redact(value).text
  }

  private static func sanitized(_ value: String) -> String {
    TerminalText.display(TerminalText.stripEscapes(value))
      .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
  }

  func wrapping(_ environment: CLIEnvironment) -> CLIEnvironment {
    var environment = environment
    environment.stderr = { self.write($0) }
    if watch != nil {
      let stdout = environment.stdout
      environment.stdout = { text in self.write(text, to: stdout) }
    }
    return environment
  }

  func startTicker() -> @Sendable () -> Void {
    guard tty else { return {} }
    let stopTicks = clock.subscribe { self.tick() }
    guard let watch, watch.color, watch.animated else { return stopTicks }
    let stopFrames = clock.animate { self.frame() }
    return {
      stopFrames()
      stopTicks()
    }
  }

  func begin(_ request: Request) {
    state.withLock {
      if watch != nil { $0.status = WatchStatus(text: "reading the reply…", active: true) }
      $0.request = request
      $0.started = clock.now()
      $0.waitingSince = $0.started
      $0.firstToken = nil
      $0.retries = 0
      $0.retry = nil
      $0.waiting = !$0.interrupted
      render(&$0)
    }
  }

  func firstToken() {
    state.withLock {
      guard $0.request != nil else { return }
      let first = $0.firstToken == nil
      if first { $0.firstToken = clock.now() - $0.started }
      $0.waiting = false
      if watch == nil {
        clear(&$0)
      } else if first {
        // The status stays under the block while the rest arrives; only its timer goes.
        drawStatus(&$0)
      }
    }
  }

  func retry(after: Duration, cause: LLMErrorCode) {
    state.withLock {
      $0.retries += 1
      $0.retry = (clock.now() + after, cause)
      render(&$0)
    }
  }

  func strictRetry() {
    state.withLock {
      $0.retries += 1
      $0.waitingSince = clock.now()
      $0.retry = nil
      $0.waiting = !$0.interrupted
      render(&$0)
    }
  }

  /// Clears the status line before an immediate exit, only when no writer holds the lock: the line
  /// exists only on a terminal stderr, and an idle terminal accepts a few bytes at once. Known
  /// limit: a terminal stopped with Ctrl-S blocks this write, and with a busy writer the line
  /// stays on screen.
  func clearBeforeExit() {
    let cleared: Bool? = state.withLockIfAvailable {
      // Nothing is drawn after this: a tick or a write that takes the lock next finds no request
      // waiting and an interrupted reporter.
      $0.interrupted = true
      $0.waiting = false
      clear(&$0)
      if $0.cursorHidden { stderr(Self.showCursorSequence) }
      $0.cursorHidden = false
      return true
    }
    // A busy writer keeps the status line, but the cursor must come back whatever happens: the
    // sequence is short, and at worst it lands inside a line that is about to be abandoned.
    if cleared == nil, watch != nil, tty { stderr(Self.showCursorSequence) }
  }

  private static let showCursorSequence = "\u{1B}[?25h"

  /// Watch keeps the cursor out of its pane: it would sit after the status line, and an unfocused
  /// Terminal.app window leaves a piece of its outline behind each time that line moves.
  func hideCursor() {
    state.withLock {
      guard tty, watch != nil, !$0.cursorHidden else { return }
      stderr("\u{1B}[?25l")
      $0.cursorHidden = true
    }
  }

  func showCursor() {
    state.withLock {
      guard $0.cursorHidden else { return }
      stderr(Self.showCursorSequence)
      $0.cursorHidden = false
    }
  }

  /// Best effort from the signal path; normal completion also clears the line.
  func interrupt() {
    state.withLockIfAvailable {
      $0.interrupted = true
      $0.waiting = false
    }
    // Never perform terminal I/O on the signal callback: even an uncontended lock does not
    // guarantee a nonblocking write. Skip busy writers; normal completion also clears the line.
    DispatchQueue.global().async {
      self.state.withLockIfAvailable {
        $0.interrupted = true
        $0.waiting = false
        self.clear(&$0)
      }
    }
  }

  /// Sets what the watch status line says between requests; `nil` removes the line.
  func status(_ status: WatchStatus?) {
    state.withLock {
      guard $0.status != status else { return }
      clear(&$0)
      $0.status = status
      drawStatus(&$0)
    }
  }

  /// The watch status line: a retry countdown, or the current status with the seconds a request
  /// has waited for its first text. It is cut to the pane, because a wrapped line cannot be
  /// cleared, and rewritten in place so that a frame never leaves the row empty.
  private func drawStatus(_ state: inout State) {
    guard tty, let watch, !state.interrupted else { return }
    let now = clock.now()
    var text: String
    var active = false
    if state.request != nil, let retry = state.retry, retry.deadline > now {
      let remaining = retry.deadline - now
      let seconds = remaining.components.seconds + (remaining.components.attoseconds > 0 ? 1 : 0)
      let cause = retry.cause == .rateLimit ? "rate limited" : "provider unavailable"
      text = "retrying in \(seconds)s (\(cause))"
    } else if let status = state.status {
      if let retry = state.retry {
        state.waitingSince = retry.deadline
        state.retry = nil
      }
      text = status.text
      active = status.active
      if state.request != nil, state.firstToken == nil {
        let waited = (now - state.waitingSince).components.seconds
        if waited >= 2 { text += " \(waited)s" }
      }
    } else {
      return
    }
    let line = TerminalWrap.truncate("· " + text, columns: watch.columns() - 1)
    let drawn: String
    if !watch.color {
      drawn = line
    } else if active && watch.animated {
      drawn = Shimmer.render(line, lead: 2, at: now)
    } else {
      // Without motion an active status is still told apart from the idle one by its weight.
      drawn =
        (active ? "\u{1B}[2m· \u{1B}[22m" + line.dropFirst(2) : "\u{1B}[2m" + line) + "\u{1B}[0m"
    }
    stderr("\r" + drawn + "\u{1B}[K")
    state.visible = true
    state.moving = watch.color && watch.animated && active
  }

  /// One animation frame: only an active status moves.
  private func frame() {
    state.withLock {
      guard $0.visible, $0.moving else { return }
      drawStatus(&$0)
    }
  }

  func write(_ text: String, to destination: (@Sendable (String) -> Void)? = nil) {
    state.withLock {
      clear(&$0)
      (destination ?? stderr)(text)
      drawStatus(&$0)
    }
  }

  func finish(eligibility: Eligibility) {
    if case .incomplete(.error(let error)) = eligibility {
      finish(error: error)
    } else {
      finish()
    }
  }

  func finish(error: LLMError? = nil) {
    state.withLock {
      guard let request = $0.request else { return }
      $0.waiting = false
      clear(&$0)
      if watch != nil { $0.status = nil }
      if verbose {
        let http: String
        if let error {
          http =
            RewriteDiagnostic.forError(error).httpStatus.map(String.init)
            ?? "none"
        } else {
          // The caller owns the committed outcome, including interrupt priority.
          http = "2xx"
        }
        let first = $0.firstToken.map(Self.milliseconds) ?? "null"
        let total = Self.milliseconds(clock.now() - $0.started)
        stderr(
          "pl: request=\(request.rawValue) preset=\(preset) model=\(model) \(reasoningMetadata) http=\(http) first_token_ms=\(first) total_ms=\(total) retries=\($0.retries)\n"
        )
      }
      $0.request = nil
    }
  }

  private static func milliseconds(_ duration: Duration) -> String {
    String(
      Int64(
        max(
          0,
          Double(duration.components.seconds) * 1000
            + Double(duration.components.attoseconds) / 1e15)))
  }

  private func tick() { state.withLock { render(&$0) } }

  private func render(_ state: inout State) {
    if watch != nil {
      // Between requests the status only changes when the watcher says so.
      if state.request != nil { drawStatus(&state) }
      return
    }
    guard tty && state.waiting else { return }
    let now = clock.now()
    let text: String
    if let retry = state.retry, retry.deadline > now {
      let remaining = retry.deadline - now
      let seconds = remaining.components.seconds + (remaining.components.attoseconds > 0 ? 1 : 0)
      let cause = retry.cause == .rateLimit ? "rate limited" : "provider unavailable"
      text = "retrying in \(seconds)s (\(cause))"
    } else {
      if let retry = state.retry {
        state.waitingSince = retry.deadline
        state.retry = nil
      }
      text = "waiting for first token \(max(0, (now - state.waitingSince).components.seconds))s"
    }
    stderr("\r\u{1B}[2Kpl: \(text)")
    state.visible = true
  }

  private func clear(_ state: inout State) {
    if state.visible { stderr("\r\u{1B}[2K") }
    state.visible = false
    state.moving = false
  }
}
