import Foundation

enum TerminalWrap {
  // ICU uses the Unicode East_Asian_Width property independently of the process locale.
  private static let wide = try! NSRegularExpression(pattern: #"[\p{ea=W}\p{ea=F}]"#)
  private static let opening = "（「『“‘【〔〈《〖〘〚([｛{"
  private static let closing = "，。、；：？！）」』”’…】〕〉》〗〙〛）］｝・,.!?;:)]}"

  private static func cells(_ character: Character) -> Int {
    let value = String(character)
    guard
      value.unicodeScalars.contains(where: {
        !CharacterSet.nonBaseCharacters.contains($0) && $0.properties.generalCategory != .format
      })
    else { return 0 }
    if character.isASCII { return 1 }
    let range = NSRange(value.startIndex..., in: value)
    return wide.firstMatch(in: value, range: range) == nil ? 1 : 2
  }

  static func width(_ text: String) -> Int { text.reduce(0) { $0 + cells($1) } }

  /// Cuts to at most `columns` cells, ending in an ellipsis when something was removed.
  static func truncate(_ text: String, columns: Int) -> String {
    guard width(text) > columns else { return text }
    var used = 1
    var kept = ""
    for character in text {
      let cells = cells(character)
      if used + cells > columns { break }
      used += cells
      kept.append(character)
    }
    return columns < 1 ? "" : kept + "…"
  }

  static func wrap(
    _ text: String, columns: Int, indent: Int = 2,
    format: (Substring) -> String = String.init
  ) -> String {
    let characters = Array(text)
    let indices = Array(text.indices) + [text.endIndex]
    let widths = characters.map(cells)
    let columns = max(1, columns)
    let padding = String(repeating: " ", count: min(max(0, indent), max(0, columns - 2)))
    var lines: [String] = []
    var quoted = false
    var start = 0
    while start < characters.count {
      let prefix = lines.isEmpty ? "" : padding
      var used = prefix.count
      var end = start
      var split: Int?
      var inIdentifier = quoted
      while end < characters.count {
        let current = characters[end]
        if end > start, !inIdentifier,
          current.isWhitespace || characters[end - 1].isWhitespace || widths[end] == 2
            || widths[end - 1] == 2
        {
          let left = characters[start..<end].last { !$0.isWhitespace }
          let right = characters[end...].first { !$0.isWhitespace }
          if left.map({ opening.contains($0) }) != true
            && right.map({ closing.contains($0) }) != true
          {
            split = end
          }
        }
        if end > start && used + widths[end] > columns { break }
        used += widths[end]
        if current == "`" { inIdentifier.toggle() }
        end += 1
      }
      if end < characters.count, let split {
        end = split
        // If the pane cannot fit even the punctuation group, keep punctuation with its neighbour.
        while end < characters.count
          && (closing.contains(characters[end]) || opening.contains(characters[end - 1]))
        {
          end += 1
        }
      }
      let chunk = characters[start..<end]
      for character in chunk where character == "`" { quoted.toggle() }
      if let first = chunk.firstIndex(where: { !$0.isWhitespace }),
        let last = chunk.lastIndex(where: { !$0.isWhitespace })
      {
        lines.append(prefix + format(text[indices[first]..<indices[last + 1]]))
      }
      start = end
      while start < characters.count && characters[start].isWhitespace { start += 1 }
    }
    return lines.joined(separator: "\n")
  }
}
