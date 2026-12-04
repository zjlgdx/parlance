import Foundation

/// The one place that says which writing systems a language uses. Scripts are ICU script codes;
/// letters are matched with ICU's `\p{scx=…}`, so every script Foundation infers for a language
/// tag is covered without a block table.
public enum LanguageScripts {
  /// The scripts of a BCP 47 tag, written or inferred by Foundation; nil when it names none or
  /// ICU does not know the script.
  public static func codes(for language: String) -> Set<String>? {
    codes(script: Locale.Language(identifier: language).script?.identifier)
  }

  static func codes(script: String?) -> Set<String>? {
    guard let script else { return nil }
    let codes: Set<String> =
      switch script {
      case "Hans", "Hant", "Hani": ["Hani"]
      case "Jpan": ["Hani", "Hira", "Kana"]
      case "Kore": ["Hang", "Hani"]
      // Foundation infers Nastaliq for Urdu; ICU has no characters under that code.
      case "Aran": ["Arab"]
      default: [script]
      }
    return (try? NSRegularExpression(pattern: letters(codes))) == nil ? nil : codes
  }

  /// An ICU set of the letters written in any of `codes`. Script extensions keep marks shared by
  /// a few scripts, such as the kana prolonged sound mark, with the scripts that use them. The
  /// ideographic zero 〇 is a letter-number to ICU but is written as a Han character (二〇二四).
  static func letters(_ codes: Set<String>) -> String {
    "[[" + codes.sorted().map { "\\p{scx=\($0)}" }.joined() + "]&&[\\p{L}\\x{3007}]]"
  }

  /// Han, kana and hangul. A character stands for about as much as three alphabetic letters, and
  /// running text in a language written with them is not written in other letters instead, the
  /// way Serbian or romanised Hindi are.
  static let cjk: Set<String> = ["Hani", "Hira", "Kana", "Hang"]

  public static func containsLetter(_ text: String, in codes: Set<String>) -> Bool {
    !codes.isEmpty && text.range(of: letters(codes), options: .regularExpression) != nil
  }

  /// Whether the prose of `text` is written mainly in scripts that neither `language` nor `other`
  /// uses, such as Japanese (kana) for a reader of Chinese and English: it then has more such
  /// letters than letters of `language`, counted as in `isWritten`. Common and inherited
  /// characters (digits, punctuation, marks) belong to no script, and Latin letters are never
  /// counted as outside: identifiers, URLs and [REDACTED] are written in them whatever the
  /// language of the text around them. Quoted spans (「…」, 『…』, “…”, "…") are left out too: native
  /// text may quote a label in another language (`打开「アプリケーション」`).
  public static func isWrittenOutside(_ text: String, _ language: String, _ other: String) -> Bool {
    guard let own = codes(for: language), let others = codes(for: other) else { return false }
    let excluded = own.union(others).union(["Latn", "Zyyy", "Zinh"]).sorted()
      .map { "\\p{scx=\($0)}" }.joined()
    let outside = "[\\p{L}--[" + excluded + "]]"
    let dense = "[" + cjk.sorted().map { "\\p{scx=\($0)}" }.joined() + "]"
    guard let ownLetters = try? NSRegularExpression(pattern: letters(own)),
      let outsideLetters = try? NSRegularExpression(pattern: outside),
      let denseOutside = try? NSRegularExpression(pattern: "[" + outside + "&&" + dense + "]")
    else { return false }
    let prose = unquotedProse(text)
    let range = NSRange(prose.startIndex..., in: prose)
    let outsideCount =
      outsideLetters.numberOfMatches(in: prose, range: range)
      + 2 * denseOutside.numberOfMatches(in: prose, range: range)
    let ownCount =
      ownLetters.numberOfMatches(in: prose, range: range) * (own.isDisjoint(with: cjk) ? 1 : 3)
    return outsideCount > ownCount
  }

  /// Whether the prose of `text` (outside code spans) is written in `language` rather than in
  /// `other`, judged by which scripts its letters belong to. False when the two languages share
  /// a script: their letters then say nothing about the language. A Han, kana or hangul
  /// character stands for about as much as three alphabetic letters.
  public static func isWritten(_ text: String, in language: String, ratherThan other: String)
    -> Bool
  {
    guard let own = codes(for: language), let others = codes(for: other),
      own.isDisjoint(with: others),
      let ownLetters = try? NSRegularExpression(pattern: letters(own)),
      let otherLetters = try? NSRegularExpression(pattern: letters(others))
    else { return false }
    let prose = CJKPunctuation.prose(text)
    let range = NSRange(prose.startIndex..., in: prose)
    let dense = !own.isDisjoint(with: cjk)
    let ownCount = ownLetters.numberOfMatches(in: prose, range: range) * (dense ? 3 : 1)
    return ownCount > 0 && ownCount >= otherLetters.numberOfMatches(in: prose, range: range)
  }

  /// Whether `text` is in `language` itself, not in a third language that shares its letters:
  /// `isWritten`, and the unquoted prose has no letter outside the scripts of the two languages
  /// (Latin and common characters aside, as in `isWrittenOutside`), so a Japanese reply is not
  /// Chinese however few kana it has. A language written in Han and another script (Japanese,
  /// Korean) must also show a letter of that other script, so a Chinese reply is not Japanese.
  public static func isWrittenOnly(_ text: String, in language: String, ratherThan other: String)
    -> Bool
  {
    guard isWritten(text, in: language, ratherThan: other), let own = codes(for: language),
      let others = codes(for: other)
    else { return false }
    let excluded = own.union(others).union(["Latn", "Zyyy", "Zinh"]).sorted()
      .map { "\\p{scx=\($0)}" }.joined()
    let prose = unquotedProse(text)
    guard prose.range(of: "[\\p{L}--[" + excluded + "]]", options: .regularExpression) == nil
    else { return false }
    let distinct = own.subtracting(["Hani"])
    return !own.contains("Hani") || distinct.isEmpty || containsLetter(prose, in: distinct)
  }

  /// Prose without quoted spans (「…」, 『…』, “…”, "…"): native text may quote a label in another
  /// language (`打开「アプリケーション」`).
  private static func unquotedProse(_ text: String) -> String {
    CJKPunctuation.prose(text).replacingOccurrences(
      of: "「[^」]*」|『[^』]*』|“[^”]*”|\"[^\"]*\"", with: " ", options: .regularExpression)
  }
}
