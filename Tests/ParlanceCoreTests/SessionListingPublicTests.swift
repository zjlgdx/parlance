import Foundation
import ParlanceCore
import Testing

struct SessionListingPublicTests {
  @Test func constructsAnInjectedListingThroughThePublicAPI() {
    let ref = SessionRef(
      id: "synthetic", started: nil, modified: Date(timeIntervalSince1970: 0),
      path: "/fictional/session.jsonl", version: "unknown", cwd: "/fictional")
    let listing = SessionListing(sessions: [(kind: .claude, ref: ref)], unrecognized: [.pi])
    #expect(listing.sessions.map(\.kind) == [.claude])
    #expect(listing.sessions.map(\.ref) == [ref])
    #expect(listing.unrecognized == [.pi])
  }
}
