import Foundation
import Testing

@testable import ParlanceCore

// Split so the source holds no contiguous PEM marker for the secret scanner; the text is fictional.
private let pemBegin = "-----BEGIN " + "PRIVATE KEY-----"

/// `PreparedSubject.correcting(_:)` (#401): screenshot explain's corrected text replaces only the
/// input.
struct ExplainCorrectionTests {
  private func prepared(
    _ input: String, context: ExplainContext? = nil,
    inputRedaction: ExplainSubject.InputRedaction = .keep
  ) -> PreparedSubject {
    PreparedSubject(
      subject: ExplainSubject(
        input: input, context: context, inputRedaction: inputRedaction,
        source: ExplainSource(app: "Fictional Reader", title: "Notes", scope: .visibleWindow)))
  }

  @Test func correctionReplacesTheInputAndKeepsContextSnippetsSourceAndAttachment() {
    let subject = prepared(
      "rollout gaet",
      context: .around(
        before: "rollout gaet: a fictional check\n"
          + String(repeating: "filler line\n", count: 200),
        after: "after text")
    )
    .attaching(ExplainAttachment(name: "notes.md", text: "fictional attachment"))
    #expect(!subject.elsewhere.isEmpty)
    let corrected = subject.correcting("rollout gate")
    #expect(corrected.input == "rollout gate")
    #expect(corrected.context == subject.context)
    #expect(corrected.elsewhere == subject.elsewhere)
    #expect(corrected.source == subject.source)
    #expect(corrected.attachment == subject.attachment)
    #expect(corrected.attachment != nil)
  }

  @Test func correctionKeepsBackgroundAndAttachmentPEMButNotTheOldInputs() {
    let pem = pemBegin + "\nFAKE-TEST-ONLY"
    let background = prepared("document", context: .tail(pem)).correcting("document fixed")
    #expect(background.pemRedacted)
    let attachment = prepared("document")
      .attaching(ExplainAttachment(name: "notes", text: pem))
      .correcting("document fixed")
    #expect(attachment.pemRedacted)
    // The old input's PEM is gone with it; the corrected input is sent as given.
    let input = prepared(pem, inputRedaction: .redact)
    #expect(input.pemRedacted)
    #expect(!input.correcting("plain words").pemRedacted)
    // Document mode still redacts a corrected input and keeps the background's state.
    #expect(background.forDocument().pemRedacted)
    #expect(prepared("document").correcting(pem).forDocument().pemRedacted)
  }

  @Test func correctionMatchesTheGlossaryAgainOnTheNextRun() throws {
    let directory = glossaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = GlossaryStore(directory: directory)
    try store.add(glossaryEntry("gate", "闸门"))
    let settings = ExplainSettings()
    let first = prepared("rollout gaet").withGlossary(store, settings: settings)
    #expect(first.glossary.isEmpty)
    let corrected = first.correcting("rollout gate").withGlossary(store, settings: settings)
    #expect(corrected.glossary.map(\.target) == ["gate"])
  }
}
