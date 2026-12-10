import Foundation
import Testing

@testable import ParlanceCLI

@Suite(.timeLimit(.minutes(1)))
struct PiSessionWatchRevisionTests {
  @Test(arguments: [false, true])
  func queuedIdentitySurvivesRenumbering(_ backlog: Bool) async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      agent: "pi",
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response, SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1) + fixture.records(2))
    let task = Task { await fixture.run() }
    defer {
      delay.released.advance()
      fixture.stop(task)
    }
    try await delay.entered.wait()
    try fixture.append(fixture.records(3) + (backlog ? fixture.records(4) : []))
    try await fixture.tick()
    try fixture.append([
      SessionFixture.piEdit("u1", content: nil, id: "delete-u1", parent: backlog ? "a4" : "a3"),
      SessionFixture.piEdit("a1", content: nil, id: "delete-a1", parent: "delete-u1"),
    ])
    try await fixture.tick()
    delay.released.advance()
    try await fixture.handledCompletions.wait()
    #expect(fixture.scheduledRequests.count == 2)
    if fixture.scheduledRequests.count == 2 { try await fixture.handledCompletions.wait(2) }
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    let last = fixture.provider.recordedRequests.last?.messages.last?.content
    #expect(last?.contains("Reply to digest:\nprivate-reply-\(backlog ? 4 : 3)") == true)
    let header = fixture.output.split(separator: "\n").last { $0.hasPrefix("── pi ·") }
    let time = SessionInput.time(Date(timeIntervalSince1970: 1_793_887_320))
    #expect(header?.hasPrefix("── pi · \(time) ──") == true)
    if backlog {
      #expect(fixture.error.contains("pl: skipped 1 earlier replies;"))
    } else {
      #expect(!fixture.error.contains("skipped "))
    }
  }

  @Test func removedQueuedIdentityDoesNotResendReplyAtItsOldPosition() async throws {
    let delay = WatchDelay()
    let fixture = try SessionWatchFixture(
      agent: "pi",
      scripts: [
        [.delay(.seconds(1))] + SessionWatchFixture.response, SessionWatchFixture.response,
      ], clock: delay)
    try fixture.append(fixture.records(1) + fixture.records(2, reply: "") + fixture.records(3))
    let task = Task { await fixture.run() }
    defer {
      delay.released.advance()
      fixture.stop(task)
    }
    try await delay.entered.wait()
    try fixture.append([
      SessionFixture.piEdit("a2", content: "Queued reply", id: "complete", parent: "a3")
    ])
    try await fixture.tick()
    try fixture.append([
      SessionFixture.piEdit("u2", content: nil, id: "delete-u2", parent: "complete"),
      SessionFixture.piEdit("a2", content: nil, id: "delete-a2", parent: "delete-u2"),
    ])
    try await fixture.tick()
    delay.released.advance()
    try await fixture.handledCompletions.wait()
    #expect(fixture.scheduledRequests.count == 1)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(fixture.provider.recordedRequests.count == 1)
  }

  @Test func startupBaselineIncludesInactiveBranches() async throws {
    let fixture = try SessionWatchFixture(agent: "pi")
    try fixture.append([
      SessionFixture.piMessage("user", "Old A question", id: "ua", parent: nil),
      SessionFixture.piAssistant("Old A reply", id: "aa", parent: "ua"),
      SessionFixture.piMessage("user", "Old B question", id: "ub", parent: nil),
      SessionFixture.piAssistant("Old B reply", id: "ab", parent: "ub"),
    ])
    let task = Task { await fixture.run() }
    defer { fixture.stop(task) }
    try await fixture.requestsFinished.wait()
    try await fixture.handledCompletions.wait()
    try fixture.append([SessionFixture.piMessage("user", "New question", id: "new-u", parent: "aa")]
    )
    try await fixture.tick()
    #expect(fixture.scheduledRequests.count == 1)
    try fixture.append([SessionFixture.piAssistant("New answer", id: "new-a", parent: "new-u")])
    try await fixture.tick()
    // Wait for every scheduled request so a regression cannot hide behind task scheduling.
    try await fixture.requestsFinished.wait(fixture.scheduledRequests.count)
    fixture.signal()
    #expect(await fixture.result(task) == 130)
    #expect(
      fixture.provider.recordedRequests.map {
        $0.messages.last?.content.components(separatedBy: "\n\n").last
      } == ["Reply to digest:\nOld B reply", "Reply to digest:\nNew answer"])
  }
}
