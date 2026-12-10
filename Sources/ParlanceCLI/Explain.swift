import ArgumentParser
import Foundation
import ParlanceCore

public struct Explain: AsyncParsableCommand {
  public static let configuration = CommandConfiguration(
    commandName: "explain", abstract: "Translate and explain text with optional background context."
  )

  @Argument(help: "Text to explain, or - to read stdin.") var text: [String] = []
  @Option(help: "Local session: claude, codex or pi, optionally followed by :ID.") var session:
    String?
  @Option(help: "Background context file, or - to read stdin.") var context: String?
  @Option(help: "Deep section: vocab or domain (repeatable, in request order).") var deep:
    [String] = []
  @Flag(help: "Explain a whole document (up to 60,000 characters).") var doc = false
  @Flag(
    help:
      "Explain a session reply as a short digest: gist, asks and terms. Like session watch's default mode, sends the reply and up to 3,000 characters of earlier conversation, without session attachments."
  ) var digest = false
  @Flag(
    help:
      "Write NDJSON events: previews as parts close, then the --json object. Previews are display-only; only result is authoritative. A stream ending before result is cancelled."
  ) var streamJSON = false
  @Flag(help: "Show the redacted text sent to the provider on stderr.") var showSent = false
  @Option(help: "Target language (BCP 47).") var target: String?
  @Option(help: "Native language (BCP 47).") var native: String?
  @Option(help: "Provider preset ID.") var provider: String?
  @Option(help: "Model ID.") var model: String?
  @OptionGroup var reasoning: ReasoningOptions
  @Flag(help: "Write one JSON object.") var json = false
  @Flag(help: "Do not read or send the glossary.") var noGlossary = false
  @Flag(help: "Disable color.") var noColor = false
  @Flag(help: "Write request metadata to stderr.") var verbose = false

  public init() {}

  public mutating func run() async throws {
    var environment = CLIEnvironment.current
    let mode: ExplainMode = doc ? .document : digest ? .digest : .quick
    if streamJSON && json {
      try CommandInput.fail("--stream-json and --json cannot be used together.", environment)
    }
    if digest && doc {
      try CommandInput.fail("--digest and --doc cannot be used together.", environment)
    }
    if digest && !deep.isEmpty {
      try CommandInput.fail("--digest and --deep cannot be used together.", environment)
    }
    if digest && session == nil {
      try CommandInput.fail("--digest requires --session.", environment)
    }
    let limit: CommandInput.Limit = doc ? .explainDocument : .explainQuick
    if doc && !deep.isEmpty {
      try CommandInput.fail("--doc and --deep cannot be used together.", environment)
    }
    if doc && session != nil && !text.isEmpty {
      try CommandInput.fail(
        "--doc with --session only supports reply mode. Omit TEXT to explain the latest reply.",
        environment)
    }
    let sections = try deep.map { value in
      guard let section = ExplainDeepSection(rawValue: value) else {
        try CommandInput.fail(
          "unknown deep section. Choose --deep vocab or --deep domain.", environment)
      }
      return section
    }
    if session != nil && context != nil {
      try CommandInput.fail("--session and --context cannot be used together.", environment)
    }
    if context == "-" && (text.isEmpty || text == ["-"]) {
      try CommandInput.fail(
        "input and context cannot both read stdin. Pass TEXT or a context file.", environment)
    }
    let config = try CLIConfiguration.load(environment)
    let prepared: PreparedSubject
    if let session {
      prepared = try SessionInput.prepare(
        session, text: text, environment: environment, replyLimit: limit, digest: digest)
    } else {
      let input = try CommandInput.read(
        text, command: "explain", environment: environment, limit: limit)
      let background = try CommandInput.context(context, environment: environment)
      prepared = PreparedSubject(
        subject: ExplainSubject(
          input: input, context: background.map(ExplainContext.tail), inputRedaction: .redact))
    }
    var resolved = try config.resolve(
      provider, model: model, reasoning: reasoning, environment: environment)
    if digest { applyDigestReasoningDefault(to: &resolved) }
    let events =
      streamJSON ? ExplainJSONStream(environment: environment, mode: mode, provider: resolved) : nil
    let entry = config.providers?[resolved.preset.id]
    do {
      resolved.apiKey = try await KeyLookup(
        preset: resolved.preset, baseURL: resolved.baseURL, command: entry?.apiKeyCommand,
        environment: environment
      ).key(for: resolved)
    } catch let code as ExitCode where code.rawValue == 3 {
      // Key lookup already emitted its actionable diagnostic. Auth failures still get a JSON object;
      // usage/configuration errors keep their pre-request, no-JSON contract.
      try ExplainOutput(
        environment: environment, json: json, noColor: noColor, mode: mode, events: events
      )
      .complete(
        quick: nil, deep: [],
        diagnostic: RewriteDiagnostic(
          code: "auth", exitCode: 3, message: "authentication failed.",
          nextStep: "Check the provider API key."),
        section: nil, provider: resolved,
        timing: [
          "first_token_ms": .null, "total_ms": .number(0),
          "retried": .bool(false), "strict_retry": .bool(false),
        ])
      throw code
    }
    RequestReporter.noteUnknownModel(resolved, environment: environment)
    let reporter = RequestReporter(environment: environment, provider: resolved, verbose: verbose)
    environment = reporter.wrapping(environment)
    let stopTicker = reporter.startTicker()
    defer {
      stopTicker()
      reporter.finish()
    }
    // Match fix: blocked input and key helpers retain the default SIGINT action until this point.
    let interrupts = CLIInterruptHandler(
      source: environment.interruptSource, exitImmediately: environment.exitImmediately,
      onInterrupt: { reporter.interrupt() }, beforeImmediateExit: { reporter.clearBeforeExit() })
    defer { interrupts.stop() }
    var execution = ExplainExecution(
      output: ExplainOutput(
        environment: environment, json: json, noColor: noColor, mode: mode, events: events),
      interrupts: interrupts, showSent: showSent, reporter: reporter)
    if digest {
      let name = session?.split(separator: ":").first
      execution.digestHeader =
        "── " + (name == "claude" ? "Claude Code" : name == "pi" ? "pi" : "Codex")
    }
    try await execution.run(
      prepared: prepared,
      sections: sections,
      settings: ExplainSettings(
        targetLanguage: target ?? config.targetLanguage ?? "en",
        nativeLanguage: native ?? config.nativeLanguage ?? "zh-Hans",
        glossaryEnabled: !noGlossary && (config.glossary ?? true)),
      resolved: resolved)
  }
}

private struct ExplainFailure: Error {
  let diagnostic: RewriteDiagnostic
}

struct ExplainExecution {
  var output: ExplainOutput
  let interrupts: CLIInterruptHandler
  let showSent: Bool
  let reporter: RequestReporter
  var completesCommand = true
  var digestHeader: String?
  var reportsAbort = true
  var reportGlossaryWarning: (@Sendable (String) -> Void)?
  let started = ContinuousClock.now
  var firstToken: Duration?
  var retried = false

  mutating func run(
    prepared: PreparedSubject, sections: [ExplainDeepSection], settings: ExplainSettings,
    resolved: ResolvedProvider
  ) async throws {
    var quick: ExplainQuick?
    var digest: ExplainDigest?
    var document: ExplainDocument?
    var deep: [ExplainDeep] = []
    var activeSection: ExplainDeepSection?
    var diagnostic: RewriteDiagnostic?
    output.nativeLanguage = settings.nativeLanguage
    if output.mode == .digest {
      output.digestTermsOnly = LanguageScripts.isWrittenOnly(
        prepared.input, in: settings.nativeLanguage, ratherThan: settings.targetLanguage)
    }
    do {
      let cancellation = try interrupts.beginOperation()
      let provider: any LLMProvider = ExplainStartingProvider(
        provider: output.environment.makeProvider(resolved), events: output.events)
      if output.mode == .digest {
        reporter.begin(.digest)
        let result = try await consume(
          ExplainRunner.digest(
            prepared: prepared, settings: settings, provider: provider, cancellation: cancellation,
            glossaryStore: output.environment.glossaryStore), settings: settings)
        try finishOperation(result.snapshot, eligibility: result.eligibility)
        digest = result
      } else if output.mode == .document {
        reporter.begin(.document)
        let result = try await consume(
          ExplainRunner.document(
            prepared: prepared, settings: settings, provider: provider, cancellation: cancellation,
            glossaryStore: output.environment.glossaryStore), settings: settings)
        document = result
        try finishOperation(result.snapshot, eligibility: result.eligibility)
      } else {
        reporter.begin(.quick)
        let quickResult = try await consume(
          ExplainRunner.quick(
            prepared: prepared, settings: settings, provider: provider, cancellation: cancellation,
            glossaryStore: output.environment.glossaryStore), settings: settings)
        quick = quickResult
        try finishOperation(quickResult.snapshot, eligibility: quickResult.eligibility)
        // The deep requests send their own message: without the line that closes the quick one
        // (the direction where it is stated, #457, or the translation's language, #468), and with
        // the conversation a copy retry left out (#458). Print it too when it differs from the last quick message shown.
        let shownSubject =
          quickResult.copyRetried ? quickResult.subject.withoutConversation() : quickResult.subject
        if showSent, let first = sections.first,
          let sent = ExplainPrompt.deep(first, subject: quickResult.subject, settings: settings)
            .messages.last?.content,
          sent != ExplainPrompt.quickUser(subject: shownSubject, settings: settings)
        {
          output.environment.stderr(TerminalText.display(sent) + "\n")
        }
        for section in sections {
          let cancellation = try interrupts.beginOperation()
          activeSection = section
          output.startOperation()
          reporter.begin(section == .vocab ? .vocab : .domain)
          let result = try await consume(
            ExplainRunner.deep(
              section, from: quickResult, settings: settings, provider: provider,
              cancellation: cancellation), settings: settings)
          deep.append(result)
          try finishOperation(result.snapshot, eligibility: result.eligibility)
          activeSection = nil
        }
      }
    } catch let failure as ExplainFailure {
      diagnostic = failure.diagnostic
    } catch let error as LLMError {
      // Finalize the request first so the metadata matches its outcome.
      reporter.finish(error: finishRequest() ? .aborted : error)
      diagnostic = RewriteDiagnostic.forError(error)
    }
    if finishRequest() { diagnostic = RewriteDiagnostic.forError(.aborted) }
    let timing: [String: JSONValue] = [
      "first_token_ms": firstToken.map { .number(milliseconds($0)) } ?? .null,
      "total_ms": .number(milliseconds(started.duration(to: .now))),
      "retried": .bool(retried), "strict_retry": .bool(quick?.copyRetried ?? false),
    ]
    if diagnostic == nil, let digest, digest.eligibility == .eligible, let digestHeader {
      output.finishDigest(digest.snapshot, header: digestHeader)
    }
    try output.complete(
      quick: quick, deep: deep, diagnostic: diagnostic, section: activeSection,
      provider: resolved, timing: timing, document: document, digest: digest)
    if let diagnostic {
      if reportsAbort || diagnostic.exitCode != 130 {
        output.environment.stderr(diagnostic.line)
      }
      throw ExitCode(diagnostic.exitCode)
    }
  }

  private func finishRequest() -> Bool {
    if completesCommand { return interrupts.complete() }
    interrupts.endOperation()
    return interrupts.isCancelled
  }

  /// `settings` are the ones the request was built with, so that `--show-sent` prints its message.
  mutating func consume<Result>(
    _ stream: AsyncThrowingStream<ExplainUpdate<Result>, any Error>, settings: ExplainSettings
  ) async throws -> Result {
    var prepared: PreparedSubject?
    output.settings = settings
    for try await update in stream {
      switch update {
      case .prepared(let subject):
        prepared = subject
        output.input = subject.input
        output.format = subject.format
        output.glossary = subject.glossary
        for warning in subject.glossaryWarnings {
          if let reportGlossaryWarning {
            reportGlossaryWarning(warning)
          } else {
            output.environment.stderr("pl: \(warning)\n")
          }
        }
        if showSent {
          let sent =
            switch output.mode {
            case .digest: ExplainPrompt.digestUser(subject: subject)
            case .document: ExplainPrompt.user(subject: subject)
            case .quick: ExplainPrompt.quickUser(subject: subject, settings: settings)
            }
          output.environment.stderr(TerminalText.display(sent) + "\n")
        }
        if subject.pemRedacted {
          output.environment.stderr(
            "pl: a PEM block was redacted from the text sent; a stray marker takes the text around it too. Use --show-sent to inspect.\n"
          )
        }
      case .sections(let snapshot):
        guard !interrupts.isCancelled else { continue }
        if !snapshot.rawText.isEmpty { reporter.firstToken() }
        if firstToken == nil && !snapshot.rawText.isEmpty {
          firstToken = started.duration(to: .now)
        }
        try output.renderEvents(snapshot)
        if output.mode == .digest, let digestHeader {
          output.renderDigest(snapshot, header: digestHeader)
        } else {
          output.render(snapshot)
        }
      case .copyRetry:
        guard !interrupts.isCancelled else { continue }
        output.environment.stderr(
          TerminalText.display(
            "pl: the translation repeated the input unchanged; retrying without the conversation.")
            + "\n")
        reporter.strictRetry()
        try output.events?.write(["type": .string("reset"), "reason": .string("copy_retry")])
        output.startNewBlock()
        if showSent, let prepared {
          let sent = ExplainPrompt.quickUser(
            subject: prepared.withoutConversation(), settings: settings)
          output.environment.stderr(TerminalText.display(sent) + "\n")
        }
      case .retrying(let after, let cause):
        guard !interrupts.isCancelled else { continue }
        retried = true
        reporter.retry(after: after, cause: cause)
      case .completed(let result): return result
      }
    }
    throw LLMError.emptyResponse
  }

  mutating func finishOperation(_ snapshot: SectionsSnapshot, eligibility: Eligibility) throws {
    interrupts.endOperation()
    if interrupts.isCancelled { throw LLMError.aborted }
    if eligibility == .eligible { try output.renderEvents(snapshot) }
    reporter.finish(eligibility: eligibility)
    output.finishOperation(snapshot, eligibility: eligibility)
    if let diagnostic = RewriteDiagnostic.forEligibility(eligibility) {
      throw ExplainFailure(diagnostic: diagnostic)
    }
  }

  private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
  }
}
