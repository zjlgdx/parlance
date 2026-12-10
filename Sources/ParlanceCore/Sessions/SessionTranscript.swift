import Foundation

public enum SessionTranscript {
  public static let attachmentBytes = 1 << 20

  public static func visible(_ text: String?) -> String {
    TerminalText.stripEscapes(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func dialogue(_ turn: SessionTurn) -> String {
    var parts: [String] = []
    if let prompt = turn.prompt { parts.append("User: " + prompt) }
    if turn.complete, let reply = turn.reply { parts.append("Assistant: " + reply) }
    return parts.joined(separator: "\n\n")
  }

  public static func context(_ turns: [SessionTurn]) -> String {
    var parts: [String] = []
    var bytes = 0
    for turn in turns.reversed() where bytes <= ExplainContext.marginBytes {
      let part = TerminalText.stripEscapes(dialogue(turn))
      guard !part.isEmpty else { continue }
      bytes += part.utf8.count + 2
      parts.append(part)
    }
    // Clipping escape-free text to the full margin lets the core skip the cut line itself.
    var tail = Data(
      parts.reversed().joined(separator: "\n\n").utf8.suffix(ExplainContext.marginBytes))
    while let first = tail.first, (0x80...0xBF).contains(first) { tail.removeFirst() }
    return String(decoding: tail, as: UTF8.self)
  }

  public static func attachment(_ turns: [SessionTurn]) -> String {
    var parts: [String] = []
    var bytes = 0
    for turn in turns.reversed() {
      let part = TerminalText.stripEscapes(dialogue(turn))
      guard !part.isEmpty else { continue }
      let size = part.utf8.count + (parts.isEmpty ? 0 : 2)
      guard bytes + size <= attachmentBytes else { break }
      bytes += size
      parts.append(part)
    }
    return parts.reversed().joined(separator: "\n\n")
  }

}
