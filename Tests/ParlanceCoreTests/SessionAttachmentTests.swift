import Foundation
import Testing

@testable import ParlanceCore

struct SessionAttachmentTests {
  @Test func longConversationSendsOnlyMatchingLinesWithDefinitionsFirst() throws {
    let turns = [
      SessionTurn(
        index: 1, prompt: "How is the plan going?",
        reply: "We changed DRI today.", complete: true),
      SessionTurn(
        index: 2, prompt: "Define the abbreviation.",
        reply: "DRI: directly responsible individual.", complete: true),
      SessionTurn(
        index: 3, prompt: "More background.",
        reply: String(repeating: "Unrelated fictional background.\n", count: 600), complete: true),
    ]
    let attachment = SessionTranscript.attachment(turns)
    #expect(attachment.count > 12_000)
    let subject = PreparedSubject(subject: ExplainSubject(input: "DRI", inputRedaction: .redact))
      .attaching(ExplainAttachment(name: "Claude Code session", text: attachment))
    let expected = [
      "Assistant: DRI: directly responsible individual.",
      "Assistant: We changed DRI today.",
    ]
    #expect(subject.attachment == .snippets(name: "Claude Code session", lines: expected))
    let request = ExplainPrompt.quick(subject: subject, settings: ExplainSettings())
    let sent = try #require(request.messages.last?.content)
    #expect(
      sent.contains(
        "Attached Claude Code session (lines that mention the input):\n"
          + expected.joined(separator: "\n---\n")))
    #expect(!sent.contains("Unrelated fictional background"))
    #expect(!sent.contains("How is the plan going?"))
    #expect(!sent.contains("Define the abbreviation."))
  }
}
