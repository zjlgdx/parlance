import Foundation

public struct ExplainDigest: Sendable, Equatable {
  public let subject: PreparedSubject
  public let snapshot: SectionsSnapshot
  public let eligibility: Eligibility
  public let sections: ExplainDigestSections?

  init(subject: PreparedSubject, attempt: RunnerAttempt) {
    self.subject = subject
    snapshot = attempt.snapshot
    guard attempt.eligibility == .eligible else {
      eligibility = attempt.eligibility
      sections = nil
      return
    }
    sections = ExplainDigestSections(snapshot: snapshot, input: subject.input)
    eligibility = .eligible
  }
}

public struct ExplainDigestSections: Sendable, Equatable {
  public let gist: String
  public let asks: [String]
  public let terms: [ExplainSections.Term]

  /// Public so a streaming renderer can decode a snapshot that is still arriving.
  public init(snapshot: SectionsSnapshot, input: String) {
    let decoder = ExplainFieldDecoder(input: input)
    let gist = decoder.prose(snapshot.sections.first { $0.name == "gist" }?.text ?? "")
    // The prompt asks for at most three of each; extra ones are dropped, not treated as malformed.
    let asks =
      (snapshot.sections.first { $0.name == "asks" }?.children.map { decoder.prose($0.text) } ?? [])
      .prefix(3)
    let terms = decoder.terms(snapshot).prefix(3)
    self.gist = Self.singleLine(gist)
    self.asks = asks.map(Self.singleLine)
    self.terms = terms.map {
      ExplainSections.Term(
        word: Self.singleLine($0.word), ipa: nil,
        meaning: Self.singleLine($0.meaning), here: Self.singleLine($0.here))
    }
  }

  private static func singleLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(
      separator: " ")
  }
}
