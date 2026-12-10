import Testing

@testable import ParlanceCore

#if canImport(os)
  import os
#endif

private let input = "Keep the reply unchanged."
private let remainder = "<plain>First explanation.</plain><terms></terms>"

/// Observe the provider token and optionally cancel the caller at the moment a copy is detected.
private struct ObservedProvider: LLMProvider {
  let mock: MockProvider
  let tokens = OSAllocatedUnfairLock(initialState: [LLMCancellation]())
  var cancelCaller: LLMCancellation?

  func stream(_ request: LLMRequest, cancellation: LLMCancellation) -> AsyncThrowingStream<
    LLMEvent, any Error
  > {
    tokens.withLock { $0.append(cancellation) }
    if let cancelCaller { cancellation.onCancel { cancelCaller.cancel() } }
    return mock.stream(request, cancellation: cancellation)
  }
}

/// Streams the start of the input as a translation, then reports the request's token when the
/// runner asks for more: it has handled that chunk, so the copy check holds it. Ends on cancel.
private struct HeldProvider: LLMProvider {
  let held: AsyncStream<LLMCancellation>.Continuation
  let requests = OSAllocatedUnfairLock(initialState: 0)

  func stream(_ request: LLMRequest, cancellation: LLMCancellation) -> AsyncThrowingStream<
    LLMEvent, any Error
  > {
    requests.withLock { $0 += 1 }
    let pulls = OSAllocatedUnfairLock(initialState: 0)
    return AsyncThrowingStream {
      if pulls.withLock({
        $0 += 1
        return $0
      }) == 1 {
        return .text("<translation>Keep the ")
      }
      held.yield(cancellation)
      await withCheckedContinuation { resume in cancellation.onCancel { resume.resume() } }
      throw LLMError.aborted
    }
  }
}

private func subject(
  _ text: String = input, conversation: Bool = true, context: ExplainContext? = .tail("User: Echo")
) -> PreparedSubject {
  PreparedSubject(
    subject: ExplainSubject(
      input: text, context: context, inputRedaction: .redact, conversation: conversation))
}

private func events(_ chunks: [String]) -> [MockProvider.Step] {
  chunks.map { .event(.text($0)) } + [.event(.finished(.stop))]
}

private func collect(
  _ prepared: PreparedSubject, _ provider: any LLMProvider, settings: ExplainSettings = .init(),
  cancellation: LLMCancellation = LLMCancellation()
) async throws -> ([SectionsSnapshot], ExplainQuick, [ExplainUpdate<ExplainQuick>]) {
  try await bounded {
    var updates: [ExplainUpdate<ExplainQuick>] = []
    var snapshots: [SectionsSnapshot] = []
    var completed: [ExplainQuick] = []
    for try await update in ExplainRunner.quick(
      prepared: prepared, settings: settings, provider: provider, cancellation: cancellation)
    {
      updates.append(update)
      if case .sections(let snapshot) = update { snapshots.append(snapshot) }
      if case .completed(let result) = update { completed.append(result) }
    }
    #expect(updates.first == .prepared(prepared))
    #expect(updates.filter { if case .prepared = $0 { true } else { false } }.count == 1)
    #expect(completed.count == 1)
    let result = try #require(completed.first)
    #expect(updates.filter { $0 == .copyRetry }.count == (result.copyRetried ? 1 : 0))
    return (snapshots, result, updates)
  }
}

struct ExplainCopyRetryTests {
  @Test(arguments: [
    (input, ["Keep the ", "reply unchanged."]),
    ("Keep   the\nreply unchanged.", [" Keep the  reply\tunchanged. "]),
    ("Keep the output 2>&1", ["Keep the output 2&g", "t;&amp;1"]),
    ("这段,文字保持原样", ["这段,文字保持原样"]),
    ("共84项，全部通过", ["共84项，全部通过"]),
    ("Ready—set—go!", ["Ready—set—go!"]),
    ("これはかな", ["これはかな"]),
    ("(Don't) re-enter now!", ["(Don't) re-enter now!"]),
    ("C’est l’heure d’aller.", ["C’est l’heure d’aller."]),
    // Entity text already in the input comes back as is.
    ("Keep &amp; unchanged in output.", ["Keep &amp; unch", "anged in output."]),
  ])
  func copyRetriesWithOriginalSubjectAndCombinedUsage(text: String, chunks: [String]) async throws {
    let prepared = subject(text).attaching(.init(name: "notes", text: "Attachment."))
    let first =
      [MockProvider.Step.event(.usage(.init(promptTokens: 3, completionTokens: 1)))]
      + events(["<translation>"] + chunks + ["</translation>", remainder])
    let second = [
      MockProvider.Step.event(.text(explainReply)),
      .event(.usage(.init(promptTokens: 5, completionTokens: 7, reasoningTokens: 2))),
      .event(.finished(.stop)),
    ]
    let provider = ObservedProvider(mock: MockProvider(scripts: [first, second]))
    let (snapshots, result, _) = try await collect(prepared, provider)
    #expect(provider.tokens.withLock { $0.first?.isCancelled } == true)
    #expect(snapshots.map(\.rawText) == [explainReply])
    #expect(result.copyRetried)
    #expect(result.subject == prepared)
    #expect(result.sections?.translation == "译文")
    #expect(result.usage == .init(promptTokens: 8, completionTokens: 8, reasoningTokens: 2))
    let requests = provider.mock.recordedRequests
    try #require(requests.count == 2)
    let (sent, retry) = (requests[0].messages[1].content, requests[1].messages[1].content)
    #expect(sent.contains("<conversation>\nUser: Echo\n</conversation>"))
    #expect(sent.contains("Attached notes"))
    // Lookup mode attaches the session itself, so the retry drops the attachment too.
    #expect(!retry.contains("<conversation>") && !retry.contains("Attached"))
    let inputBlock = try #require(sent.range(of: "<input>"))
    #expect(retry.hasSuffix(sent[inputBlock.lowerBound...]))
    #expect(requests[1].messages[0] == requests[0].messages[0])
    #expect(
      requests[1] == ExplainPrompt.quick(subject: prepared.withoutConversation(), settings: .init())
    )
  }

  @Test func unarmedStreamsEachOriginalChunk() async throws {
    let settings = ExplainSettings()
    for (prepared, languages) in [
      (subject("One two"), settings),
      (subject("`one two three`\n```\nfour five six\n```"), settings),
      (subject("https://host/path /var/log C:\\dir foo123"), settings),
      (subject("두단어 한글"), settings),
      (subject("git diff --stat HEAD"), settings),
      (subject(conversation: false), settings),
      (subject(context: nil), settings),
      (subject(), ExplainSettings(targetLanguage: "fr", nativeLanguage: "fr")),
      (subject(), ExplainSettings(targetLanguage: "en", nativeLanguage: "en-GB")),
      (subject("Use --dry-run or --verbose"), settings),
      (subject("Use (--dry-run) now"), settings),
      (subject("https://例子.测试/目录 /tmp/日本語.txt"), settings),
      (subject("[REDACTED] and [REDACTED] or [REDACTED]"), settings),
      (subject(context: .around(before: "User: Echo", after: "")), settings),
      (
        PreparedSubject(
          subject: ExplainSubject(
            input: input, context: .tail("User: Echo"), inputRedaction: .redact,
            source: ExplainSource(app: "Fictional reader", scope: .none), conversation: true)),
        settings
      ),
    ] {
      let chunks = ["<translation>", prepared.input, "</translation>", remainder]
      let mock = MockProvider(scripts: [events(chunks)])
      let (snapshots, result, _) = try await collect(prepared, mock, settings: languages)
      #expect(!result.copyRetried)
      #expect(mock.recordedRequests.count == 1)
      #expect(snapshots.map(\.rawText) == chunks.indices.map { chunks[...$0].joined() })
    }
  }

  @Test func divergingWordStreamsImmediately() async throws {
    let chunks = ["<translation>K", "eep the ", "reply altered", ".</translation>", remainder]
    let mock = MockProvider(scripts: [events(chunks)])
    let (snapshots, result, _) = try await collect(subject(), mock)
    #expect(snapshots.map(\.rawText) == (2..<chunks.count).map { chunks[...$0].joined() })
    #expect(mock.recordedRequests.count == 1)
    #expect(result.sections?.translation == "Keep the reply altered.")
  }

  @Test func shorterTranslationReleasesHeldPrefixOnClose() async throws {
    let chunks = ["<translation>K", "eep", "</translation>", remainder]
    let mock = MockProvider(scripts: [events(chunks)])
    let (snapshots, result, _) = try await collect(subject(), mock)
    #expect(snapshots.map(\.rawText) == (2..<chunks.count).map { chunks[...$0].joined() })
    #expect(result.sections?.translation == "Keep")
    #expect(!result.copyRetried)
  }

  @Test func retryKeepsPreparedFieldsAndFiltersTheRetry() async throws {
    let term = "rollout status report"
    let tail =
      term + ": a fictional check\n" + String(repeating: "filler line\n", count: 300)
      + "-----BEGIN " + "PRIVATE KEY-----\nFAKE-TEST-ONLY"
    var prepared = PreparedSubject(
      subject: ExplainSubject(
        input: term, context: .tail(tail), inputRedaction: .redact,
        source: ExplainSource(app: "Fictional reader", scope: .focusedText), conversation: true)
    ).attaching(.init(name: "notes", text: "Attachment."))
    prepared.glossary = [.init(target: "word", native: "词", added: "2026-12-01")]
    let retry = prepared.withoutConversation()
    #expect(!prepared.elsewhere.isEmpty)
    #expect(retry.context == nil && retry.elsewhere.isEmpty)
    #expect(retry.pemRedacted && retry.conversation)
    #expect(prepared.attachment != nil && retry.attachment == nil)
    #expect(retry.source == prepared.source)
    #expect(retry.glossary == prepared.glossary && retry.input == prepared.input)
    let mock = MockProvider(scripts: [
      events(["<translation>\(term)</translation>"]),
      events([explainReply.replacingOccurrences(of: "译文", with: "报告, 状态")]),
    ])
    let (snapshots, result, _) = try await collect(prepared, mock)
    #expect(result.copyRetried)
    #expect(result.sections?.terms == [])
    #expect(result.sections?.translation == "报告，状态")
    #expect(snapshots.last?.sections == result.snapshot.sections)
    #expect(mock.recordedRequests.last == ExplainPrompt.quick(subject: retry, settings: .init()))
  }

  @Test func missingTranslationReleasesLatestSnapshotBeforeCompletion() async throws {
    let mock = MockProvider(scripts: [events(["<plain>Partial", " result.</plain>"])])
    let (snapshots, result, updates) = try await collect(subject(), mock)
    #expect(mock.recordedRequests.count == 1)
    #expect(snapshots.map(\.rawText) == ["<plain>Partial result.</plain>"])
    #expect(updates.last == .completed(result))
    #expect(result.eligibility == .malformed)
  }

  @Test func retryFailureAndSecondCopyUseLastAttempt() async throws {
    let copied = "<translation>\(input)</translation>" + remainder
    for (second, expected) in [
      ([MockProvider.Step.error(.transport)], Eligibility.incomplete(.error(.transport))),
      (events(["<plain>Malformed.</plain>"]), .malformed),
      (events([copied]), .eligible),
    ] {
      let mock = MockProvider(scripts: [events([copied]), second])
      let (_, result, _) = try await collect(subject(), mock)
      #expect(mock.recordedRequests.count == 2)
      #expect(result.copyRetried)
      #expect(result.eligibility == expected)
      if expected == .eligible {
        #expect(result.sections?.translation == input)
      } else {
        #expect(result.snapshot.rawText != copied)
      }
    }
  }

  /// The watched attempt streams with its own token; cancelling the caller or dropping the consumer
  /// must reach it while the translation is still held.
  @Test(arguments: [false, true])
  func callerCancellationDuringHeldTranslationStopsTheFirstAttempt(dropConsumer: Bool)
    async throws
  {
    let (held, signal) = AsyncStream<LLMCancellation>.makeStream()
    let provider = HeldProvider(held: signal)
    let token = LLMCancellation()
    defer { token.cancel() }
    let updates = OSAllocatedUnfairLock(initialState: [ExplainUpdate<ExplainQuick>]())
    let consumer = Task {
      for try await update in ExplainRunner.quick(
        prepared: subject(), settings: .init(), provider: provider, cancellation: token)
      { updates.withLock { $0.append(update) } }
    }
    defer { consumer.cancel() }
    let first = try await bounded {
      for await attempt in held { return attempt }
      throw TestDeadline()
    }
    #expect(first !== token)
    if dropConsumer { consumer.cancel() } else { token.cancel() }
    try await bounded { _ = await consumer.result }
    #expect(first.isCancelled)
    #expect(provider.requests.withLock { $0 } == 1)
    let seen = updates.withLock { $0 }
    #expect(!seen.contains(.copyRetry))
    #expect(!seen.contains { if case .sections = $0 { true } else { false } })
    if !dropConsumer {
      guard case .completed(let result) = seen.last else {
        Issue.record("no completion")
        return
      }
      #expect(result.eligibility == .incomplete(.error(.aborted)))
      #expect(!result.copyRetried)
    }
  }

  @Test func callerCancellationAtCopyStopsBeforeRetry() async throws {
    let token = LLMCancellation()
    let provider = ObservedProvider(
      mock: MockProvider(scripts: [events(["<translation>\(input)</translation>", remainder])]),
      cancelCaller: token)
    let (_, result, _) = try await collect(subject(), provider, cancellation: token)
    #expect(!result.copyRetried)
    #expect(token.isCancelled)
    #expect(provider.mock.recordedRequests.count == 1)
    #expect(result.eligibility == .incomplete(.error(.aborted)))
  }
}
