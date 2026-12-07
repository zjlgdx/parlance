import Foundation

/// Models writing Chinese or Japanese sometimes use ASCII punctuation where the language writes its
/// own (#440: 「订单行,因为」 beside full-width 「。」; #482: `把"间隔翻倍"写得`, `沙箱:一种`).
/// The runners rewrite the marks that belong to a Chinese or Japanese sentence, following
/// GB/T 15834-2011, the Taiwan MOE 《重訂標點符號手冊》 and W3C jlreq:
///
/// - `,` `:` `;` take the full-width form (Japanese writes the comma as 「、」) when the last
///   non-space character before the mark, or the first one after it, is a letter of the
///   language's scripts, or the one before it is a full-width closing mark; `?` `!` only by the
///   character before them. Closing Markdown emphasis (`**词**:`) is looked through.
/// - A pair of `(` `)` on one line takes （） when it holds such a letter or follows one or a
///   full-width mark (`retry(3)` and the English phrase in `so (that) 表示` stay).
/// - A pair of `"` (or `&quot;`) on one line takes “” in Simplified Chinese and 「」 in Traditional
///   Chinese and Japanese when it holds such a letter or stands beside one. A straight quote that
///   completes a curly one (`“间隔翻倍"`) takes the curly form, and a pair inside an open 「 or “
///   takes 『』 or ‘’; a line's last unpaired `"` and an inch mark (`27"`) stay.
/// - No space is kept between a rewritten mark and the letter, digit, emphasis, code span or
///   full-width mark outside it (clreq §6.3.3); a list marker's space and indentation stay.
///
/// Marks between Latin letters or digits (`1,000`, `16:25`, an English sentence), backtick code
/// spans and fences (a run of backticks closes only on a run of the same length), URLs, Markdown
/// link targets and image marks, and XML entities are unchanged. Known limits: code written
/// without backticks whose arguments hold Chinese (`print("你好")`) is treated as prose, an
/// English closing quote (`“yes”, but`) counts as a full-width closing mark, straight quotes
/// nested in straight quotes (`"Click "Save" now"`) pair in order, and a translation between
/// Simplified and Traditional Chinese takes the native language's quotes.
public struct CJKPunctuation: Sendable {
  let comma: Character
  let quotes: (open: Character, close: Character)
  let usesKana: Bool
  /// Whether `&quot;` is an escaped quote mark to set. False when the input itself holds entity
  /// text: the document and digest decoder then shows entities as written, since the model may
  /// be quoting them (`ExplainFieldDecoder`).
  var setsQuoteEntities = true
  private let letters: NSRegularExpression

  /// nil when `language` writes ASCII punctuation (everything but Chinese and Japanese).
  init?(language: String) {
    // Korean written in Han (`ko-Hani`) keeps ASCII punctuation: only Chinese and Japanese switch.
    let tag = Locale.Language(identifier: language)
    guard
      ["zh", "ja"].contains(tag.languageCode?.identifier ?? ""),
      let codes = LanguageScripts.codes(for: language)
    else { return nil }
    usesKana = codes.contains("Hira")
    if usesKana {
      comma = "、"
      quotes = ("「", "」")
    } else if codes == ["Hani"] {
      comma = "，"
      // `zh-TW` and `zh-HK` name no script; their likely script is Traditional.
      let script = Locale.Language(identifier: tag.maximalIdentifier).script
      quotes = script == .hanTraditional ? ("「", "」") : ("“", "”")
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

  static func normalizing(_ text: String, language: String) -> String {
    CJKPunctuation(language: language)?.normalizing(text) ?? text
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
    let characters = Array(text)
    let code = codeMask(characters)
    return String(characters.indices.filter { !code[$0] }.map { characters[$0] })
  }

  /// Whether each character is a backtick or inside a backtick code span or fence. An unfinished
  /// span while streaming protects everything after it.
  private static func codeMask(_ characters: [Character]) -> [Bool] {
    var mask = Array(repeating: false, count: characters.count)
    var fence = 0
    var index = 0
    while index < characters.count {
      guard characters[index] == "`" else {
        mask[index] = fence > 0
        index += 1
        continue
      }
      var end = index
      while end < characters.count, characters[end] == "`" { end += 1 }
      if fence == 0 {
        fence = end - index
      } else if fence == end - index {
        fence = 0
      }
      for backtick in index..<end { mask[backtick] = true }
      index = end
    }
    return mask
  }

  private func fullWidth(_ mark: Character) -> Character {
    switch mark {
    case ",": comma
    case ":": "："
    case ";": "；"
    case "?": "？"
    default: "！"
    }
  }

  /// The five XML entities models write in document and digest fields (#303), decoded after this
  /// runs (`ExplainFieldDecoder`).
  private static let entities = CommandPart.xmlEntities.map { Array($0.0) }

  /// Characters no rule may change: code spans and fences, URLs (`scheme://` up to a space or a
  /// full-width mark), Markdown link targets (`](…)`) and image marks (`![`), and every XML entity
  /// but the `&` that starts `&quot;` when it is set as a quote mark (`quoteEntities`).
  private static func opaque(_ characters: [Character], quoteEntities setsQuotes: Bool) -> (
    mask: [Bool], quoteEntities: Set<Int>
  ) {
    var mask = codeMask(characters)
    var quoteEntities = Set<Int>()
    func matches(_ pattern: [Character], at index: Int) -> Bool {
      index + pattern.count <= characters.count
        && Array(characters[index..<(index + pattern.count)]) == pattern
    }
    let urlEnd = Set("，。；：！？、）」』”》 \t\n<>\"'`")
    var index = 0
    while index < characters.count {
      defer { index += 1 }
      guard !mask[index] else { continue }
      if matches(Array("://"), at: index) {
        var start = index
        while start > 0, characters[start - 1].isASCII,
          characters[start - 1].isLetter || characters[start - 1].isNumber
            || "+.-".contains(characters[start - 1])
        {
          start -= 1
        }
        // `(见 https://example.com/a)`: a `)` the URL did not open ends it.
        var end = index + 3
        var depth = 0
        while end < characters.count, !urlEnd.contains(characters[end]) {
          if characters[end] == "(" { depth += 1 }
          if characters[end] == ")" {
            if depth == 0 { break }
            depth -= 1
          }
          end += 1
        }
        for url in start..<end { mask[url] = true }
        index = end - 1
      } else if characters[index] == "]", index + 1 < characters.count, characters[index + 1] == "("
      {
        var depth = 0
        var end = index + 1
        while end < characters.count, !characters[end].isNewline {
          if characters[end] == "(" { depth += 1 }
          if characters[end] == ")" { depth -= 1 }
          if depth == 0 { break }
          end += 1
        }
        guard end < characters.count, characters[end] == ")" else { continue }
        for target in (index + 1)...end { mask[target] = true }
        index = end
      } else if characters[index] == "!", index + 1 < characters.count, characters[index + 1] == "["
      {
        mask[index] = true
      } else if characters[index] == "&",
        let entity = entities.first(where: { matches($0, at: index) })
      {
        let isQuote = setsQuotes && entity == Array("&quot;")
        if isQuote { quoteEntities.insert(index) }
        var end = index + entity.count
        // `&amp;amp;` is the escaped text `&amp;`: the name after `&amp;` is part of it.
        while characters[index..<end].suffix(5).elementsEqual("&amp;"),
          let name = entities.first(where: { matches(Array($0.dropFirst()), at: end) })
        {
          end += name.count - 1
        }
        for part in index..<end where !(isQuote && part == index) { mask[part] = true }
        index = end - 1
      }
    }
    return (mask, quoteEntities)
  }

  /// Rewrites the ASCII marks of `text` that belong to a Chinese or Japanese sentence; see the
  /// type's documentation for the rules.
  func normalizing(_ text: String) -> String {
    guard text.contains(where: { ",:;?!()\"&".contains($0) }) else { return text }
    let characters = Array(text)
    let (opaque, quoteEntities) = Self.opaque(characters, quoteEntities: setsQuoteEntities)
    func isLetter(_ index: Int) -> Bool {
      guard characters.indices.contains(index) else { return false }
      let string = String(characters[index])
      return letters.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
    }
    /// A letter of the language outside code, URLs and entities: a code example cannot make the
    /// brackets or quotes around it prose.
    func isProseLetter(_ index: Int) -> Bool { !opaque[index] && isLetter(index) }
    /// The last character of the mark at `index` (`&quot;` spans six).
    func last(_ index: Int) -> Int { quoteEntities.contains(index) ? index + 5 : index }
    func next(after index: Int) -> Int {
      var next = last(index) + 1
      while next < characters.count, characters[next] == " " { next += 1 }
      return next
    }
    func previous(before index: Int) -> Int {
      var previous = index - 1
      while previous >= 0, characters[previous] == " " { previous -= 1 }
      return previous
    }
    var replaced: [Int: Character] = [:]
    var dropped = Set<Int>()
    // A run of `*` is Markdown emphasis unless it is a bullet: only spaces before it on its line
    // and a space after it.
    func isEmphasis(_ index: Int) -> Bool {
      guard characters.indices.contains(index), characters[index] == "*" else { return false }
      var start = index
      while start > 0, characters[start - 1] == "*" { start -= 1 }
      var end = index
      while end + 1 < characters.count, characters[end + 1] == "*" { end += 1 }
      var head = start - 1
      while head >= 0, characters[head] == " " { head -= 1 }
      let atLineStart = head < 0 || characters[head].isNewline
      return !(atLineStart && (end + 1 == characters.count || characters[end + 1] == " "))
    }
    /// The character a mark at `index + 1` follows, looking through closing emphasis (`**词**:`).
    func written(before index: Int) -> Int {
      var index = index
      while isEmphasis(index) { index -= 1 }
      return index
    }
    /// A mark of Chinese or Japanese text: CJK and full-width punctuation, a mark this pass wrote,
    /// or a curly quote, dash or ellipsis (English uses them too) with a letter of the language
    /// beside it (`“防抖” (debounce)`, but not `“yes” (x)`). Other symbols (`30°`, emoji) are not.
    func isFullWidth(_ index: Int) -> Bool {
      guard characters.indices.contains(index) else { return false }
      if replaced[index] != nil { return true }
      let character = characters[index]
      guard character.isPunctuation || character.isSymbol,
        let scalar = character.unicodeScalars.first?.value
      else { return false }
      switch scalar {
      case 0x3000...0x303F, 0x30FB, 0xFF00...0xFFEF: return true
      case 0x2010...0x206F: return isLetter(index - 1) || isLetter(index + 1)
      default: return false
      }
    }
    func isClosing(_ index: Int) -> Bool {
      guard characters.indices.contains(index) else { return false }
      return "）」』”’】》〉！？".contains(replaced[index] ?? characters[index])
    }
    /// Whether an opening bracket or quote after `index` sits in a Chinese or Japanese sentence:
    /// it follows a letter of the language, a full-width mark, or an ASCII separator that follows
    /// such a letter (`例如: "abc"`).
    func opensInSentence(after index: Int) -> Bool {
      let before = written(before: previous(before: index))
      guard characters.indices.contains(before) else { return false }
      return isLetter(before) || isFullWidth(before)
        || (",:;".contains(characters[before]) && isLetter(written(before: before - 1)))
    }
    // Spaces between a rewritten mark and a letter, digit, emphasis, code span or full-width mark
    // beside it; the space after a list marker (`- `, `* `) and a line's indentation stay.
    func isText(_ index: Int) -> Bool {
      guard characters.indices.contains(index) else { return false }
      let character = characters[index]
      return character.isLetter || character.isNumber || character == "`" || isEmphasis(index)
        || isFullWidth(index)
    }
    func dropSpaces(before index: Int) {
      let start = previous(before: index)
      guard isText(start) else { return }
      for space in (start + 1)..<index { dropped.insert(space) }
    }
    func dropSpaces(after index: Int) {
      let end = next(after: index)
      guard isText(end) else { return }
      for space in (last(index) + 1)..<end { dropped.insert(space) }
    }
    func replace(_ index: Int, with mark: Character) {
      replaced[index] = mark
      if quoteEntities.contains(index) {
        for part in (index + 1)...last(index) { dropped.insert(part) }
      }
    }
    var lineStart = 0
    while lineStart < characters.count {
      var lineEnd = lineStart
      while lineEnd < characters.count, !characters[lineEnd].isNewline { lineEnd += 1 }
      let line = (lineStart..<lineEnd).filter { !opaque[$0] }
      // Brackets and quotes first, so a separator after a rewritten 「）」 or 「”」 follows it.
      var opens: [Int] = []
      var pairs: [(open: Int, close: Int)] = []
      var pending: Int?  // an opening straight quote
      var curlyOpen = false
      let lastCurlyClose = line.last { characters[$0] == "”" }
      for index in line where characters[index] != "&" || quoteEntities.contains(index) {
        switch characters[index] {
        case "(":
          opens.append(index)
        case ")":
          guard let open = opens.popLast() else { continue }
          // `retry(3)` and `so (that) 表示` (Latin before it) stay.
          guard ((open + 1)..<index).contains(where: isProseLetter) || opensInSentence(after: open)
          else { continue }
          replaced[open] = "（"
          replaced[index] = "）"
          dropSpaces(before: open)
          dropSpaces(after: index)
        case "“":
          curlyOpen = true
        case "”":
          // `"间隔翻倍”`: the straight quote opened this curly pair.
          if !curlyOpen, let open = pending {
            replace(open, with: "“")
            pending = nil
          }
          curlyOpen = false
        case "\"", "&":
          if curlyOpen, (lastCurlyClose ?? index) <= index {
            // `“间隔翻倍"`: the straight quote closes the curly one (`“按"保存"键”` nests).
            replace(index, with: "”")
            curlyOpen = false
          } else if let open = pending {
            pairs.append((open, index))
            pending = nil
          } else if index == 0 || !characters[index - 1].isNumber {
            pending = index  // `27"` is an inch mark, not an opening quote
          }
        default: break
        }
      }
      // How many 「 or “ are open before `scanned` in prose (not code or links), counted once
      // along the line: pairs come in order, and every mark before the next pair is written.
      var depth = 0
      var scanned = lineStart
      for (open, close) in pairs {
        guard
          ((last(open) + 1)..<close).contains(where: isProseLetter) || opensInSentence(after: open)
            || isLetter(next(after: close))
        else { continue }
        // A quote inside an open 「 or “ takes the inner pair (『』, ‘’; GB/T 15834 4.8.3.4).
        for index in scanned..<open where !opaque[index] {
          let mark = replaced[index] ?? characters[index]
          if mark == quotes.open { depth += 1 } else if mark == quotes.close { depth -= 1 }
        }
        scanned = open
        let inner = depth > 0
        replace(open, with: inner ? (quotes.open == "「" ? "『" : "‘") : quotes.open)
        replace(close, with: inner ? (quotes.close == "」" ? "』" : "’") : quotes.close)
        dropSpaces(before: open)
        dropSpaces(after: close)
      }
      for index in line {
        switch characters[index] {
        case ",", ":", ";":
          let before = written(before: previous(before: index))
          guard isLetter(before) || isClosing(before) || isLetter(next(after: index)) else {
            continue
          }
        case "?", "!":
          // These end the sentence before them: `Is that what we want? 意思是` stays, and so do
          // the operators `次数!=0`, `用户?.name`, `列表!.map`.
          let before = written(before: previous(before: index))
          let after = index + 1 < characters.count ? characters[index + 1] : " "
          guard isLetter(before) || isClosing(before), after != "=", after != "." else { continue }
        default: continue
        }
        replaced[index] = fullWidth(characters[index])
        dropSpaces(before: index)
        dropSpaces(after: index)
      }
      lineStart = lineEnd + 1
    }
    guard !replaced.isEmpty else { return text }
    var result = ""
    for (index, character) in characters.enumerated() where !dropped.contains(index) {
      result.append(replaced[index] ?? character)
    }
    return result
  }
}
