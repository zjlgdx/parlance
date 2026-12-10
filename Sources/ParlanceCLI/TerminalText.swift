import Foundation
import ParlanceCore

/// Display additionally filters C0/C1 controls.
extension TerminalText {
  static func display(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        stripEscapes(text).unicodeScalars.filter {
          $0 == "\n" || $0 == "\t" || ($0.value >= 0x20 && !(0x7F...0x9F).contains($0.value))
        }))
  }
}
