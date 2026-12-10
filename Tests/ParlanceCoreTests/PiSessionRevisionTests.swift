import Foundation
import Testing

@testable import ParlanceCore

struct PiSessionRevisionTests {
  @Test func jsonBooleansRemainDistinctFromNumericVersions() throws {
    let cases: [(String, Int?)] = [
      ("true", nil), ("false", nil), ("0", 0), ("1", 1), ("-1", -1), ("2", 2), ("3", 3),
      ("0.0", 0), ("1.0", 1), ("2.0", 2), ("2.5", nil), ("1e0", 1), ("1e100", nil),
      ("255", 255), ("9223372036854775807", Int.max), ("18446744073709551615", nil),
    ]
    for (json, expected) in cases {
      let value = try JSONSerialization.jsonObject(
        with: Data(json.utf8), options: .fragmentsAllowed)
      #expect(PiSessionSource.version(value) == expected, "JSON: \(json)")
    }
  }

  @Test(arguments: ["u1", "u2", "u2+a2"])
  func deletedUsersKeepInvisibleBoundaries(_ removed: String) throws {
    var parser = PiSessionParser()
    var records = [
      SessionFixture.piMessage("user", "Question one", id: "u1", parent: nil),
      SessionFixture.piAssistant("Answer one", id: "a1", parent: "u1"),
      SessionFixture.piMessage("user", "Question two", id: "u2", parent: "a1"),
      SessionFixture.piAssistant("Answer two", id: "a2", parent: "u2"),
    ]
    var parent = "a2"
    for target in removed.split(separator: "+").map(String.init) {
      records.append(
        SessionFixture.piEdit(target, content: nil, id: "delete-" + target, parent: parent))
      parent = "delete-" + target
    }
    for record in records { parser.feed(try JSONSerialization.data(withJSONObject: record)) }
    var expected = [
      SessionTurn(
        index: 1, prompt: removed == "u1" ? nil : "Question one", reply: "Answer one",
        complete: true)
    ]
    if removed != "u2+a2" {
      expected.append(
        SessionTurn(
          index: 2, prompt: removed == "u2" ? nil : "Question two", reply: "Answer two",
          complete: true))
    }
    #expect(parser.turns == expected)
    #expect(parser.turns.map(\.identity) == (removed == "u2+a2" ? ["a1"] : ["a1", "a2"]))
  }

  @Test func settledIdentitiesIncludeAbandonedRepliesOnlyWhenCompleteAndVisible() throws {
    var parser = PiSessionParser()
    let records = [
      SessionFixture.piMessage("user", "Question", id: "u", parent: nil),
      SessionFixture.piAssistant("Old branch", id: "a", parent: "u"),
      SessionFixture.piAssistant("Partial", id: "partial", parent: "a", stop: "toolUse"),
      SessionFixture.piAssistant("\u{1B}[0m ", id: "empty", parent: "partial"),
      SessionFixture.piAssistant("Current branch", id: "b", parent: "u"),
      SessionFixture.piEdit("b", content: nil, id: "edit", parent: "b"),
      // An empty stop reply on an abandoned branch that an edit there made visible.
      SessionFixture.piAssistant("", id: "blank", parent: "u"),
      SessionFixture.piEdit("blank", content: "Edited answer", id: "fill", parent: "blank"),
      SessionFixture.piMessage("user", "Back on b", id: "u2", parent: "edit"),
    ]
    for record in records { parser.feed(try JSONSerialization.data(withJSONObject: record)) }
    #expect(parser.turns.allSatisfy { !$0.complete })
    #expect(parser.settledIdentities == ["a", "b", "blank"])
  }

  @Test func emptyAgentDirectoryUsesDefault() throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    let file = try fixture.pi([])
    var environment = fixture.access
    environment.variables["PI_CODING_AGENT_DIR"] = ""
    environment.variables["PI_CODING_AGENT_SESSION_DIR"] = ""
    #expect(
      try PiSessionSource(access: environment).sessions(cwd: fixture.cwd).map(\.path) == [
        file.path
      ])
  }

  @Test(arguments: [false, true])
  func explicitSessionDirectoryIsFlatAndTakesPrecedence(_ tilde: Bool) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    let directory = fixture.home.appendingPathComponent("flat-sessions")
    let file = try fixture.pi([], flatDirectory: directory)
    try fixture.pi([], id: "other-cwd", cwd: "/other", flatDirectory: directory)
    try fixture.pi([], id: "nested", flatDirectory: directory.appendingPathComponent("nested"))
    try fixture.pi([], id: "default-layout")
    var environment = fixture.access
    environment.variables["PI_CODING_AGENT_DIR"] =
      fixture.home.appendingPathComponent("unused").path
    environment.variables["PI_CODING_AGENT_SESSION_DIR"] =
      tilde ? "~/flat-sessions" : directory.path
    #expect(
      try PiSessionSource(access: environment).sessions(cwd: fixture.cwd).map(\.path) == [
        file.path
      ])
  }

  @Test(arguments: ["null", "\"1\"", "0", "-1", "\"2\"", "2.5", "true", "{}", "\"future\""])
  func versionInterpretationIsShared(_ json: String) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    let linear = ["null", "\"1\"", "0", "-1"].contains(json)
    let records = [
      SessionFixture.piMessage("user", "Question", id: "u", parent: nil),
      SessionFixture.piAssistant("Answer", id: "a", parent: "u"),
    ].map { linear ? $0.filter { $0.key != "id" && $0.key != "parentId" } : $0 }
    try fixture.pi(records, version: value)
    let source = PiSessionSource(access: fixture.access)
    let session = try #require(source.sessions(cwd: fixture.cwd).first)
    let expected: String
    switch json {
    case "null", "\"1\"": expected = "1"
    case "0", "-1": expected = json
    case "\"2\"": expected = "2"
    default: expected = "unknown"
    }
    #expect(session.version == expected)
    let turns = try source.turns(in: session)
    #expect(turns.map(\.reply) == ["Answer"])
    #expect(turns.map(\.identity) == [linear ? "line-3" : "a"])
  }

  @Test(arguments: ["cycle", "missing"])
  func brokenParentChainsUseOnlyReachableEntries(_ kind: String) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    try fixture.pi([
      SessionFixture.piMessage("user", "Unreachable question", id: "other-u", parent: nil),
      SessionFixture.piAssistant("Unreachable reply", id: "other-a", parent: "other-u"),
      SessionFixture.piMessage(
        "user", "Reachable question", id: "u", parent: kind == "cycle" ? "a" : "missing"),
      SessionFixture.piAssistant("Reachable reply", id: "a", parent: "u"),
    ])
    let source = PiSessionSource(access: fixture.access)
    let session = try #require(source.sessions(cwd: fixture.cwd).first)
    #expect(
      try source.turns(in: session) == [
        SessionTurn(
          index: 1, prompt: "Reachable question", reply: "Reachable reply", complete: true)
      ])
  }
}
