import ArgumentParser
import Foundation
import ParlanceCore
import os

/// The event loop owns parsing and the queue; only the active explanation runs concurrently.
struct SessionWatcher {
  var binding: SessionInput.Binding
  var file: SessionWatchFile
  let environment: CLIEnvironment
  let resolved: ResolvedProvider
  let settings: ExplainSettings
  let noColor: Bool
  let verbose: Bool
  let showSent: Bool
  let full: Bool
  let animated: Bool

  // Internal observations let tests await event handling rather than a filesystem call within it.
  enum Observation: Sendable { case handledTick, handledCompletion, scheduledRequest }
  @TaskLocal static var observe: (@Sendable (Observation) -> Void)?

  private enum Event: Sendable {
    case ready, tick, interrupted
    case finished(Int32)
  }

  mutating func run() async throws {
    let environment = environment
    let color =
      !noColor && (environment.variables["NO_COLOR"] ?? "").isEmpty
      && environment.variables["TERM"] != "dumb"
    let reporter = RequestReporter(
      environment: environment, provider: resolved, verbose: verbose,
      watch: WatchStatusStyle(
        color: color, animated: animated, columns: { environment.watchColumns }))
    let outputEnvironment = reporter.wrapping(environment)
    let glossaryWarnings = OSAllocatedUnfairLock(initialState: Set<String>())
    let reportGlossaryWarning: @Sendable (String) -> Void = { warning in
      if glossaryWarnings.withLock({ $0.insert(warning).inserted }) {
        outputEnvironment.stderr("pl: \(warning)\n")
      }
    }
    let events = AsyncStream<Event>.makeStream()
    let interrupts = CLIInterruptHandler(
      source: environment.interruptSource, exitImmediately: environment.exitImmediately,
      onInterrupt: {
        reporter.interrupt()
        events.continuation.yield(.interrupted)
      }, beforeImmediateExit: { reporter.clearBeforeExit() })
    let stopTicker = reporter.startTicker()
    let stopPolling = environment.requestClock.subscribe { events.continuation.yield(.tick) }
    reporter.hideCursor()
    // A kill or a closed terminal ends the process without unwinding: put the cursor back first.
    let stopTermination = environment.terminationSource.subscribe { _ in
      reporter.clearBeforeExit()
    }
    defer {
      stopTermination()
      stopPolling()
      stopTicker()
      interrupts.stop()
      reporter.status(nil)
      reporter.showCursor()
      reporter.finish()
      events.continuation.finish()
    }

    var (seen, queue) = initialQueue()
    // Identities are only unique within a session file, so each session keeps its own set.
    var seenElsewhere: [String: Set<String>] = [:]
    // Unpinned, watch moves to a session once a check finds it has appeared, and afterwards to
    // whichever of the session it started on and the later ones was written last. It moves between
    // requests, and not while the bound turn is still being written. Sessions that already existed
    // at start are never used.
    let origin = binding.session.id
    var known = binding.initialSessionIDs
    var boundSince = environment.wallDate()
    var candidates: [SessionRef] = []
    var boundModified: Date?
    var request: Task<Void, Never>?
    var terminal: Int32?
    var ticks = 0
    var announcedNewer = false
    events.continuation.yield(.ready)
    for await event in events.stream {
      defer {
        switch event {
        case .tick: Self.observe?(.handledTick)
        case .finished: Self.observe?(.handledCompletion)
        default: break
        }
      }
      if Task.isCancelled { break }
      switch event {
      case .ready: break
      case .interrupted:
        terminal = 130
      case .finished(let code):
        if let request { await request.value }
        request = nil
        if [3, 5, 78, 130].contains(code) { terminal = terminal ?? code }
      case .tick:
        guard terminal == nil else { continue }
        do {
          try collect(into: &queue, seen: &seen)
          ticks += 1
          if ticks % 10 == 0 && !(binding.pinned && announcedNewer) {
            let sessions = (try? binding.source.sessions(cwd: environment.currentDirectory)) ?? []
            if !binding.pinned {
              candidates = sessions.filter {
                $0.id == origin || !binding.initialSessionIDs.contains($0.id)
              }
            } else if sessions.contains(where: { !binding.initialSessionIDs.contains($0.id) }) {
              announcedNewer = true
              outputEnvironment.stderr(
                "pl: a newer \(binding.name) session started here; rerun pl session watch to follow it.\n"
              )
            }
          }
        } catch {
          outputEnvironment.stderr(
            "pl: the bound session file disappeared, was replaced, or became unreadable.\n")
          terminal = 66
        }
      }
      if let terminal {
        reporter.status(nil)
        if let request {
          interrupts.cancelOperations()
          request.cancel()
          await request.value
        }
        reporter.showCursor()
        if terminal == 130 { outputEnvironment.stderr("pl: stopped watching.\n") }
        throw ExitCode(terminal)
      }
      guard request == nil else { continue }
      // A reply already waiting here is explained before watch moves on, including one written
      // since the last tick: the file is read once more, and a failure is left for the next tick.
      if !candidates.isEmpty && queue.isEmpty { try? collect(into: &queue, seen: &seen) }
      if !candidates.isEmpty && queue.isEmpty {
        let bound = candidates.first { $0.id == binding.session.id }
        // A turn in progress keeps watch where it is, but only while that file is still growing:
        // an agent killed mid-turn leaves it open for good.
        let working = file.parser.turnInProgress
        let growing = boundModified == nil || bound?.modified != boundModified
        boundModified = bound?.modified
        let boundID = binding.session.id
        let latest = { (sessions: [SessionRef]) in
          sessions.max {
            $0.modified == $1.modified ? $1.id == boundID : $0.modified < $1.modified
          }
        }
        let appeared = candidates.filter { !known.contains($0.id) }
        // Going back needs activity after watch left: a file touched before that is not a reply.
        let newest =
          latest(appeared)
          ?? latest(candidates.filter { $0.id == boundID || $0.modified > boundSince })
        candidates.removeAll()
        if let newest, newest.id != binding.session.id, !(working && growing) {
          var next = binding
          next.session = newest
          if var newFile = try? SessionWatchFile(binding: next, environment: environment),
            (try? newFile.read(environment: environment)) != nil
          {
            reporter.status(nil)
            seenElsewhere[binding.session.id] = seen
            binding = next
            file = newFile
            boundModified = nil
            boundSince = environment.wallDate()
            known.formUnion(appeared.map(\.id))
            // Replies already explained stay explained when watch returns to a session.
            let fresh = initialQueue()
            let before = seenElsewhere[newest.id] ?? []
            queue = fresh.1.filter { !before.contains($0.key) }
            seen = before.union(fresh.0)
            outputEnvironment.stderr(
              "pl: following \(next.name) session \(SessionInput.diagnostic(newest.id, limit: 8)) (started \(SessionInput.time(newest.started))).\n"
            )
          }
        }
      }
      let turns = file.parser.turns
      let positions = turns.indices.filter {
        guard let identity = turns[$0].identity, queue[identity] != nil else { return false }
        return Self.explainable(turns[$0])
      }
      let date = positions.last.flatMap { turns[$0].identity }.flatMap { queue[$0] }
      queue.removeAll()
      guard let position = positions.last, let date else {
        let id = SessionInput.diagnostic(binding.session.id, limit: 8)
        reporter.status(
          file.parser.turnInProgress
            ? WatchStatus(text: "\(binding.name) is working…", active: true)
            : WatchStatus(text: "watching \(binding.name) \(id)"))
        continue
      }
      reporter.status(nil)
      if positions.count > 1 {
        let skipped = positions.count - 1
        let id = SessionInput.diagnostic(binding.session.id, limit: 64)
        outputEnvironment.stderr(
          "pl: skipped \(skipped) earlier replies; look up a phrase from them with pl explain --session \(binding.agent):\(id) \"<phrase>\".\n"
        )
      }
      let name = binding.name
      let resolved = resolved
      let settings = settings
      let noColor = noColor
      let showSent = showSent
      let full = full
      Self.observe?(.scheduledRequest)
      request = Task {
        let code: Int32
        do {
          try Task.checkCancellation()
          let prepared = try SessionInput.reply(
            turns: turns, at: position, environment: outputEnvironment)
          let header = "── \(name) · \(SessionInput.time(turns[position].completedAt ?? date))"
          if full {
            outputEnvironment.stdout(
              "\n" + ExplainOutput.separator(header, columns: outputEnvironment.watchColumns) + "\n"
            )
          }
          var output = ExplainOutput(
            environment: outputEnvironment, json: false, noColor: noColor,
            mode: full ? .quick : .digest)
          // Models do not reliably leave the gist of a native-language reply empty; where the
          // two languages are written differently, the reply's own letters decide. A reply in a
          // third language keeps its gist even where it shares letters with the native one
          // (Han in Japanese for a reader of Chinese).
          output.digestTermsOnly = LanguageScripts.isWrittenOnly(
            turns[position].reply ?? "", in: settings.nativeLanguage,
            ratherThan: settings.targetLanguage)
          var execution = ExplainExecution(
            output: output, interrupts: interrupts, showSent: showSent, reporter: reporter,
            completesCommand: false,
            digestHeader: full ? nil : header, reportsAbort: false,
            reportGlossaryWarning: reportGlossaryWarning)
          try await execution.run(
            prepared: prepared, sections: [], settings: settings, resolved: resolved)
          code = 0
        } catch let error as ExitCode {
          code = error.rawValue
        } catch is CancellationError {
          code = 130
        } catch {
          outputEnvironment.stderr(RewriteDiagnostic.forError(.transport).line)
          code = 4
        }
        events.continuation.yield(.finished(code))
      }
    }
    interrupts.cancelOperations()
    request?.cancel()
    if let request { await request.value }
    reporter.status(nil)
    reporter.showCursor()
    outputEnvironment.stderr("pl: stopped watching.\n")
    throw ExitCode(130)
  }

  /// Reads what the bound file has gained and queues the complete replies not seen before.
  private mutating func collect(into queue: inout [String: Date], seen: inout Set<String>) throws {
    try file.read(environment: environment)
    let turns = file.parser.turns
    for position in turns.indices {
      // Check identity first so idle ticks skip the escape scan of every earlier reply.
      // Text appended under an identity already sent is not explained again.
      guard let identity = turns[position].identity, !seen.contains(identity),
        Self.explainable(turns[position])
      else { continue }
      seen.insert(identity)
      queue[identity] = environment.wallDate()
    }
  }

  private func initialQueue() -> (Set<String>, [String: Date]) {
    let complete = file.parser.turns.filter(Self.explainable)
    let seen = Set(complete.compactMap(\.identity)).union(file.parser.settledIdentities)
    guard let latest = complete.last?.identity else { return (seen, [:]) }
    return (seen, [latest: environment.wallDate()])
  }

  private static func explainable(_ turn: SessionTurn) -> Bool {
    turn.complete && turn.identity != nil && !SessionInput.visible(turn.reply).isEmpty
  }
}
