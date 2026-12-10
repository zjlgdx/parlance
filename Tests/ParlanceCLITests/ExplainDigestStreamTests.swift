import Foundation
import Testing

@testable import ParlanceCLI
@testable import ParlanceCore

/// Compare canonical JSON after validating the line ending and timing types, then zeroing
/// durations and sorting keys. JSONEncoder does not promise dictionary key order, so these
/// fixtures compare decoded content, not original escaping, whitespace or raw output bytes.
private func explainGolden(_ output: String) throws -> String {
  enum InvalidGolden: Error { case lineEnding, timing }
  guard output.hasSuffix("\n"), !output.dropLast().hasSuffix("\n"),
    !output.dropLast().hasSuffix("\r")
  else { throw InvalidGolden.lineEnding }
  func numeric(_ value: JSONValue?) -> Bool {
    switch value {
    case .integer, .number: true
    default: false
    }
  }
  let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
  guard case .object(let fields) = decoded, case .object(let values) = fields["timing"],
    numeric(values["total_ms"]),
    values["first_token_ms"] == .null || numeric(values["first_token_ms"])
  else { throw InvalidGolden.timing }
  var object = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
  var timing = try #require(object["timing"] as? [String: Any])
  if !(timing["first_token_ms"] is NSNull) { timing["first_token_ms"] = 0 }
  timing["total_ms"] = 0
  object["timing"] = timing
  return String(
    decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
    as: UTF8.self) + "\n"
}

struct ExplainJSONGoldenTests {
  @Test(arguments: ["quick", "document", "deep-failure", "sigint"])
  func legacyJSON(_ scenario: String) async throws {
    let harness = ExplainHarness(scripts: [
      reply(scenario == "document" ? documentReply : quickReply), [.error(.transport)],
    ])
    var args = ["explain", "input", "--json"]
    if scenario == "document" { args += ["--doc"] }
    if scenario == "deep-failure" { args += ["--deep", "vocab"] }
    let code = await harness.run(args, beforeStart: scenario == "sigint")
    #expect(code == (scenario == "sigint" ? 130 : scenario == "deep-failure" ? 4 : 0))
    let actual = try explainGolden(harness.output)
    let expected = try #require(ExplainJSONGolden.bytes[scenario])
    #expect(actual == expected)
  }
}

private let digestReply =
  "<gist>Translation.</gist><asks><ask>Run tests.</ask></asks><terms><term><word>pool</word><meaning>资源池</meaning><here>连接</here></term></terms>"

private func digestSession(_ reply: String = "The connection pool is ready.") throws
  -> SessionFixture
{
  let fixture = try SessionFixture()
  try fixture.claude([
    SessionFixture.user("Earlier question", id: "u1"),
    SessionFixture.assistant("Earlier answer", id: "a1"),
    SessionFixture.user("Current question", id: "u2"),
    SessionFixture.assistant(reply, id: "a2"),
    SessionFixture.user("Pending question", id: "u3"),
  ])
  return fixture
}

private func streamEvents(_ output: String) throws -> [[String: Any]] {
  try output.split(separator: "\n").map {
    try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
  }
}

struct ExplainDigestStreamTests {
  @Test func combinationsAndHelp() async {
    let cases: [([String], String)] = [
      (["--digest"], "--digest requires --session."),
      (
        ["--digest", "--session", "claude", "--doc"], "--digest and --doc cannot be used together."
      ),
      (
        ["--digest", "--session", "claude", "--deep", "vocab"],
        "--digest and --deep cannot be used together."
      ),
      (
        ["--digest", "--session", "claude", "--context", "x"],
        "--session and --context cannot be used together."
      ),
      (["--stream-json", "--json"], "--stream-json and --json cannot be used together."),
    ]
    for (args, diagnostic) in cases {
      let harness = ExplainHarness()
      #expect(await harness.run(["explain"] + args) == 64)
      #expect(harness.output.isEmpty)
      #expect(harness.error.contains(diagnostic))
      #expect(harness.provider.recordedRequests.isEmpty)
    }
    let help = ExplainHarness()
    #expect(await help.run(["explain", "--help"]) == 0)
    #expect(help.output.contains("--digest"))
    #expect(help.output.contains("--stream-json"))
    #expect(help.output.contains("3,000"))
    #expect(help.output.contains("attachments"))
  }

  @Test(arguments: [false, true]) func digestJSONAndPlain(_ native: Bool) async throws {
    let fixture = try digestSession(native ? "连接池已经准备完成。" : "The connection pool is ready.")
    defer { fixture.remove() }
    let args = ["explain", "--digest", "--session", "claude", "--no-color"]
    let json = ExplainHarness(scripts: [reply(digestReply)])
    #expect(await json.run(args + ["--json"], homeDirectory: fixture.home.path) == 0)
    let object = try json.object()
    #expect(object["mode"] as? String == "digest")
    #expect(object["usage"] is NSNull)
    #expect(object["schema"] as? Int == 1)
    let result = try #require(object["result"] as? [String: Any])
    #expect(Set(result.keys) == ["glossary", "gist", "asks", "terms"])
    #expect(result["gist"] as? String == (native ? "" : "Translation."))
    #expect(result["asks"] as? [String] == (native ? [] : ["Run tests."]))
    let terms = try #require(result["terms"] as? [[String: Any]])
    #expect(terms.count == 1)
    #expect(terms.first?["ipa"] is NSNull)
    for tty in [false, true] {
      let plain = ExplainHarness(scripts: [reply(digestReply)])
      #expect(await plain.run(args, outputTTY: tty, homeDirectory: fixture.home.path) == 0)
      #expect(plain.output.contains("· pool：资源池；连接"))
      #expect(plain.output.contains("Translation.") == !native)
      #expect(plain.output.contains("→ Run tests.") == !native)
      #expect(plain.output.contains("── Claude Code") == tty)
    }
  }

  @Test func digestEmptyMalformedAndTruncated() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let args = ["explain", "--digest", "--session", "claude"]
    for (text, finish, code) in [
      ("<gist></gist><asks></asks><terms></terms>", LLMFinishReason.stop, Int32(0)),
      ("<gist>Translation.</gist><asks><ask></ask></asks><terms></terms>", .stop, 8),
      (digestReply, .length, 8),
    ] {
      let plain = ExplainHarness(scripts: [reply(text, finish: finish)])
      #expect(await plain.run(args, homeDirectory: fixture.home.path) == code)
      #expect(plain.output.isEmpty)
      let json = ExplainHarness(scripts: [reply(text, finish: finish)])
      #expect(await json.run(args + ["--json"], homeDirectory: fixture.home.path) == code)
      let object = try json.object()
      if code == 0 {
        let result = try #require(object["result"] as? [String: Any])
        #expect(result["gist"] as? String == "")
        #expect(result["asks"] as? [String] == [])
        #expect((result["terms"] as? [Any])?.isEmpty == true)
      } else {
        #expect(object["result"] is NSNull)
        #expect(
          (object["error"] as? [String: Any])?["code"] as? String
            == (finish == .stop ? "malformed_sections" : "truncated"))
      }
    }
  }

  @Test func digestRequestScopeAndReasoning() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let args = [
      "explain", "--digest", "--session", "claude", "--show-sent", "--provider", "claude",
    ]
    var sent: [String] = []
    for text in [[], ["  The connection pool is ready.  "], ["A newer reply has arrived."]] {
      let harness = ExplainHarness(scripts: [reply(digestReply)])
      #expect(
        await harness.run(
          args + text, variables: ["ANTHROPIC_API_KEY": "fake-test-key"],
          homeDirectory: fixture.home.path) == 0)
      let request = try #require(harness.provider.recordedRequests.first)
      let content = try #require(request.messages.last?.content)
      sent.append(content)
      #expect(!content.contains("attachment"))
      #expect(!content.contains("session>"))
      #expect(harness.error.contains(content))
      #expect(harness.state.withLock { $0.resolved?.reasoning.thinking } == .off)
    }
    #expect(sent[0] == sent[1])
    #expect(!sent[0].contains("Pending question"))
    #expect(sent[2].contains("Assistant: The connection pool is ready."))
    #expect(sent[2].contains("Pending question"))
    for (options, config) in [
      (["--thinking", "on"], ""), ([], "thinking = 'on'"), (["--effort", "high"], ""),
    ] {
      let explicit = ExplainHarness(scripts: [reply(digestReply)])
      #expect(
        await explicit.run(
          args + options, variables: ["ANTHROPIC_API_KEY": "fake-test-key"], config: config,
          homeDirectory: fixture.home.path) == 0)
      #expect(explicit.state.withLock { $0.resolved?.reasoning.thinking } != .off)
    }
  }

  @Test(arguments: [
    "quick", "document", "digest", "deep", "command", "native",
    "quick-recovered", "document-recovered", "digest-recovered", "deep-recovered",
  ])
  func streamMatchesJSON(_ scenario: String) async throws {
    let mode = scenario.replacingOccurrences(of: "-recovered", with: "")
    let fixture = try digestSession(
      mode == "native" ? "连接池已经准备完成。" : "The connection pool is ready.")
    defer { fixture.remove() }
    let digest = mode == "digest" || mode == "native"
    var text =
      mode == "command"
      ? "<translation>Cleanup.</translation><plain>Deletes.</plain><command><part><code>rm</code><does>Delete.</does><effects>deletes</effects></part></command><terms></terms>"
      : digest ? digestReply : mode == "document" ? documentReply : quickReply
    if scenario.hasSuffix("-recovered") {
      let closer = mode == "document" ? "</part>" : "</term>"
      let range = try #require(text.range(of: closer, options: .backwards))
      text.removeSubrange(range)
    }
    let args =
      ["explain"]
      + (digest ? ["--digest", "--session", "claude"] : [mode == "command" ? "rm x" : "input"])
      + (mode == "document"
        ? ["--doc"] : mode == "deep" ? ["--deep", "vocab", "--deep", "domain"] : [])
    let scripts = [reply(text), reply("<vocab>Words.</vocab>"), reply("<domain>Context.</domain>")]
    let json = ExplainHarness(scripts: scripts)
    let stream = ExplainHarness(scripts: scripts)
    #expect(await json.run(args + ["--json"], homeDirectory: fixture.home.path) == 0)
    #expect(
      await stream.run(args + ["--stream-json"], outputTTY: true, homeDirectory: fixture.home.path)
        == 0)
    let events = try streamEvents(stream.output)
    #expect(events.first?["type"] as? String == "start")
    #expect(events.last?["type"] as? String == "result")
    #expect(events.filter { $0["type"] as? String == "start" }.count == 1)
    var final = try #require(events.last)
    final.removeValue(forKey: "type")
    let start = try #require(events.first)
    #expect(start["schema"] as? Int == 1)
    #expect(start["command"] as? String == "explain")
    for key in ["mode", "provider", "model"] {
      #expect(start[key] as? String == final[key] as? String)
    }
    if digest { #expect(final["usage"] is NSNull) }

    #expect(
      try explainGolden(
        String(decoding: JSONSerialization.data(withJSONObject: final), as: UTF8.self) + "\n")
        == explainGolden(json.output))
    let writes = stream.state.withLock { $0.writes }
    #expect(writes.count == events.count)
    #expect(writes.allSatisfy { $0.hasSuffix("\n") && $0.filter { $0 == "\n" }.count == 1 })
    let beforeProvider = try #require(stream.state.withLock { $0.outputAtProviderCalls.first })
    #expect(try streamEvents(beforeProvider).first?["type"] as? String == "start")
    let body = try #require(final["result"] as? [String: Any])
    var preview: [String: Any] =
      digest ? ["gist": "", "asks": [String](), "terms": [Any]()] : ["terms": [Any]()]
    if mode == "document" { preview["parts"] = [Any]() }

    for event in events.dropFirst().dropLast() {
      let name = try #require(event["name"] as? String)
      if event["type"] as? String == "field" {
        preview[name] = event["value"]
        #expect(
          NSDictionary(dictionary: ["value": event["value"] as Any]).isEqual(to: [
            "value": body[name] as Any
          ]))
      } else {
        let index = try #require(event["index"] as? Int)
        var assembled = (preview[name] as? [Any]) ?? []
        #expect(index == assembled.count)
        assembled.append(event["value"] as Any)
        preview[name] = assembled
        let items = try #require(body[name] as? [Any])
        #expect(
          NSDictionary(dictionary: ["value": event["value"] as Any]).isEqual(to: [
            "value": items[index]
          ]))
      }
    }
    let expectedPreview = body.filter { $0.key != "glossary" && !($0.value is NSNull) }
    #expect(NSDictionary(dictionary: preview).isEqual(to: expectedPreview))
    #expect(events.count > 2)
    if mode == "native" {
      #expect(events.dropFirst().dropLast().allSatisfy { $0["name"] as? String == "terms" })
    }
  }

  @Test func digestStreamsBeforeProviderFinishesAndWaitsForTags() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let clock = ExplainClock()
    let harness = ExplainHarness(
      scripts: [
        [
          .event(
            .text(
              "<terms><term><word>pool</word><meaning>资源池</meaning><here>连接</here></term></terms><gist>Translation.</gi"
            )),
          .delay(.seconds(1)),
          .event(.text("st><asks><ask>Run tests.</ask></asks>")), .hang,
        ]
      ], clock: clock)
    let task = Task {
      await harness.run(
        ["explain", "--digest", "--session", "claude", "--stream-json"],
        homeDirectory: fixture.home.path)
    }
    do {
      _ = try await clock.sleeping.wait()
      #expect(try streamEvents(harness.output).allSatisfy { $0["type"] as? String == "start" })
      clock.advance()
      _ = try await harness.displayed.wait()
      let events = try streamEvents(harness.output)
      #expect(
        events.contains { $0["type"] as? String == "field" && $0["name"] as? String == "gist" })
      #expect(!events.contains { $0["type"] as? String == "result" })
    } catch {
      harness.cancel()
      clock.advance()
      _ = await task.value
      throw error
    }
    harness.cancel()
    #expect(await task.value == 130)
    let events = try streamEvents(harness.output)
    #expect(
      events.dropFirst().dropLast().compactMap { $0["name"] as? String } == [
        "gist", "asks", "terms",
      ])
    #expect((events.last?["error"] as? [String: Any])?["code"] as? String == "aborted")
    let stopped = harness.output
    harness.signal()
    #expect(harness.output == stopped)
  }

  @Test func streamFailuresAndPreflight() async throws {
    for (args, variables, config, expected) in [
      (["input", "--provider", "openai"], [String: String](), "", Int32(3)),
      (["input"], ["OPENAI_API_KEY": "fake-test-key"], "api_key = 'fake'", 78),
      (["--session", "claude"], ["OPENAI_API_KEY": "fake-test-key"], "", 66),
    ] {
      let harness = ExplainHarness()
      #expect(
        await harness.run(
          ["explain", "--stream-json"] + args, variables: variables, config: config) == expected)
      let events = try streamEvents(harness.output)
      #expect(events.count == (expected == 3 ? 1 : 0))
      if expected == 3 { #expect(events.first?["type"] as? String == "result") }
    }
    for failure in ["malformed", "transport", "deep"] {
      let scripts: [[MockProvider.Step]] =
        failure == "transport"
        ? [[.event(.text("<translation>Translation.</translation>")), .error(.transport)]]
        : failure == "deep"
          ? [reply(), [.error(.transport)]]
          : [
            reply(
              "<translation>Translation.</translation><plain>ok</plain><plain>duplicate</plain><terms></terms>"
            )
          ]
      let harness = ExplainHarness(scripts: scripts)
      #expect(
        await harness.run(
          ["explain", "input", "--stream-json"] + (failure == "deep" ? ["--deep", "vocab"] : []))
          == (failure == "malformed" ? 8 : 4))
      let events = try streamEvents(harness.output)
      #expect(events.contains { $0["type"] as? String == "field" })
      #expect(events.last?["status"] as? String == "error")
      #expect(events.last?["result"] is NSNull)
    }
  }

  @Test func copyRetryResetsPreview() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let copied =
      "<plain>First preview.</plain><translation>The connection pool is ready.</translation><terms></terms>"
    let harness = ExplainHarness(scripts: [reply(copied), reply()])
    #expect(
      await harness.run(
        ["explain", "--session", "claude", "--stream-json"], homeDirectory: fixture.home.path) == 0)
    let events = try streamEvents(harness.output)
    #expect(events.filter { $0["type"] as? String == "reset" }.count == 1)
    #expect(events.first { $0["type"] as? String == "reset" }?["reason"] as? String == "copy_retry")
    #expect(events.filter { $0["type"] as? String == "start" }.count == 1)
    #expect(events.last?["status"] as? String == "ok")
  }
}

extension ExplainDigestStreamTests {
  @Test func streamSanitizesAndCapsDigestItems() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let term = "<term><word>pool</word><meaning>资源池</meaning><here>连接</here></term>"
    let response =
      "<gist>\u{1B}[31mTranslation.\u{7}</gist><asks>"
      + String(repeating: "<ask>Run\u{0} tests.</ask>", count: 4) + "</asks><terms>"
      + String(repeating: term, count: 4) + "</terms>"
    let harness = ExplainHarness(scripts: [reply(response)])
    #expect(
      await harness.run(
        ["explain", "--digest", "--session", "claude", "--stream-json"],
        homeDirectory: fixture.home.path) == 0)
    let events = try streamEvents(harness.output)
    #expect(events.filter { $0["name"] as? String == "asks" }.count == 3)
    #expect(events.filter { $0["name"] as? String == "terms" }.count == 3)
    #expect(events.first { $0["name"] as? String == "gist" }?["value"] as? String == "Translation.")
    #expect(events.first { $0["name"] as? String == "asks" }?["value"] as? String == "Run tests.")
    #expect(!harness.output.contains("\\u001b"))
    #expect(!harness.output.contains("\\u0007"))
  }

  @Test func malformedDigestStopsPreviewAtEmptyItem() async throws {
    let fixture = try digestSession()
    defer { fixture.remove() }
    let response = digestReply.replacingOccurrences(
      of: "</asks>", with: "<ask></ask><ask>Do not show.</ask></asks>")
    let harness = ExplainHarness(scripts: [reply(response)])
    #expect(
      await harness.run(
        ["explain", "--digest", "--session", "claude", "--stream-json"],
        homeDirectory: fixture.home.path) == 8)
    let events = try streamEvents(harness.output)
    #expect(events.dropFirst().dropLast().compactMap { $0["name"] as? String } == ["gist", "asks"])
    #expect((events.last?["error"] as? [String: Any])?["code"] as? String == "malformed_sections")
    #expect(events.last?["result"] is NSNull)
  }
}

extension ExplainDigestStreamTests {
  @Test(arguments: ["ask", "word", "meaning", "here"], [false, true])
  func whitespaceDigestItemsUseVisiblePrefix(_ emptyField: String, _ native: Bool) async throws {
    let fixture = try digestSession(native ? "连接池已经准备完成。" : "The connection pool is ready.")
    defer { fixture.remove() }
    let term = "<term><word>pool</word><meaning>资源池</meaning><here>连接</here></term>"
    let badTerm = term.replacingOccurrences(
      of: "<\(emptyField)>"
        + (emptyField == "word" ? "pool" : emptyField == "meaning" ? "资源池" : "连接")
        + "</\(emptyField)>",
      with: "<\(emptyField)>   </\(emptyField)>")
    let asks =
      "<ask>Run tests.</ask>" + (emptyField == "ask" ? "<ask>   </ask><ask>Hidden ask.</ask>" : "")
    let terms = emptyField == "ask" ? term : term + badTerm + term
    let response = "<gist>Translation.</gist><asks>" + asks + "</asks><terms>" + terms + "</terms>"
    let args = ["explain", "--digest", "--session", "claude", "--no-color"]
    // The current parser rejects literal whitespace before the digest decoder runs.
    let rejected = ExplainHarness(scripts: [reply(response)])
    #expect(await rejected.run(args + ["--json"], homeDirectory: fixture.home.path) == 8)
    #expect(try rejected.object()["result"] is NSNull)

    // Exercise the CLI independently with a supplied eligible snapshot containing trim-empty
    // fields. This is an output-layer fixture, not a claim that the parser accepts this response.
    var parser = SectionStreamParser(schema: .explainDigest)
    parser.feed(response)
    let snapshot = parser.finish()
    let subject = PreparedSubject(
      subject: ExplainSubject(input: "A synthetic reply.", inputRedaction: .redact))
    let digest = ExplainDigest(
      subject: subject,
      attempt: RunnerAttempt(
        snapshot: snapshot, eligibility: .eligible, usage: nil))
    func render(_ format: String) throws -> String {
      let harness = ExplainHarness()
      let environment = CLIEnvironment(
        variables: [:], stdinIsTTY: false, stdoutIsTTY: format == "tty", stderrIsTTY: false,
        readStdin: { Data() }, stdout: { text in harness.state.withLock { $0.out += text } },
        stderr: { _ in }, makeProvider: { _ in MockProvider(scripts: []) })
      let provider = ResolvedProvider(
        preset: .openai, baseURL: ProviderPreset.openai.baseURL!,
        model: ProviderPreset.openai.defaultModel!)
      let events =
        format == "stream"
        ? ExplainJSONStream(environment: environment, mode: .digest, provider: provider) : nil
      var output = ExplainOutput(
        environment: environment, json: format == "json", noColor: true, mode: .digest,
        events: events)
      output.input = subject.input
      output.nativeLanguage = "zh-Hans"
      output.digestTermsOnly = native
      try events?.start()
      try output.renderEvents(snapshot)
      output.finishDigest(snapshot, header: "── Claude Code")
      try output.complete(
        quick: nil, deep: [], diagnostic: nil, section: nil, provider: provider, timing: [:],
        digest: digest)
      return harness.output
    }
    let object = try #require(
      JSONSerialization.jsonObject(with: Data(render("json").utf8)) as? [String: Any])
    let result = try #require(object["result"] as? [String: Any])
    #expect(result["asks"] as? [String] == (native ? [] : ["Run tests."]))
    #expect((result["terms"] as? [Any])?.count == (emptyField == "ask" ? 0 : 1))
    let events = try streamEvents(render("stream"))
    let final = try #require(events.last?["result"] as? [String: Any])
    var preview: [String: Any] = ["gist": "", "asks": [Any](), "terms": [Any]()]
    for event in events.dropFirst().dropLast() {
      let name = try #require(event["name"] as? String)
      if event["type"] as? String == "field" {
        preview[name] = event["value"]
      } else {
        var list = (preview[name] as? [Any]) ?? []
        #expect(event["index"] as? Int == list.count)
        list.append(event["value"] as Any)
        preview[name] = list
      }
    }
    #expect(NSDictionary(dictionary: final).isEqual(to: result))
    #expect(NSDictionary(dictionary: preview).isEqual(to: result.filter { $0.key != "glossary" }))
    let expected =
      (native ? "" : "Translation.\n→ Run tests.\n")
      + (emptyField == "ask" ? "" : "· pool：资源池；连接\n")
    for tty in [false, true] {
      let rendered = try render(tty ? "tty" : "plain")
      if !tty {
        #expect(rendered == expected)
      } else {
        let lines = rendered.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("── ") }
        #expect(lines == expected.split(separator: "\n").map(String.init))
      }
    }
  }
}

extension ExplainJSONGoldenTests {
  @Test(arguments: [
    "missing-newline", "extra-newline", "crlf", "total-string", "total-null", "total-bool",
    "first-string", "first-bool",
  ])
  func rejectsInvalidGoldenEnvelope(_ corruption: String) throws {
    let valid = try #require(ExplainJSONGolden.bytes["quick"])
    let invalid: String
    switch corruption {
    case "missing-newline": invalid = String(valid.dropLast())
    case "extra-newline": invalid = valid + "\n"
    case "crlf": invalid = String(valid.dropLast()) + "\r\n"
    case "total-string":
      invalid = valid.replacingOccurrences(of: "\"total_ms\":0", with: "\"total_ms\":\"0\"")
    case "total-null":
      invalid = valid.replacingOccurrences(of: "\"total_ms\":0", with: "\"total_ms\":null")
    case "total-bool":
      invalid = valid.replacingOccurrences(of: "\"total_ms\":0", with: "\"total_ms\":true")
    case "first-string":
      invalid = valid.replacingOccurrences(
        of: "\"first_token_ms\":0", with: "\"first_token_ms\":\"0\"")
    default:
      invalid = valid.replacingOccurrences(
        of: "\"first_token_ms\":0", with: "\"first_token_ms\":true")
    }
    #expect(throws: (any Error).self) { try explainGolden(invalid) }
  }
}
