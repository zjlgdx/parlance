import Foundation

#if canImport(os)
  import os
#endif

/// Holds the matching prefix of a session translation until it can be distinguished from a copy.
struct TranslationCopyCheck: Sendable {
  private enum State {
    case holding(SectionsSnapshot?)
    case diverged
    case closed
    case copied
  }
  private enum Delivery { case hold, cancel, forward }
  private let state = OSAllocatedUnfairLock(initialState: State.holding(nil))
  private let input: String
  let cancellation = LLMCancellation()

  /// Armed only when the request carries a `<conversation>` block (see `ExplainPrompt.user`).
  init?(_ subject: PreparedSubject, schema: SectionSchema, settings: ExplainSettings) {
    guard schema == .explainQuick, subject.conversation, case .tail = subject.context,
      subject.source?.scope != ContextScope.none,
      !LanguageCatalog.sameWrittenLanguage(settings.nativeLanguage, settings.targetLanguage),
      Self.hasThreeWords(subject.input)
    else { return nil }
    input = Self.fold(subject.input)
  }

  private static let unspacedLetters = try! NSRegularExpression(
    pattern: LanguageScripts.letters(["Hani", "Hira", "Kana"]))

  /// Code, redaction placeholders, and whitespace-separated runs that hold a `/` or `\` (URLs,
  /// paths) or start with `-` (flags) are not prose, whatever script they use. In the rest, Han and
  /// kana count one word per character, so an unspaced sentence with a number still counts; other
  /// letters count per run between punctuation, and a run with a digit is not a word.
  private static func hasThreeWords(_ input: String) -> Bool {
    let prose = CJKPunctuation.prose(input).replacingOccurrences(
      of: Redactor.placeholder, with: " ")
    var words = 0
    for token in prose.split(whereSeparator: \.isWhitespace) {
      let bare = token.drop { "([{\"'“‘«".contains($0) }
      guard !bare.hasPrefix("-"), !token.contains("/"), !token.contains("\\") else { continue }
      let text = String(token)
      let range = NSRange(text.startIndex..., in: text)
      words += unspacedLetters.numberOfMatches(in: text, range: range)
      let rest = unspacedLetters.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
      for run in rest.split(whereSeparator: { !($0.isLetter || $0.isNumber || "'’-".contains($0)) })
      {
        let word = run.trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
        if !word.isEmpty, !word.contains(where: \.isNumber) { words += 1 }
      }
      if words >= 3 { return true }
    }
    return false
  }

  static func fold(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// The model escapes `&`, `<` and `>` as XML entities, unless the input already holds entity text.
  static func isCopy(_ text: String, ofFolded input: String) -> Bool {
    Self.fold(text) == input || Self.fold(CommandPart.decodingXMLEntities(text)) == input
  }

  /// A chunk may end in the middle of an entity, before its decoded character is available.
  private func canMatch(_ text: String) -> Bool {
    if input.hasPrefix(Self.fold(text))
      || input.hasPrefix(Self.fold(CommandPart.decodingXMLEntities(text)))
    {
      return true
    }
    guard let amp = text.lastIndex(of: "&") else { return false }
    let suffix = text[amp...]
    return CommandPart.xmlEntities.contains { entity, character in
      entity.hasPrefix(suffix)
        && input.hasPrefix(
          Self.fold(
            CommandPart.decodingXMLEntities(String(text[..<amp])) + character))
    }
  }

  func receive(_ snapshot: SectionsSnapshot, forward: (SectionsSnapshot) -> Void) {
    let delivery = state.withLock { state -> Delivery in
      switch state {
      case .copied: return .hold
      case .closed: return .forward
      case .holding, .diverged: break
      }
      let translation = snapshot.sections.first { $0.name == "translation" }
      let text = translation?.text ?? ""
      if translation?.isClosed == true {
        if Self.isCopy(text, ofFolded: input) {
          state = .copied
          return .cancel
        }
        state = .closed
      } else if case .holding = state {
        if canMatch(text) {
          state = .holding(snapshot)
          return .hold
        }
        state = .diverged
      }
      // Snapshots are cumulative: the current one supersedes any held one.
      return .forward
    }
    switch delivery {
    case .hold: break
    case .cancel: cancellation.cancel()
    case .forward: forward(snapshot)
    }
  }

  var copied: Bool {
    state.withLock { if case .copied = $0 { true } else { false } }
  }

  var held: SectionsSnapshot? {
    state.withLock { if case .holding(let snapshot) = $0 { snapshot } else { nil } }
  }
}
