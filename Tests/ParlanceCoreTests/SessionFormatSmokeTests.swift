import Foundation
import Testing

@testable import ParlanceCore

#if canImport(os)
  import os
#endif

struct SessionFormatSmokeTests {
  @Test func missingStoresAreNotApplicable() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    var output: [String] = []
    #expect(
      SessionFormatSmoke.run(
        access: fixture.access, installed: { _ in true }, sink: { output.append($0) })
    )
    #expect(
      output
        == AgentSessionKind.allCases.map {
          "agent=\($0.rawValue) version=N/A sessions=0 turns=0 complete_replies=0 unrecognized=0"
        })
  }

  @Test func uninstalledAgentsAreNotRead() {
    let access = SessionFileAccess(
      homeDirectory: "/synthetic", variables: [:],
      listDirectory: { _ in
        Issue.record("unexpected directory read")
        return []
      },
      modificationDate: { _ in
        Issue.record("unexpected stat")
        return .distantPast
      },
      readLines: { _, _ in Issue.record("unexpected session read") })
    var output: [String] = []
    #expect(
      SessionFormatSmoke.run(access: access, installed: { _ in false }, sink: { output.append($0) })
    )
    #expect(output.count == AgentSessionKind.allCases.count)
    #expect(output.allSatisfy { $0.contains("version=N/A") })
  }

  @Test(arguments: AgentSessionKind.allCases)
  func unrecognizedStoreFails(_ kind: AgentSessionKind) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    let file = try add(fixture, kind: kind)
    try Data("{\"future_format\":\"synthetic-private-text\"}\n".utf8).write(to: file)
    var output: [String] = []
    #expect(
      !SessionFormatSmoke.run(
        access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) }))
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=unrecognized sessions=0 turns=0 complete_replies=0 unrecognized=1"
      ))
  }

  @Test(arguments: AgentSessionKind.allCases, [3, 20])
  func newestUnrecognizedCandidatesCannotFallBack(_ kind: AgentSessionKind, _ count: Int) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0...count {
      let file = try add(fixture, kind: kind, id: "private-session-id-\(index)")
      if index > 0 {
        try Data("{\"future_format\":\"private-question /private/path\"}\n".utf8).write(to: file)
      }
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) })
    #expect(!passed)
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=unrecognized sessions=0 turns=0 complete_replies=0 unrecognized=\(count)"
      ))
    let leaked = output.joined().contains("private-") || output.joined().contains("/private/path")
    #expect(!leaked)
  }

  @Test(arguments: AgentSessionKind.allCases, [false, true])
  func unrecognizedCandidatesConsumeWindow(_ kind: AgentSessionKind, _ latestComplete: Bool) throws
  {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0..<21 {
      let file = try add(
        fixture, kind: kind, id: "private-session-id-\(index)",
        complete: index == 0 || (index == 20 && latestComplete))
      if (1..<20).contains(index) { try Data("{}\n".utf8).write(to: file) }
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) })
    #expect(passed == latestComplete)
    let replies = latestComplete ? 1 : 0
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=\(version(kind)) sessions=1 turns=1 complete_replies=\(replies) unrecognized=19"
      ))
  }

  @Test(arguments: [AgentSessionKind.claude, .codex], [false, true])
  func skippedCandidatesDoNotConsumeWindow(_ kind: AgentSessionKind, _ includeSession: Bool) throws
  {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    if includeSession {
      let file = try add(fixture, kind: kind)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
    }
    for index in 1...21 {
      let file =
        kind == .claude
        ? try fixture.claude([["isSidechain": true]], id: "skipped-\(index)")
        : try fixture.codex([], id: "skipped-\(index)", source: ["subagent": [:]])
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) })
    #expect(passed)
    let count = includeSession ? 1 : 0
    let label = includeSession ? version(kind) : "N/A"
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=\(label) sessions=\(count) turns=\(count) complete_replies=\(count) unrecognized=0"
      ))
  }

  @Test func partiallyInstalledAgentsOnlyVisitInstalledStore() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for kind in AgentSessionKind.allCases { try add(fixture, kind: kind) }
    let visits = OSAllocatedUnfairLock(initialState: [String]())
    var access = fixture.access
    let listDirectory = access.listDirectory
    access.listDirectory = { path in
      visits.withLock { $0.append(path) }
      return try listDirectory(path)
    }
    let passed = SessionFormatSmoke.run(
      access: access, installed: { $0 == .claude }, sink: { _ in })
    #expect(passed)
    let onlyClaude = visits.withLock { paths in
      !paths.isEmpty && paths.allSatisfy { $0.hasPrefix(fixture.home.path + "/.claude/") }
    }
    #expect(onlyClaude)
  }

  @Test(arguments: AgentSessionKind.allCases)
  func recognizedSessionsWithoutCompleteRepliesFail(_ kind: AgentSessionKind) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    try add(fixture, kind: kind, complete: false)
    var output: [String] = []
    #expect(
      !SessionFormatSmoke.run(
        access: fixture.access, installed: { _ in true }, sink: { output.append($0) }))
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=\(version(kind)) sessions=1 turns=1 complete_replies=0 unrecognized=0"
      ))
  }

  @Test func countsRecentTwentyPerSourceWithoutPrintingPrivateFields() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for (sourceIndex, kind) in AgentSessionKind.allCases.enumerated() {
      for index in 0..<21 {
        let file = try add(
          fixture, kind: kind, id: "private-session-id-\(index)", complete: index != 0)
        try FileManager.default.setAttributes(
          [.modificationDate: Date(timeIntervalSince1970: Double(sourceIndex * 100 + index))],
          ofItemAtPath: file.path)
      }
    }
    var output: [String] = []
    #expect(
      SessionFormatSmoke.run(
        access: fixture.access, installed: { _ in true }, sink: { output.append($0) })
    )
    #expect(
      output
        == AgentSessionKind.allCases.map {
          "agent=\($0.rawValue) version=\(version($0)) sessions=20 turns=20 complete_replies=20 unrecognized=0"
        })
    let leaked = [
      "private-session-id", fixture.home.path, fixture.cwd, "private-question", "private-reply",
    ]
    .contains { output.joined().contains($0) }
    #expect(!leaked)
  }

  @Test func oldCompleteReplyCannotHideRecentFormatFailure() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0..<6 {
      let file = try add(
        fixture, kind: .claude, id: "private-session-id-\(index)", complete: index == 0,
        version: index == 0 ? "1.0.0" : "2.1.318")
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    #expect(
      !SessionFormatSmoke.run(access: fixture.access, installed: { _ in true }, sink: { _ in }))
  }

  @Test(arguments: AgentSessionKind.allCases)
  func recentFailedRunsCanUseEarlierReplyOfSameVersion(_ kind: AgentSessionKind) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0..<6 {
      let file = try add(
        fixture, kind: kind, id: "private-session-id-\(index)", complete: index == 0)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) })
    #expect(passed)
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=\(version(kind)) sessions=6 turns=6 complete_replies=1 unrecognized=0"
      ))
  }

  @Test(arguments: AgentSessionKind.allCases)
  func differentVersionReplyInsideWindowCannotPass(_ kind: AgentSessionKind) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0..<4 {
      // Latest means modification time, even when its version number is lower.
      let file = try add(
        fixture, kind: kind, id: "private-session-id-\(index)", complete: index == 0,
        version: index == 0 ? "99" : "1")
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == kind }, sink: { output.append($0) })
    #expect(!passed)
    #expect(
      output.contains(
        "agent=\(kind.rawValue) version=1,99 sessions=3 turns=3 complete_replies=0 unrecognized=0"))
  }

  @Test(arguments: ["2", "3"])
  func sameVersionReplyOutsideWindowCannotPass(_ interveningVersion: String) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    for index in 0..<21 {
      let file = try add(
        fixture, kind: .pi, id: "private-session-id-\(index)", complete: index == 0,
        version: index == 0 || index == 20 ? "3" : interveningVersion)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: Double(index))], ofItemAtPath: file.path)
    }
    var output: [String] = []
    let passed = SessionFormatSmoke.run(
      access: fixture.access, installed: { $0 == .pi }, sink: { output.append($0) })
    #expect(!passed)
    let versions = interveningVersion == "3" ? "3" : "2,3"
    let count = interveningVersion == "3" ? 20 : 1
    #expect(
      output.contains(
        "agent=pi version=\(versions) sessions=\(count) turns=\(count) complete_replies=0 unrecognized=0"
      ))
  }

  @Test(arguments: [
    "private-session-id /private/path\nprivate-question", "1.2.3\n", "1.2.3\r", "1.2.3\r\n",
  ])
  func unsafeVersionAndReadErrorsNeverReachOutput(_ version: String) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    try fixture.claude([
      [
        "type": "user", "version": version,
        "message": ["content": "private-question"],
      ],
      SessionFixture.assistant("private-reply", id: "private-reply-id"),
    ])
    var output: [String] = []
    #expect(
      SessionFormatSmoke.run(
        access: fixture.access, installed: { _ in true }, sink: { output.append($0) })
    )
    #expect(
      output.first
        == "agent=claude version=unknown sessions=1 turns=1 complete_replies=1 unrecognized=0")
    var access = fixture.access
    let readLines = access.readLines
    access.readLines = { path, visit in
      var stopped = false
      try readLines(path) { data in
        // Source metadata stops at the first record; the full transcript asks for more.
        stopped = !visit(data)
        return !stopped
      }
      if !stopped {
        throw NSError(domain: "private-session-id /private/path private-reply", code: 1)
      }
    }
    output = []
    #expect(
      !SessionFormatSmoke.run(access: access, installed: { _ in true }, sink: { output.append($0) })
    )
    let leaked = output.joined().contains("private-") || output.joined().contains("/private/path")
    #expect(!leaked)
  }

  @Test func optInIsDisabledByDefaultAndInCI() {
    #expect(!SessionFormatSmoke.enabled([:]))
    #expect(!SessionFormatSmoke.enabled(["PL_SESSION_SMOKE": "0"]))
    #expect(SessionFormatSmoke.enabled(["PL_SESSION_SMOKE": "1"]))
    #expect(!SessionFormatSmoke.enabled(["PL_SESSION_SMOKE": "1", "CI": ""]))
  }

  @Test(.enabled(if: SessionFormatSmoke.enabled(ProcessInfo.processInfo.environment)))
  func localSessionFormats() {
    let env = ProcessInfo.processInfo.environment
    let passed = SessionFormatSmoke.run(
      access: .live(variables: env),
      installed: { kind in
        (env["PATH"] ?? "").split(separator: ":").contains {
          FileManager.default.isExecutableFile(atPath: String($0) + "/" + kind.rawValue)
        }
      }, sink: { print($0) })
    #expect(passed, "Session format smoke failed; see agent counts above")
  }

  private func version(_ kind: AgentSessionKind) -> String {
    switch kind {
    case .claude: "2.1.318"
    case .codex: "0.166.0"
    case .pi: "3"
    }
  }

  @discardableResult
  private func add(
    _ fixture: SessionFixture, kind: AgentSessionKind, id: String = "private-session-id",
    complete: Bool = true, version: String? = nil
  ) throws -> URL {
    switch kind {
    case .claude:
      var user = SessionFixture.user("private-question", id: "private-question-id")
      user["version"] = version ?? self.version(kind)
      return try fixture.claude(
        [
          user,
          SessionFixture.assistant(
            "private-reply", id: "private-reply-id", stop: complete ? "end_turn" : "tool_use"),
        ], id: id)
    case .codex:
      return try fixture.codex(
        [SessionFixture.codexUser("private-question")]
          + (complete ? [SessionFixture.complete("private-turn-id", "private-reply")] : []),
        id: id, version: version ?? self.version(kind))
    case .pi:
      return try fixture.pi(
        [
          SessionFixture.piMessage(
            "user", "private-question", id: "private-question-id", parent: nil),
          SessionFixture.piAssistant(
            complete ? "private-reply" : "", id: "private-reply-id", parent: "private-question-id",
            stop: complete ? "stop" : "error"),
        ], id: id, version: version ?? self.version(kind))
    }
  }
}

private enum SessionFormatSmoke {
  static func enabled(_ env: [String: String]) -> Bool {
    env["CI"] == nil && env["PL_SESSION_SMOKE"] == "1"
  }

  static func run(
    access: SessionFileAccess, installed: (AgentSessionKind) -> Bool, sink: (String) -> Void
  ) -> Bool {
    var passed = true
    for kind in AgentSessionKind.allCases {
      let notApplicable =
        "agent=\(kind.rawValue) version=N/A sessions=0 turns=0 complete_replies=0 unrecognized=0"
      guard installed(kind) else {
        sink(notApplicable)
        continue
      }
      let source: any SessionSource
      let files: [String]
      let metadata: (String, Date) -> SessionMetadata
      switch kind {
      case .claude:
        let reader = ClaudeSessionSource(access: access)
        source = reader
        files = reader.files()
        metadata = { reader.metadata(path: $0, modified: $1) }
      case .codex:
        let reader = CodexSessionSource(access: access)
        source = reader
        files = reader.files()
        metadata = { reader.metadata(path: $0, modified: $1) }
      case .pi:
        let reader = PiSessionSource(access: access)
        source = reader
        files = reader.files()
        metadata = { reader.metadata(path: $0, modified: $1) }
      }
      let candidates = files.compactMap { path -> (path: String, modified: Date)? in
        guard let modified = try? access.modificationDate(path) else { return nil }
        return (path, modified)
      }.sorted {
        if $0.modified != $1.modified { return $0.modified > $1.modified }
        return $0.path < $1.path
      }
      var window: [SessionMetadata] = []
      for candidate in candidates {
        let entry = metadata(candidate.path, candidate.modified)
        if case .skipped = entry { continue }
        window.append(entry)
        if window.count == 20 { break }
      }
      guard let newest = window.first else {
        sink(notApplicable)
        continue
      }
      let unrecognized = window.filter {
        if case .unrecognized = $0 { return true }
        return false
      }.count
      // Unknown formats occupy the window. Never let catalog filtering turn a newly unreadable
      // format into an older successful session; intentional exclusions do not consume a slot.
      guard case .session(let latest) = newest else {
        sink(
          "agent=\(kind.rawValue) version=unrecognized sessions=0 turns=0 complete_replies=0 unrecognized=\(unrecognized)"
        )
        passed = false
        continue
      }
      let recognized = window.compactMap(\.ref)
      // A failed run is not a format change: any same-version success inside the window suffices.
      let sessions = recognized.filter { $0.version == latest.version }
      var turns = 0
      var replies = 0
      for session in sessions {
        do {
          let transcript = try source.turns(in: session)
          turns += transcript.count
          replies +=
            transcript.filter { $0.complete && !SessionTranscript.visible($0.reply).isEmpty }.count
        } catch {
          // File errors can carry paths. Another same-version session may still prove readability.
          continue
        }
      }
      let versions = Set(recognized.map { safeVersion($0.version) }).sorted().joined(separator: ",")
      sink(
        "agent=\(kind.rawValue) version=\(versions.isEmpty ? "unknown" : versions) sessions=\(sessions.count) turns=\(turns) complete_replies=\(replies) unrecognized=\(unrecognized)"
      )
      if replies == 0 { passed = false }
    }
    return passed
  }

  private static func safeVersion(_ value: String) -> String {
    // Validate ASCII bytes so line terminators cannot acquire regex-engine-dependent meanings.
    let bytes = value.utf8
    guard !bytes.isEmpty, bytes.count <= 64 else { return "unknown" }
    var needsDigit = true
    for byte in bytes {
      if (48...57).contains(byte) {
        needsDigit = false
      } else if byte == 46 && !needsDigit {
        needsDigit = true
      } else {
        return "unknown"
      }
    }
    return needsDigit ? "unknown" : value
  }
}
