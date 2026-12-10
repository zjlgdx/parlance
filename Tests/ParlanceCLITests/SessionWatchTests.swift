import Foundation
import Testing

@testable import ParlanceCLI
@testable import ParlanceCore

#if canImport(os)
  import os
#endif

@Suite(.timeLimit(.minutes(1)))
struct SessionWatchTests {
  @Test(arguments: ["claude", "codex", "pi"])
  func nonTTYDoesNotReadSessionOrCallProvider(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    #expect(await fixture.run(fixture.environment(tty: false)) == 64)
    #expect(fixture.provider.recordedRequests.isEmpty)
    #expect(fixture.state.withLock { $0.listings } == 0)
    #expect(fixture.statuses.count == 0)
    #expect(fixture.error == "pl: session watch requires a terminal on stdout.\n")
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func startupLatestHeaderAndSharedReplyMode(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent, scripts: [SessionWatchFixture.fullResponse])
    var latest = fixture.records(2)
    latest[latest.count - 1]["timestamp"] = "2026-11-05T14:02:00Z"
    try fixture.append(fixture.records(1) + latest)
    let task = Task {
      await fixture.run(options: [
        "--full", "--target", "fr", "--native", "de", "--provider", "openai", "--model",
        "gpt-6.1-sol",
        "--effort", "high", "--thinking", "on", "--first-text-timeout", "20",
      ])
    }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let name = agent == "claude" ? "Claude Code" : agent == "pi" ? "pi" : "Codex"
    #expect(fixture.error.contains("pl: watching \(name) session aaaaaaaa (started "))
    #expect(fixture.error.contains("prompts: 2)"))
    #expect(
      fixture.error.replacingOccurrences(of: "\n    ", with: " ").contains(
        "each completed reply, here and in sessions started here later, is sent redacted to openai (gpt-6.1-sol) with up to 3,000 characters of earlier conversation"
      ))
    #expect(
      fixture.error.contains("Ctrl-C to stop."))
    #expect(
      fixture.provider.recordedRequests.first?.messages[0].content.contains("<translation>") == true
    )
    #expect(!fixture.error.contains("skipped"))
    #expect(fixture.error.contains("effort=high thinking=on first_text_timeout=20"))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm"
    #expect(
      fixture.output.hasPrefix(
        "\n── \(name) · \(formatter.string(from: Date(timeIntervalSince1970: 1_793_887_320))) ──")
    )
    #expect(fixture.output.contains("Translated.\nPlain: Explanation.\n"))
    #expect(!fixture.output.contains("Terms:"))
    let requests = fixture.provider.recordedRequests
    #expect(requests.count == 1)
    let sent = try #require(requests.first?.messages.last?.content)
    #expect(
      sent
        == "<conversation>\nUser: private-question-1\n\nAssistant: private-reply-1\n\nUser: private-question-2\n</conversation>\n\n<input>\nprivate-reply-2\n</input>"
    )
    #expect(requests.first?.messages.first?.content.contains("fr") == true)
    #expect(requests.first?.messages.first?.content.contains("de") == true)
    #expect(!fixture.error.contains("private-question"))
    #expect(!fixture.error.contains("private-reply"))
    #expect(!fixture.output.contains("private-reply"))
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func partialLineAndIdentityDedupe(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    let records = fixture.records(1, reply: "private-reply-1 漢字")
    try fixture.append(Array(records.dropLast()))
    let completion = try SessionWatchFixture.lines([try #require(records.last)])
    let cut = completion.count / 2
    fixture.append(Data(completion.prefix(cut)))
    try await fixture.tick()
    try await fixture.tick()
    #expect(fixture.provider.recordedRequests.isEmpty)
    #expect(fixture.scheduledRequests.count == 0)
    fixture.append(Data(completion.dropFirst(cut)))
    try await fixture.tick()
    try await fixture.handledCompletions.wait()
    fixture.append(completion)
    try await fixture.tick()
    #expect(fixture.scheduledRequests.count == 1)
    try fixture.append(fixture.records(2))
    try await fixture.tick()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 2)
    #expect(fixture.output.components(separatedBy: "Digest.").count == 3)
    let reads = fixture.state.withLock { $0.reads }
    #expect(reads.first?.1 == 0)
    #expect(reads.dropFirst().allSatisfy { $0.1 > 0 })
    #expect(!fixture.error.contains("private-"))
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func backlogSkipsAllButLatest(_ agent: String) async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      agent: agent,
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response,
        SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await delay.entered.wait()
    try fixture.append(fixture.records(2))
    try await fixture.tick()
    try fixture.append(fixture.records(3) + fixture.records(4))
    try await fixture.tick()
    try await fixture.tick()
    #expect(fixture.provider.recordedRequests.count == 1)
    delay.released.advance()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 2)
    #expect(
      fixture.provider.recordedRequests.last?.messages.last?.content.contains(
        "Reply to digest:\nprivate-reply-4") == true)
    #expect(
      fixture.error.contains(
        "pl: skipped 2 earlier replies; look up a phrase from them with pl explain --session \(agent):aaaaaaaa-1111 \"<phrase>\".\n"
      ))
    #expect(fixture.output.components(separatedBy: "Digest.").count == 3)
    #expect(!fixture.error.contains("private-"))
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func singleQueuedReplyIsNotSkipped(_ agent: String) async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      agent: agent,
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response,
        SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await delay.entered.wait()
    try fixture.append(fixture.records(2))
    try await fixture.tick()
    try await fixture.tick()
    delay.released.advance()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 2)
    #expect(fixture.state.withLock { $0.keyLookups } == 1)
    #expect(!fixture.error.contains("skipped"))
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func replyFailureContinuesWithOneDiagnostic(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(
      agent: agent,
      scripts: [
        [.event(.text("<translation>partial")), .error(.transport)],
        SessionWatchFixture.response,
      ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.diagnostics.wait()
    try fixture.append(fixture.records(2))
    try await fixture.tick()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 2)
    let diagnostic = RewriteDiagnostic.forError(.transport).line
    #expect(fixture.error.components(separatedBy: diagnostic).count == 2)
    #expect(!fixture.error.contains("private-"))
  }

  @Test(
    arguments: ["claude", "codex", "pi"], [LLMError.auth(status: 401), LLMError.quota(status: 402)])
  func fatalProviderErrors(_ agent: String, _ error: LLMError) async throws {
    let fixture = try SessionWatchFixture(agent: agent, scripts: [[.error(error)]])
    try fixture.append(fixture.records(1))
    #expect(await fixture.run() == RewriteDiagnostic.forError(error).exitCode)
    #expect(
      fixture.error.components(separatedBy: RewriteDiagnostic.forError(error).line).count == 2)
    #expect(fixture.provider.recordedRequests.count == 1)
    #expect(fixture.state.withLock { $0.tick == nil && $0.signal == nil })
  }

  @Test func configurationAndStartupAuthenticationFailBeforeReading() async throws {
    let fixture = try SessionWatchFixture()
    #expect(await fixture.run(fixture.environment(config: "invalid = [")) == 78)
    var environment = fixture.environment()
    environment.variables = [:]
    #expect(await fixture.run(environment, options: ["--provider", "openai"]) == 3)
    #expect(fixture.state.withLock { $0.listings } == 0)
    #expect(fixture.provider.recordedRequests.isEmpty)
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func oversizedReplyIsLocalFailureAndContinues(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    try fixture.append(fixture.records(1, reply: String(repeating: "x", count: 20_001)))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.diagnostics.wait()
    #expect(fixture.provider.recordedRequests.isEmpty)
    try fixture.append(fixture.records(2))
    try await fixture.tick()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 1)
    #expect(fixture.error.components(separatedBy: "input exceeds 20,000 characters.").count == 2)
    #expect(fixture.error.contains("input exceeds 20,000 characters. Use shorter input."))
    #expect(!fixture.error.contains("Use --doc"))
  }

  @Test(arguments: ["deleted", "replaced", "truncated"])
  func boundFileChangeEndsWatch(_ change: String) async throws {
    let fixture = try SessionWatchFixture()
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    fixture.state.withLock {
      switch change {
      case "deleted": $0.files.removeValue(forKey: fixture.path)
      case "replaced": $0.files[fixture.path]?.inode += 1
      default: $0.files[fixture.path]?.data = Data()
      }
    }
    try await fixture.tick()
    #expect(await fixture.result(task) == 66)
    #expect(fixture.error.components(separatedBy: "bound session file").count == 2)
    #expect(fixture.provider.recordedRequests.isEmpty)
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func pinnedSessionAnnouncesNewerOnceAndNeverRebinds(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    let task = Task { await fixture.run(selection: agent + ":aaaaaaaa") }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    let path = SessionWatchFixture.path(agent, id: "newer")
    let data =
      try SessionWatchFixture.metadata(agent, id: "newer", newer: true)
      + SessionWatchFixture.lines(fixture.records(99))
    fixture.state.withLock {
      $0.files[path] = SessionWatchFixture.File(
        data: data, modified: Date(timeIntervalSince1970: 2))
    }
    for _ in 0..<20 { try await fixture.tick() }
    try await fixture.newerNotices.wait()
    try fixture.append(fixture.records(1))
    try await fixture.tick()
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.newerNotices.count == 1)
    #expect(fixture.provider.recordedRequests.count == 1)
    #expect(
      fixture.provider.recordedRequests.first?.messages.last?.content.contains(
        "Reply to digest:\nprivate-reply-1") == true)
    #expect(fixture.state.withLock { $0.reads.allSatisfy { $0.0 == fixture.path } })
  }

  @Test func interruptCancelsInFlightRequest() async throws {
    let fixture = try SessionWatchFixture(scripts: [[.hang]])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.calls.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.state.withLock { $0.tokens.allSatisfy(\.isCancelled) })
    #expect(
      fixture.error.components(separatedBy: "pl: stopped watching.\n").count == 2)
    #expect(fixture.state.withLock { $0.signal == nil && $0.tick == nil })
  }

  @Test func claudeStopHookContinuationHasNewCompletionIdentity() async throws {
    let fixture = try SessionWatchFixture(agent: "claude")
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    try fixture.append([SessionFixture.assistant("ignored narrative", id: "tool", stop: "tool_use")]
    )
    try await fixture.tick()
    try await fixture.tick()
    #expect(fixture.provider.recordedRequests.count == 1)
    #expect(fixture.scheduledRequests.count == 1)
    try fixture.append([SessionFixture.assistant("private-final-reply", id: "new-end")])
    try await fixture.tick()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 2)
    #expect(fixture.output.components(separatedBy: "Digest.").count == 3)
    #expect(
      fixture.provider.recordedRequests.last?.messages.last?.content.contains(
        "Reply to digest:\nprivate-final-reply") == true)
  }
}

extension SessionWatchTests {
  @Test(arguments: ["deleted", "replaced", "truncated"])
  func boundFileChangeCancelsInFlightWithOneDiagnostic(_ change: String) async throws {
    let fixture = try SessionWatchFixture(scripts: [[.hang]])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.calls.wait()
    fixture.state.withLock {
      switch change {
      case "deleted": $0.files.removeValue(forKey: fixture.path)
      case "replaced": $0.files[fixture.path]?.inode += 1
      default: $0.files[fixture.path]?.data = Data()
      }
    }
    try await fixture.tick()
    #expect(await fixture.result(task) == 66)
    #expect(fixture.error.components(separatedBy: "bound session file").count == 2)
    #expect(!fixture.error.contains("the request was aborted"))
    #expect(fixture.state.withLock { $0.tokens.allSatisfy(\.isCancelled) })
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func completeJSONWithoutNewlineWaitsAndIdleTicksDoNotRead(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    let bytes = try SessionWatchFixture.lines(fixture.records(1))
    fixture.append(Data(bytes.dropLast()))
    try await fixture.tick()
    try await fixture.tick()
    let reads = fixture.state.withLock { $0.reads.count }
    try await fixture.tick()
    try await fixture.tick()
    #expect(fixture.state.withLock { $0.reads.count } == reads)
    #expect(fixture.provider.recordedRequests.isEmpty)
    #expect(fixture.scheduledRequests.count == 0)
    fixture.append(Data([10]))
    try await fixture.tick()
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 1)
  }

  @Test func incrementalParserIdentityAndChunkBoundaries() throws {
    for agent in ["claude", "codex", "pi"] {
      let fixture = try SessionWatchFixture(agent: agent)
      // An ignored record crosses the reader's byte chunks, followed by a complete reply.
      try fixture.append([["type": "ignored", "padding": String(repeating: "x", count: 70_000)]])
      try fixture.append(fixture.records(1))
      let environment = fixture.environment()
      let binding = try SessionInput.select(agent, environment: environment)
      var file = try SessionWatchFile(binding: binding, environment: environment)
      try file.read(environment: environment)
      let first = try #require(file.parser.turns.last)
      #expect(first.identity == (agent == "codex" ? "t1" : "a1"))
      #expect(file.offset == fixture.state.withLock { UInt64($0.files[fixture.path]!.data.count) })
      try fixture.append(fixture.records(2))
      try file.read(environment: environment)
      #expect(file.parser.turns == (try binding.source.turns(in: binding.session)))
      #expect(file.parser.turns.last?.identity == (agent == "codex" ? "t2" : "a2"))
    }
    var parser = ClaudeSessionParser()
    var end = SessionFixture.assistant("answer", id: "message-id")
    end["uuid"] = "end-record-uuid"
    parser.feed(try JSONSerialization.data(withJSONObject: end))
    #expect(parser.turns.last?.identity == "end-record-uuid")
    var text = SessionFixture.assistant(" continued", id: "message-id", stop: "")
    text["uuid"] = "text-record-uuid"
    parser.feed(try JSONSerialization.data(withJSONObject: text))
    #expect(parser.turns.last?.identity == "end-record-uuid")
    #expect(parser.turns.last?.reply == "answer continued")
  }

  @Test func fileReplacementDuringReadDoesNotSendReplacementText() async throws {
    let fixture = try SessionWatchFixture()
    try fixture.append(fixture.records(1))
    var environment = fixture.environment()
    let read = environment.readSessionBytes
    environment.readSessionBytes = { path, offset, count in
      let data = try read(path, offset, count)
      fixture.state.withLock { $0.files[path]?.inode += 1 }
      return data
    }
    #expect(await fixture.run(environment) == 66)
    #expect(fixture.provider.recordedRequests.isEmpty)
    #expect(!fixture.error.contains("private-"))
  }

  @Test(arguments: ["claude", "codex", "pi"])
  func showSentUsesSharedRedactionAndExcludesTools(_ agent: String) async throws {
    let fixture = try SessionWatchFixture(agent: agent)
    let fakeKey = "sk-" + String(repeating: "a", count: 32)
    try fixture.append(fixture.records(1, reply: "private-reply \(fakeKey)"))
    try fixture.append([["type": "tool_result", "content": "hidden-tool-result"]])
    let task = Task { await fixture.run(options: ["--show-sent"]) }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let sent = try #require(fixture.provider.recordedRequests.first?.messages.last?.content)
    #expect(sent.contains("[REDACTED]"))
    #expect(fixture.error.contains("Reply to digest:\nprivate-reply [REDACTED]"))
    #expect(!sent.contains(fakeKey))
    #expect(!sent.contains("hidden-tool-result"))
    #expect(!fixture.error.contains(fakeKey))
  }

  /// With --full and the default languages, the request ends with the line that names the answer
  /// language, and --show-sent prints it (#457).
  @Test func fullShowSentPrintsTheClosingLine() async throws {
    let fixture = try SessionWatchFixture(
      agent: "claude", scripts: [SessionWatchFixture.fullResponse])
    try fixture.append(fixture.records(1, reply: "Done. All tests pass."))
    let task = Task { await fixture.run(options: ["--full", "--show-sent"]) }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let sent = try #require(fixture.provider.recordedRequests.first?.messages.last?.content)
    #expect(
      sent.hasSuffix(
        "<input>\nDone. All tests pass.\n</input>\n\nAnswer in Chinese, Simplified, the native "
          + "language, except where the instructions ask for English."))
    #expect(fixture.error.contains("\n" + sent + "\n"))
  }
}

extension SessionWatchTests {
  @Test func claudeInitialEndMarkerWithoutTextRemainsEligible() async throws {
    let fixture = try SessionWatchFixture(agent: "claude")
    let thinking: [String: Any] = [
      "type": "assistant", "uuid": "ending-thinking",
      "message": [
        "id": "final-message", "stop_reason": "end_turn",
        "content": [["type": "thinking", "thinking": "hidden-thought"]],
      ],
    ]
    try fixture.append([SessionFixture.user("private-question", id: "u1"), thinking])
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    var text = SessionFixture.assistant("private-final", id: "final-message", stop: "")
    text["uuid"] = "text-after-end"
    try fixture.append([text])
    try await fixture.tick()
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 1)
    #expect(fixture.output.contains("Digest."))
    #expect(!fixture.error.contains("hidden-thought"))
  }
}

extension SessionWatchTests {
  @Test(arguments: ["empty", "asks", "terms", "invalid", "softwrap"])
  func digestBlock(_ variant: String) async throws {
    let fields: String
    switch variant {
    case "asks": fields = "<gist></gist><asks><ask>Approve it.</ask></asks><terms></terms>"
    case "terms":
      fields =
        "<gist></gist><asks></asks><terms><term><word>herd</word><meaning>惊群</meaning><here>并发重试</here></term></terms>"
    case "invalid": fields = "<gist>Hidden</gist><translation>private</translation>"
    case "softwrap":
      fields = "<gist>Tests passed.\nApproval is pending.</gist><asks></asks><terms></terms>"
    default: fields = "<gist></gist><asks></asks><terms></terms>"
    }
    let fixture = try SessionWatchFixture(scripts: [
      [.event(.text(fields)), .event(.finished(.stop))]
    ])
    try fixture.append(fixture.records(1, reply: "```sh\nmake\n```"))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.first?.messages[0].content.contains("<gist>") == true)
    #expect(!fixture.output.contains("```"))
    #expect(!fixture.output.contains("Terms:"))
    #expect(!fixture.output.contains("Plain:"))
    switch variant {
    case "empty":
      #expect(fixture.output.split(separator: "\n", omittingEmptySubsequences: false).count == 2)
      #expect(fixture.output.hasSuffix(" · nothing to explain ──\n"))
    case "asks": #expect(fixture.output.hasSuffix("─\n→ Approve it.\n"))
    case "terms": #expect(fixture.output.hasSuffix("─\n· herd：惊群；并发重试\n"))
    case "softwrap": #expect(fixture.output.hasSuffix("Tests passed. Approval is pending.\n"))
    default:
      // Streaming shows the gist before the reply turns out malformed; the rest is never shown.
      #expect(fixture.output.hasSuffix("─\nHidden\n"))
      #expect(!fixture.output.contains("private"))
      #expect(
        fixture.error.components(separatedBy: "could not recognise sections in the model output")
          .count == 2)
    }
  }

  @Test func rebindAfterRequestReadsLatestNewReply() async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response, SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer {
      delay.released.advance()
      fixture.stop(task)
    }
    try await delay.entered.wait()
    let path = SessionWatchFixture.path("codex", id: "new-session")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "new-session")
      + SessionWatchFixture.lines(fixture.records(2) + fixture.records(3))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    for _ in 0..<10 { try await fixture.tick() }
    #expect(!fixture.error.contains("pl: following "))
    delay.released.advance()
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("pl: following Codex session new-sess (started "))
    #expect(
      fixture.provider.recordedRequests.last?.messages.last?.content.contains(
        "Reply to digest:\nprivate-reply-3") == true)
  }

  @Test func unreadableNewSessionIsRetriedAndUsesResizedPane() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      SessionWatchFixture.response, SessionWatchFixture.response,
    ])
    let path = SessionWatchFixture.path("codex", id: "retry")
    let attempts = WatchCounter()
    var env = fixture.environment()
    let read = env.readSessionBytes
    env.terminalColumns = { attempts.count == 0 ? 40 : 60 }
    env.readSessionBytes = { file, offset, count in
      if file == path {
        attempts.advance()
        if attempts.count == 1 { throw CocoaError(.fileReadUnknown) }
      }
      return try read(file, offset, count)
    }
    try fixture.append(fixture.records(1))
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "retry")
      + SessionWatchFixture.lines(fixture.records(2))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    for _ in 0..<10 { try await fixture.tick() }
    #expect(!fixture.error.contains("pl: following "))
    #expect(fixture.provider.recordedRequests.count == 1)
    for _ in 0..<10 { try await fixture.tick() }
    try await fixture.handledCompletions.wait(2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let widths = fixture.output.split(separator: "\n").filter { $0.hasPrefix("──") }.map(\.count)
    #expect(widths == [40, 60])
  }

  @Test func idleAndWorkingStatus() async throws {
    let fixture = try SessionWatchFixture()
    var env = fixture.environment()
    env.stderrIsTTY = true
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait(2)
    try await fixture.tick()
    let idle = "\r· watching Codex aaaaaaaa\u{1B}[K"
    #expect(fixture.error.contains(idle))
    try fixture.append(Array(fixture.records(1).dropLast()))
    try await fixture.tick()
    try await fixture.tick()
    #expect(fixture.error.components(separatedBy: "· Codex is working…").count == 2)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.hasSuffix("pl: stopped watching.\n"))
  }
}

extension SessionWatchTests {
  @Test func returnsToTheStartingSessionWithoutRepeatingAReply() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      SessionWatchFixture.response, SessionWatchFixture.response, SessionWatchFixture.response,
    ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    // A one-shot session appears, is followed, and ends.
    let path = SessionWatchFixture.path("codex", id: "one-shot")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "one-shot")
      + SessionWatchFixture.lines(fixture.records(2))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    for _ in 0..<10 { try await fixture.tick() }
    try await fixture.handledCompletions.wait(2)
    #expect(fixture.error.contains("pl: following Codex session one-shot (started "))
    // The starting session is written again: watch goes back and explains only the new reply.
    try fixture.append(fixture.records(3))
    fixture.state.withLock { $0.files[fixture.path]?.modified = .distantFuture }
    for _ in 0..<10 { try await fixture.tick() }
    try await fixture.handledCompletions.wait(3)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("pl: following Codex session aaaaaaaa (started "))
    let inputs = fixture.provider.recordedRequests.compactMap { $0.messages.last?.content }
    #expect(inputs.count == 3)
    #expect(inputs.last?.contains("Reply to digest:\nprivate-reply-3") == true)
  }

  @Test func statusLineFitsANarrowPane() async throws {
    let fixture = try SessionWatchFixture()
    var env = fixture.environment()
    env.stderrIsTTY = true
    env.terminalColumns = { 24 }
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait(2)
    try await fixture.tick()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("\r· watching Codex aaaaa…\u{1B}[K"))
    #expect(!fixture.error.contains("· watching Codex aaaaaaaa"))
  }
}

extension SessionWatchTests {
  @Test(arguments: [[], ["--full"], ["--thinking", "on"]])
  func digestAsksWithoutThinkingUnlessChosen(_ options: [String]) async throws {
    let fixture = try SessionWatchFixture(scripts: [
      options == ["--full"] ? SessionWatchFixture.fullResponse : SessionWatchFixture.response
    ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run(options: options) }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let expected =
      options.isEmpty ? " thinking=off " : options == ["--full"] ? "(default) " : " thinking=on "
    #expect(fixture.error.contains(expected))
    #expect(fixture.error.contains(" thinking=off ") == options.isEmpty)
  }
}

/// Each delay in a script waits for its own release, so a test can look at the pane mid-stream.
private struct SteppedDelay: Clock {
  typealias Instant = ContinuousClock.Instant
  let now = ContinuousClock.now
  var minimumResolution: Duration { .nanoseconds(1) }
  let entered = WatchCounter()
  let released = WatchCounter()

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    entered.advance()
    try await released.wait(entered.count)
    try Task.checkCancellation()
  }
}

extension SessionWatchTests {
  private static func stream(_ chunks: [String]) -> [MockProvider.Step] {
    chunks.flatMap { [.event(.text($0)), .delay(.seconds(1))] } + [.event(.finished(.stop))]
  }

  @Test func digestIsWrittenAsItsPartsArrive() async throws {
    let delay = SteppedDelay()
    let term = "<term><word>herd</word><meaning>惊群</meaning><here>并发重试</here></term>"
    let fixture = try SessionWatchFixture(
      scripts: [
        Self.stream([
          "<gist>First.</gist>", "<asks><ask>Approve it.</ask>", "</asks><terms>" + term,
          term + term + term + "</terms>",
        ])
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer {
      for _ in 0..<4 { delay.released.advance() }
      fixture.stop(task)
    }
    // The stream is held after each chunk: what is on screen then arrived before the rest.
    try await fixture.outputs.wait(1)
    #expect(fixture.output.hasSuffix("─\nFirst.\n"))
    try await delay.entered.wait(1)
    delay.released.advance()
    try await fixture.outputs.wait(2)
    #expect(fixture.output.hasSuffix("─\nFirst.\n\n→ Approve it.\n"))
    try await delay.entered.wait(2)
    delay.released.advance()
    try await fixture.outputs.wait(3)
    #expect(fixture.output.hasSuffix("→ Approve it.\n\n· herd：惊群；并发重试\n"))
    try await delay.entered.wait(3)
    delay.released.advance()
    try await delay.entered.wait(4)
    delay.released.advance()
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    // One separator, and the fourth term is dropped.
    #expect(fixture.output.components(separatedBy: "── Codex · ").count == 2)
    #expect(fixture.output.components(separatedBy: "· herd：").count == 4)
  }

  @Test func digestGroupsKeepTheirOrderWhateverOrderTheTagsArriveIn() async throws {
    let delay = SteppedDelay()
    let fixture = try SessionWatchFixture(
      scripts: [
        Self.stream(["<asks><ask>Approve it.</ask></asks>", "<gist>Ready.</gist><terms></terms>"])
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer {
      for _ in 0..<2 { delay.released.advance() }
      fixture.stop(task)
    }
    try await delay.entered.wait(1)
    delay.released.advance()
    try await fixture.outputs.wait(2)
    #expect(fixture.output.hasSuffix("─\nReady.\n\n→ Approve it.\n"))
    try await delay.entered.wait(2)
    delay.released.advance()
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
  }

  @Test func aMalformedItemIsNeverWritten() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      [
        .event(
          .text(
            "<gist>Ready.</gist><asks><ask>Approve it.</ask><ask></ask><ask>Late.</ask></asks>"
              + "<terms><term><word>queue</word></term></terms>")), .event(.finished(.stop)),
      ]
    ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.output.hasSuffix("─\nReady.\n\n→ Approve it.\n"))
    #expect(
      fixture.error.components(separatedBy: "could not recognise sections in the model output")
        .count == 2)
  }

  @Test func aReplyWaitingHereIsExplainedBeforeWatchMovesOn() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      SessionWatchFixture.response, SessionWatchFixture.response, SessionWatchFixture.response,
    ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    for _ in 0..<9 { try await fixture.tick() }
    // The same tick reads a new reply here and finds a new session.
    try fixture.append(fixture.records(2))
    let path = SessionWatchFixture.path("codex", id: "later")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "later")
      + SessionWatchFixture.lines(fixture.records(3))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    try await fixture.tick()
    try await fixture.handledCompletions.wait(3)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let replies = fixture.provider.recordedRequests.compactMap {
      $0.messages.last?.content.components(separatedBy: "Reply to digest:\n").last
    }
    #expect(replies == ["private-reply-1", "private-reply-2", "private-reply-3"])
  }

  @Test func sessionsKeepSeparateRecordsOfWhatWasExplained() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      SessionWatchFixture.response, SessionWatchFixture.response,
    ])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    // The later session's reply carries the identity the first session's reply has.
    let path = SessionWatchFixture.path("codex", id: "later")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "later")
      + SessionWatchFixture.lines(fixture.records(1, reply: "other-reply"))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    for _ in 0..<10 { try await fixture.tick() }
    try await fixture.handledCompletions.wait(2)
    #expect(
      fixture.provider.recordedRequests.last?.messages.last?.content.hasSuffix(
        "Reply to digest:\nother-reply") == true)
    // The first session is touched without a new reply: watch goes back and explains nothing.
    fixture.state.withLock { $0.files[fixture.path]?.modified = .distantFuture }
    for _ in 0..<10 { try await fixture.tick() }
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("pl: following Codex session aaaaaaaa (started "))
    #expect(fixture.provider.recordedRequests.count == 2)
  }

  @Test func anAbortedTurnIsNotShownAsWorking() async throws {
    let fixture = try SessionWatchFixture()
    var env = fixture.environment()
    env.stderrIsTTY = true
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait(2)
    try fixture.append(Array(fixture.records(1).dropLast()))
    try await fixture.tick()
    #expect(fixture.error.hasSuffix("\r· Codex is working…\u{1B}[K"))
    try fixture.append([
      SessionFixture.codexRecord("event_msg", ["type": "turn_aborted", "turn_id": "t1"])
    ])
    try await fixture.tick()
    #expect(fixture.error.hasSuffix("\r· watching Codex aaaaaaaa\u{1B}[K"))
    fixture.signal()
    #expect(await fixture.result(task) == 130)
  }

  @Test func fullModeNamesTheOlderLinesItMaySend() async throws {
    let fixture = try SessionWatchFixture(scripts: [SessionWatchFixture.fullResponse])
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run(options: ["--full"]) }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(
      fixture.error.replacingOccurrences(of: "\n    ", with: " ").contains(
        "with up to 3,000 characters of earlier conversation, and for a one-line reply up to 900 characters of older lines that mention it. Ctrl-C to stop."
      ))
  }
}

extension SessionWatchTests {
  private static func line(_ record: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: record, options: .sortedKeys)
  }

  @Test func aTurnThatStoppedWithoutAReplyIsNotInProgress() throws {
    // Claude Code: an API error ends the turn; a later reply in the same turn reopens it.
    var claude = ClaudeSessionParser()
    claude.feed(try Self.line(SessionFixture.user("question", id: "u1")))
    #expect(claude.turnInProgress)
    var failure = SessionFixture.assistant("API Error: 529", id: "e1", stop: "stop_sequence")
    failure["isApiErrorMessage"] = true
    failure["uuid"] = "error-record"
    claude.feed(try Self.line(failure))
    #expect(!claude.turnInProgress)
    var retried = SessionFixture.assistant("partial", id: "m2", stop: "")
    retried["uuid"] = "retried-record"
    claude.feed(try Self.line(retried))
    #expect(claude.turnInProgress)

    // Codex: an aborted turn is over; the next prompt starts one.
    var codex = CodexSessionParser()
    codex.feed(
      try Self.line(
        SessionFixture.codexRecord("event_msg", ["type": "task_started", "turn_id": "t1"])))
    codex.feed(try Self.line(SessionFixture.codexUser("question")))
    #expect(codex.turnInProgress)
    codex.feed(
      try Self.line(
        SessionFixture.codexRecord("event_msg", ["type": "turn_aborted", "turn_id": "t1"])))
    #expect(!codex.turnInProgress)

    // pi: a tool call keeps the turn open; an abort, an error or a cut-off ends it.
    for (stop, open) in [
      ("toolUse", true), ("aborted", false), ("error", false), ("length", false),
    ] {
      var pi = PiSessionParser()
      pi.feed(try Self.line(SessionFixture.piMessage("user", "question", id: "u1", parent: nil)))
      #expect(pi.turnInProgress)
      pi.feed(
        try Self.line(SessionFixture.piAssistant("partial", id: "a1", parent: "u1", stop: stop)))
      #expect(pi.turnInProgress == open)
    }
  }

  @Test func watchStaysWhileTheBoundTurnIsStillBeingWritten() async throws {
    let fixture = try SessionWatchFixture()
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait()
    try fixture.append(Array(fixture.records(1).dropLast()))
    let path = SessionWatchFixture.path("codex", id: "later")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "later")
      + SessionWatchFixture.lines(fixture.records(2))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    // First check: the bound turn is open and nothing says it has stopped growing.
    for _ in 0..<10 { try await fixture.tick() }
    #expect(!fixture.error.contains("pl: following "))
    #expect(fixture.provider.recordedRequests.isEmpty)
    // Second check: the file has not grown since, so the open turn no longer holds watch back.
    for _ in 0..<10 { try await fixture.tick() }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("pl: following Codex session later (started "))
    #expect(
      fixture.provider.recordedRequests.last?.messages.last?.content.hasSuffix(
        "Reply to digest:\nprivate-reply-2") == true)
  }
}

extension SessionWatchTests {
  @Test(arguments: [true, false])
  func aReplyAlreadyInTheNativeLanguageShowsOnlyItsTerms(_ withTerm: Bool) async throws {
    let term =
      withTerm
      ? "<term><word>lease</word><meaning>租约</meaning><here>任务的占用标记</here></term>" : ""
    let fixture = try SessionWatchFixture(scripts: [
      [
        .event(
          .text(
            "<gist>已修好。</gist><asks><ask>请决定是否放宽。</ask></asks><terms>\(term)</terms>")),
        .event(.finished(.stop)),
      ]
    ])
    try fixture.append(fixture.records(1, reply: "已经改好了，释放 lease 之后再入队。要不要放宽上限？"))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(!fixture.output.contains("已修好"))
    #expect(!fixture.output.contains("→"))
    #expect(
      fixture.output.hasSuffix(
        withTerm ? "─\n· lease：租约；任务的占用标记\n" : " · nothing to explain ──\n"))
  }

  /// Han characters in a Japanese reply are also Chinese letters, but the reader still needs the
  /// gist and the asks of a reply in a third language (#477).
  @Test func aReplyInAThirdLanguageKeepsItsGistAndAsks() async throws {
    let fixture = try SessionWatchFixture(scripts: [
      [
        .event(.text("<gist>改动已完成。</gist><asks><ask>请确认。</ask></asks><terms></terms>")),
        .event(.finished(.stop)),
      ]
    ])
    try fixture.append(fixture.records(1, reply: "認証情報の更新後、接続確認を実行してください。"))
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.output.contains("改动已完成。"))
    #expect(fixture.output.contains("→ 请确认。"))
  }
}

extension SessionWatchTests {
  @Test func theCursorIsHiddenWhileWatchingAndComesBackOnEveryWayOut() async throws {
    let fixture = try SessionWatchFixture()
    var env = fixture.environment()
    env.stderrIsTTY = true
    let termination = OSAllocatedUnfairLock<(@Sendable (UInt) -> Void)?>(initialState: nil)
    env.terminationSource = CLIInterruptSource { receive in
      termination.withLock { $0 = receive }
      return { termination.withLock { $0 = nil } }
    }
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait(2)
    try await fixture.tick()
    #expect(fixture.error.contains("\u{1B}[?25l"))
    #expect(!fixture.error.contains("\u{1B}[?25h"))
    // A kill or a closed terminal: the cursor is back before the process is ended.
    termination.withLock { $0 }?(1)
    #expect(fixture.error.hasSuffix("\u{1B}[?25h"))
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.hasSuffix("pl: stopped watching.\n"))
    #expect(fixture.error.components(separatedBy: "\u{1B}[?25l").count == 2)
    #expect(fixture.error.components(separatedBy: "\u{1B}[?25h").count == 2)
    #expect(termination.withLock { $0 == nil })
  }

  @Test func ctrlCShowsTheCursorBeforeTheLastLineAndAPipeNeverSeesIt() async throws {
    let fixture = try SessionWatchFixture()
    var env = fixture.environment()
    env.stderrIsTTY = true
    let task = Task { [env] in await fixture.run(env) }
    defer { fixture.stop(task) }
    try await fixture.subscribed.wait(2)
    try await fixture.tick()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.hasSuffix("\u{1B}[?25hpl: stopped watching.\n"))

    let piped = try SessionWatchFixture()
    let other = Task { await piped.run() }
    defer { piped.stop(other) }
    try await piped.subscribed.wait()
    try await piped.tick()
    piped.signal()
    #expect(await piped.result(other) == 130)
    #expect(!piped.error.contains("\u{1B}[?25"))
  }

  @Test func pinnedStartupNoticeReadsAsOneSentence() async throws {
    let fixture = try SessionWatchFixture()
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run(selection: "codex:aaaaaaaa-1111") }
    defer { fixture.stop(task) }
    try await fixture.handledCompletions.wait()
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.error.contains("pl: each completed reply is sent redacted to openai ("))
  }
}

extension SessionWatchTests {
  @Test func aReplyWrittenAfterTheLastTickIsReadBeforeWatchMovesOn() async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response, SessionWatchFixture.response,
        SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1))
    let task = Task { await fixture.run() }
    defer {
      delay.released.advance()
      fixture.stop(task)
    }
    try await delay.entered.wait()
    let path = SessionWatchFixture.path("codex", id: "later")
    let bytes =
      try SessionWatchFixture.metadata("codex", id: "later")
      + SessionWatchFixture.lines(fixture.records(3))
    fixture.state.withLock { $0.files[path] = SessionWatchFixture.File(data: bytes) }
    // The new session is found while the first request is still running.
    for _ in 0..<10 { try await fixture.tick() }
    // No tick follows this reply before the request ends.
    try fixture.append(fixture.records(2))
    delay.released.advance()
    try await fixture.handledCompletions.wait(3)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let replies = fixture.provider.recordedRequests.compactMap {
      $0.messages.last?.content.components(separatedBy: "Reply to digest:\n").last
    }
    #expect(replies == ["private-reply-1", "private-reply-2", "private-reply-3"])
  }
}
