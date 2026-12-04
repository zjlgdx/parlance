import Foundation

/// Models writing Chinese or Japanese sometimes put the ASCII comma where the language writes its
/// own (#440: 「订单行,因为」 beside full-width 「。」). The explain runner rewrites those commas;
/// other punctuation (colons, parentheses) is left as the model wrote it.
public struct CJKPunctuation: Sendable {
  let comma: Character
  let usesKana: Bool
  private let letters: NSRegularExpression

  /// nil when `language` writes the ASCII comma (everything but Chinese and Japanese).
  init?(language: String) {
    // Korean written in Han (`ko-Hani`) keeps the ASCII comma: only Chinese and Japanese switch.
    guard
      ["zh", "ja"].contains(Locale.Language(identifier: language).languageCode?.identifier ?? ""),
      let codes = LanguageScripts.codes(for: language)
    else { return nil }
    usesKana = codes.contains("Hira")
    if usesKana {
      comma = "、"
    } else if codes == ["Hani"] {
      comma = "，"
    } else {
      return nil
    }
    guard let letters = try? NSRegularExpression(pattern: LanguageScripts.letters(codes)) else {
      return nil
    }
    self.letters = letters
  }

  /// Whether `language` is Chinese or Japanese and `text` has a letter of its scripts: the text
  /// is set with that language's full-width separators (#441).
  public static func isProse(_ text: String, in language: String) -> Bool {
    guard let punctuation = CJKPunctuation(language: language) else { return false }
    return punctuation.letters.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
      != nil
  }

  static func normalizingCommas(_ text: String, language: String) -> String {
    CJKPunctuation(language: language)?.normalizingCommas(text) ?? text
  }

  /// The model picks the translation's direction itself, so a field that may be in either
  /// language of the pair takes Japanese punctuation when it has kana and Chinese otherwise.
  static func choose(_ candidates: [CJKPunctuation], for text: String) -> CJKPunctuation? {
    guard candidates.count > 1, Set(candidates.map(\.usesKana)).count > 1 else {
      return candidates.first
    }
    // Kana in a quoted identifier (`かな`) does not make Chinese prose Japanese.
    let kana = prose(text).unicodeScalars.contains {
      $0.properties.isAlphabetic && (0x3040...0x30FF).contains($0.value)
    }
    return candidates.first { $0.usesKana == kana }
  }

  /// `text` without its backtick code spans and fences (a run closes on a run of the same length).
  static func prose(_ text: String) -> String {
    var result = ""
    var fence = 0
    var rest = Substring(text)
    while let character = rest.first {
      guard character == "`" else {
        if fence == 0 { result.append(character) }
        rest = rest.dropFirst()
        continue
      }
      let run = rest.prefix { $0 == "`" }.count
      if fence == 0 {
        fence = run
      } else if fence == run {
        fence = 0
      }
      rest = rest.dropFirst(run)
    }
    return result
  }

  /// Replaces an ASCII comma, and the spaces after it, when the character before it or the first
  /// non-space character after it is a letter of the language's scripts. Commas between Latin
  /// letters or digits (`1,000`, `a,b`) and commas inside backtick code spans or fences (a run of
  /// backticks closes only on a run of the same length) are unchanged.
  func normalizingCommas(_ text: String) -> String {
    guard text.contains(",") else { return text }
    let isLetter = { (character: Character) in
      let string = String(character)
      return letters.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
    }
    let characters = Array(text)
    var result = ""
    var fence = 0
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "`" {
        var end = index
        while end < characters.count, characters[end] == "`" { end += 1 }
        if fence == 0 {
          fence = end - index
        } else if fence == end - index {
          fence = 0
        }
        result.append(contentsOf: characters[index..<end])
        index = end
        continue
      }
      guard character == ",", fence == 0 else {
        result.append(character)
        index += 1
        continue
      }
      var next = index + 1
      while next < characters.count, characters[next] == " " { next += 1 }
      let before = index > 0 && isLetter(characters[index - 1])
      let after = next < characters.count && isLetter(characters[next])
      if before || after {
        result.append(comma)
        index = next
      } else {
        result.append(character)
        index += 1
      }
    }
    return result
  }
}
