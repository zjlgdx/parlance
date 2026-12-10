import Foundation
import Testing

@testable import ParlanceCore

#if canImport(os)
  import os
#endif

struct SessionCatalogTests {
  @Test func mixesSourcesByModificationTimeAndStopsAfterEight() throws {
    var tree = CatalogTree()
    for index in 0..<12 {
      let kind = AgentSessionKind.allCases[index % 3]
      try tree.add(kind, id: "session-\(index)", modified: 100 - Double(index))
    }
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let stats = OSAllocatedUnfairLock(initialState: Set<String>())
    var access = tree.access(reads: reads)
    let modificationDate = access.modificationDate
    let readLines = access.readLines
    access.modificationDate = { path in
      stats.withLock { _ = $0.insert(path) }
      return try modificationDate(path)
    }
    access.readLines = { path, visit in
      #expect(stats.withLock { $0.count } == 12)
      try readLines(path, visit)
    }
    let listing = SessionCatalog.recent(access: access)
    #expect(listing.sessions.map(\.ref.id) == (0..<8).map { "session-\($0)" })
    #expect(
      listing.sessions.map(\.kind) == [.claude, .codex, .pi, .claude, .codex, .pi, .claude, .codex])
    #expect(reads.withLock { $0 } == listing.sessions.map(\.ref.path))
    #expect(listing.unrecognized.isEmpty)
  }

  @Test func discoversHashedClaudeProjectsAndResumedOldCodexFiles() throws {
    var tree = CatalogTree()
    let cwd = "/" + String(repeating: "long-project/", count: 30)
    try tree.add(
      .claude, id: "hashed", modified: 20, cwd: cwd,
      directory: "/home/.claude/projects/" + String(repeating: "p", count: 200) + "-a1b2c3")
    try tree.add(
      .codex, id: "resumed", modified: 30,
      directory: "/home/.codex/sessions/2020/01/01")
    try tree.add(.codex, id: "new", modified: 10)
    let listing = SessionCatalog.recent(access: tree.access())
    #expect(listing.sessions.map(\.ref.id) == ["resumed", "hashed", "new"])
    #expect(listing.sessions[1].ref.cwd == cwd)
  }

  @Test(arguments: [AgentSessionKind.claude, .codex])
  func excludedSessionsDoNotReportUnknownFormats(_ kind: AgentSessionKind) throws {
    var tree = CatalogTree()
    let extra: [String: Any] =
      kind == .claude
      ? ["isSidechain": true] : ["source": ["subagent": [:]]]
    try tree.add(kind, id: "excluded", modified: 30, extra: extra)
    let exhausted = SessionCatalog.recent(access: tree.access())
    #expect(exhausted.sessions.isEmpty)
    #expect(exhausted.unrecognized.isEmpty)

    // Reaching the limit after the skipped candidate must not diagnose the unread source.
    try tree.add(.pi, id: "selected", modified: 20)
    try tree.add(kind, id: "unread", modified: 10)
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let limited = SessionCatalog.recent(access: tree.access(reads: reads), limit: 1)
    #expect(limited.sessions.map(\.ref.id) == ["selected"])
    #expect(limited.unrecognized.isEmpty)
    #expect(reads.withLock { $0.count } == 2)
  }

  @Test func claudeKeepsScanningPastSidechainRecordsForAnEligibleSession() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    try fixture.claude([
      ["isSidechain": true], SessionFixture.user("Synthetic question", id: "user"),
    ])
    let source = ClaudeSessionSource(access: fixture.access)
    let sessions = try source.sessions(cwd: fixture.cwd)
    #expect(sessions.map(\.id) == ["aaaaaaaa-1111"])
    let listing = SessionCatalog.recent(access: fixture.access)
    #expect(listing.sessions.map(\.ref) == sessions)
    #expect(listing.unrecognized.isEmpty)
  }

  @Test func skipsMalformedMetadataAndContinuesUntilFull() throws {
    var tree = CatalogTree()
    try tree.add(.pi, id: "broken", modified: 40, extra: ["id": NSNull()])
    try tree.add(.codex, id: "no-cwd", modified: 35, extra: ["cwd": NSNull()])
    try tree.add(.claude, id: "valid", modified: 30)
    try tree.add(.pi, id: "valid-pi", modified: 20)
    try tree.add(.codex, id: "unread", modified: 10)
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let listing = SessionCatalog.recent(access: tree.access(reads: reads), limit: 2)
    #expect(listing.sessions.map(\.ref.id) == ["valid", "valid-pi"])
    #expect(listing.unrecognized == [.codex])
    #expect(reads.withLock { $0.count } == 4)
  }

  @Test func unvisitedSourcesAreNotReportedAsUnrecognized() throws {
    var tree = CatalogTree()
    try tree.add(.claude, id: "first", modified: 30)
    try tree.add(.codex, id: "bad", modified: 20, extra: ["id": NSNull()])
    try tree.add(.pi, id: "last", modified: 10)
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let listing = SessionCatalog.recent(access: tree.access(reads: reads), limit: 1)
    #expect(listing.sessions.map(\.ref.id) == ["first"])
    #expect(listing.unrecognized.isEmpty)
    #expect(reads.withLock { $0.count } == 1)
  }

  @Test func ignoresNestedAndUnrelatedFilesAndSkipsIOFailures() throws {
    var tree = CatalogTree()
    try tree.add(
      .claude, id: "nested", modified: 100,
      directory: "/home/.claude/projects/-project/subagents")
    try tree.add(
      .pi, id: "nested", modified: 100,
      directory: "/home/.pi/agent/sessions/--project--/nested")
    try tree.add(.codex, id: "other", modified: 100)
    let codexDirectory = "/home/.codex/sessions/2026/11/05"
    tree.directories[codexDirectory] = [codexDirectory + "/unrelated.jsonl"]
    try tree.add(.claude, id: "unstatable", modified: 50)
    try tree.add(.claude, id: "unreadable", modified: 40)
    try tree.add(.pi, id: "malformed", modified: 30)
    try tree.add(.pi, id: "valid", modified: 20)
    tree.dates.removeValue(forKey: "/home/.claude/projects/-project/unstatable.jsonl")
    tree.files.removeValue(forKey: "/home/.claude/projects/-project/unreadable.jsonl")
    let malformed = "/home/.pi/agent/sessions/--project--/malformed.jsonl"
    tree.files[malformed] = Data("not JSON".utf8)
    let reads = OSAllocatedUnfairLock(initialState: [String]())
    let listing = SessionCatalog.recent(access: tree.access(reads: reads))
    #expect(listing.sessions.map(\.ref.id) == ["valid"])
    #expect(listing.unrecognized == [.claude])
    #expect(
      reads.withLock { $0 } == [
        "/home/.claude/projects/-project/unreadable.jsonl", malformed,
        "/home/.pi/agent/sessions/--project--/valid.jsonl",
      ])
  }

  @Test func allUnrecognizedAndMissingStores() throws {
    var tree = CatalogTree()
    for kind in AgentSessionKind.allCases {
      try tree.add(kind, id: "bad", modified: 10, extra: ["cwd": NSNull()])
    }
    let listing = SessionCatalog.recent(access: tree.access())
    #expect(listing.sessions.isEmpty)
    #expect(listing.unrecognized == AgentSessionKind.allCases)
    let empty = SessionCatalog.recent(access: CatalogTree().access())
    #expect(empty.sessions.isEmpty && empty.unrecognized.isEmpty)
  }

  @Test(arguments: [0, -1]) func nonpositiveLimitDoesNotRead(_ limit: Int) throws {
    var tree = CatalogTree()
    try tree.add(.claude, id: "one", modified: 10)
    var access = tree.access()
    access.listDirectory = { _ in
      Issue.record("should not list directories")
      return []
    }
    access.readLines = { _, _ in Issue.record("should not read metadata") }
    let listing = SessionCatalog.recent(access: access, limit: limit)
    #expect(listing.sessions.isEmpty && listing.unrecognized.isEmpty)
  }
}

private struct CatalogTree {
  var directories: [String: [String]] = [:]
  var files: [String: Data] = [:]
  var dates: [String: Date] = [:]

  mutating func add(
    _ kind: AgentSessionKind, id: String, modified: Double, cwd: String = "/project",
    directory: String? = nil, extra: [String: Any] = [:]
  ) throws {
    let root: String
    var metadata: [String: Any] = ["id": id, "cwd": cwd, "timestamp": "2026-11-05T14:02:00Z"]
    switch kind {
    case .claude:
      root = directory ?? "/home/.claude/projects/-project"
      metadata["version"] = "fictional"
    case .codex:
      root = directory ?? "/home/.codex/sessions/2026/11/05"
      metadata["cli_version"] = "fictional"
    case .pi:
      root = directory ?? "/home/.pi/agent/sessions/--project--"
      metadata["type"] = "session"
      metadata["version"] = 3
    }
    metadata.merge(extra) { _, new in new }
    let record: [String: Any] =
      kind == .codex ? ["type": "session_meta", "payload": metadata] : metadata
    let path = root + "/" + (kind == .codex ? "rollout-" : "") + id + ".jsonl"
    files[path] = try JSONSerialization.data(withJSONObject: record)
    dates[path] = Date(timeIntervalSince1970: modified)
    var child = path
    while child != "/" {
      let parent = URL(fileURLWithPath: child).deletingLastPathComponent().path
      if !directories[parent, default: []].contains(child) {
        directories[parent, default: []].append(child)
      }
      child = parent
    }
  }

  func access(reads: OSAllocatedUnfairLock<[String]> = .init(initialState: [])) -> SessionFileAccess
  {
    SessionFileAccess(
      homeDirectory: "/home", variables: [:],
      listDirectory: { directories[$0] ?? [] },
      modificationDate: { path in
        guard let date = dates[path] else { throw CocoaError(.fileReadUnknown) }
        return date
      },
      readLines: { path, visit in
        reads.withLock { $0.append(path) }
        guard let data = files[path] else { throw CocoaError(.fileReadUnknown) }
        _ = visit(data)
      })
  }
}
