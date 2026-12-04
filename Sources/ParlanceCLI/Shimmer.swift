import Foundation

/// A band of emphasis that sweeps across a status text while something is in progress. The sweep
/// follows the one in the Codex CLI's TUI (`codex-rs/tui/src/shimmer.rs`, Apache-2.0): a
/// raised-cosine band on a padded track, shown with the three intensities that terminal's
/// fallback uses. Dim, normal and bold are relative to the terminal's own foreground colour, so
/// the band reads on light and dark themes without asking the terminal for its colours.
enum Shimmer {
  enum Level: Equatable { case dim, normal, bold }

  static let sweep: Duration = .seconds(2)
  static let padding = 10
  static let halfWidth = 5.0

  /// The intensity of each of `count` characters when `elapsed` has passed.
  static func levels(count: Int, at elapsed: Duration) -> [Level] {
    guard count > 0 else { return [] }
    let seconds =
      Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    let period = Double(sweep.components.seconds)
    let fraction = seconds.truncatingRemainder(dividingBy: period) / period
    let position = (fraction * Double(count + padding * 2)).rounded(.down)
    return (0..<count).map { index in
      let distance = abs(Double(index + padding) - position)
      guard distance <= halfWidth else { return .dim }
      let intensity = 0.5 * (1 + cos(Double.pi * distance / halfWidth))
      return intensity < 0.2 ? .dim : intensity < 0.6 ? .normal : .bold
    }
  }

  /// `text` with the band applied; `lead` characters at the start stay dim.
  static func render(_ text: String, lead: Int = 0, at elapsed: Duration) -> String {
    let characters = Array(text)
    let lead = min(max(0, lead), characters.count)
    let levels =
      Array(repeating: Level.dim, count: lead)
      + levels(count: characters.count - lead, at: elapsed)
    var output = ""
    var current: Level?
    for (character, level) in zip(characters, levels) {
      if level != current {
        // 22 ends both bold and dim, so each run starts from the plain foreground.
        output += "\u{1B}[22m" + (level == .dim ? "\u{1B}[2m" : level == .bold ? "\u{1B}[1m" : "")
        current = level
      }
      output.append(character)
    }
    return output + "\u{1B}[0m"
  }
}
