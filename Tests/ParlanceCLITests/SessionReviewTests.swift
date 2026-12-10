import Foundation
import ParlanceCore
import Testing

@testable import ParlanceCLI

struct SessionInputReviewTests {
  @Test func claudeSyntheticAndAPIErrorRepliesAreIgnored() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    var synthetic = SessionFixture.assistant(
      "HIDDEN SYNTHETIC", id: "synthetic", stop: "stop_sequence")
    var message = try #require(synthetic["message"] as? [String: Any])
    message["model"] = "<synthetic>"
    synthetic["message"] = message
    var apiError = SessionFixture.assistant("HIDDEN API ERROR", id: "error")
    apiError["isApiErrorMessage"] = true
    try fixture.claude([
      SessionFixture.user("Real question.", id: "u"),
      SessionFixture.assistant("Real reply.", id: "a"), synthetic, apiError,
    ])
    let source = ClaudeSessionSource(access: fixture.environment.sessionFileAccess)
    #expect(
      try source.turns(in: #require(source.sessions(cwd: fixture.cwd).first)) == [
        SessionTurn(index: 1, prompt: "Real question.", reply: "Real reply.", complete: true)
      ])
    let prepared = try SessionInput.prepare("claude", text: [], environment: fixture.environment)
    #expect(prepared.input == "Real reply.")
  }

  @Test func fileContextKeepsAFullMarginAndDropsOnlyAShortCutLine() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    let file = fixture.home.appendingPathComponent("context.txt")
    let read = { try CommandInput.context(file.path, environment: fixture.environment) }
    // Escapes before the cut are removed first, so the kept text fills the margin.
    let escaped = String(repeating: "\u{1B}[31m\u{1B}[0m", count: 100)
    let safe = String(repeating: "safe line\n", count: 1500)
    try Data((String(repeating: "x", count: 20_000) + " CUT LINE\n" + escaped + safe).utf8)
      .write(to: file)
    let full = try #require(try read())
    #expect(!full.contains("\u{1B}"))
    #expect(full.utf8.count == CommandInput.contextBytes)
    #expect(full.hasSuffix(safe))
    // One long line keeps its tail instead of becoming empty.
    for size in [
      CommandInput.contextBytes - 1, CommandInput.contextBytes + 1, CommandInput.contextReadBytes,
    ] {
      try Data(String(repeating: "x", count: size).utf8).write(to: file)
      #expect(try read() == String(repeating: "x", count: min(size, CommandInput.contextBytes)))
    }
    // Cut inside a run of escapes: the escape-free remainder is short, so the core would not
    // skip its partial first line; it is dropped here.
    let short = String(repeating: "safe line\n", count: 100)
    try Data(
      ("HEAD " + String(repeating: "\u{1B}[0m", count: 20_000) + " CUT LINE\n" + short).utf8
    ).write(to: file)
    #expect(try read() == short)
    try Data(String(repeating: "\u{1B}[0m", count: 20_000).utf8).write(to: file)
    #expect(try read() == nil)
  }
}
