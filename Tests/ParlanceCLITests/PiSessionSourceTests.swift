import Foundation
import Testing

@testable import ParlanceCLI
@testable import ParlanceCore

struct PiSessionSelectionTests {
  @Test(arguments: ["default", "absolute", "tilde"])
  func discoveryChecksHeaderCwdAndAgentDirectory(_ location: String) throws {
    let fixture = try SessionFixture()
    defer { fixture.remove() }
    var environment = fixture.environment
    let root = location == "default" ? nil : fixture.home.appendingPathComponent("custom-pi")
    if location != "default" {
      environment.variables["PI_CODING_AGENT_DIR"] =
        location == "tilde" ? "~/custom-pi" : root!.path
    }
    let file = try fixture.pi([], root: root)
    try fixture.pi([], id: "collision", cwd: "/fictional-project", root: root)
    let modified = Date(timeIntervalSince1970: 1234)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    let sessions = try PiSessionSource(access: environment.sessionFileAccess).sessions(
      cwd: fixture.cwd)
    #expect(sessions.count == 1)
    let session = try #require(sessions.first)
    #expect(session.id == "cccccccc-3333")
    #expect(session.path == file.path)
    #expect(session.started == SessionLines.date("2026-11-05T14:02:00Z"))
    #expect(session.modified == modified)
    #expect(session.version == "3")
    #expect(try SessionInput.select("pi:cccc", environment: environment).session == session)
    #expect(try SessionInput.select("pi:cccccccc-3333", environment: environment).name == "pi")
  }

}
