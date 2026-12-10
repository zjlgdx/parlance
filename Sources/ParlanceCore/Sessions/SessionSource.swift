import Foundation

public struct SessionRef: Equatable, Sendable {
  public let id: String
  public let started: Date?
  public let modified: Date
  public let path: String
  public let version: String
  /// Local display metadata; never included in a transcript.
  public let cwd: String?

  public init(
    id: String, started: Date?, modified: Date, path: String, version: String, cwd: String? = nil
  ) {
    self.id = id
    self.started = started
    self.modified = modified
    self.path = path
    self.version = version
    self.cwd = cwd
  }
}

/// Discovery distinguishes deliberate exclusions from files whose metadata cannot be read.
enum SessionMetadata {
  case session(SessionRef)
  case skipped
  case unrecognized

  var ref: SessionRef? {
    guard case .session(let ref) = self else { return nil }
    return ref
  }
}

public struct SessionTurn: Equatable, Sendable {
  public let index: Int
  public var prompt: String?
  public var reply: String?
  public var complete: Bool
  public var completedAt: Date? = nil
  public var identity: String? = nil
  /// The agent stopped this turn without a reply to explain (aborted, failed, cut off).
  public var ended = false

  public init(
    index: Int, prompt: String?, reply: String?, complete: Bool,
    completedAt: Date? = nil, identity: String? = nil, ended: Bool = false
  ) {
    self.index = index
    self.prompt = prompt
    self.reply = reply
    self.complete = complete
    self.completedAt = completedAt
    self.identity = identity
    self.ended = ended
  }

  // Content equality predates watch; completion identity is compared explicitly by the watcher.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.index == rhs.index && lhs.prompt == rhs.prompt && lhs.reply == rhs.reply
      && lhs.complete == rhs.complete
  }
}

public protocol SessionParsing: Sendable {
  var turns: [SessionTurn] { get }
  /// The agent is still working on the last question: it has no reply yet and has not stopped.
  var turnInProgress: Bool { get }
  /// Identities of complete replies anywhere in the file, including entries off the active path.
  /// Watch treats them as already sent at startup.
  var settledIdentities: Set<String> { get }
  mutating func feed(_ data: Data)
}

extension SessionParsing {
  public var settledIdentities: Set<String> { [] }
  public var turnInProgress: Bool {
    turns.last.map { !$0.complete && !$0.ended && $0.prompt != nil } ?? false
  }
}

public protocol SessionSource: Sendable {
  func makeParser() -> any SessionParsing
  func sessions(cwd: String) throws -> [SessionRef]
  func turns(in session: SessionRef) throws -> [SessionTurn]
}

/// Synchronous line delivery lets readers stop as soon as metadata identifies another directory.
/// Only one line and one read chunk are buffered; ignored JSON objects are released per line.
public enum SessionLines {
  public static func read(_ path: String, visit: (Data) -> Bool) throws {
    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? file.close() }
    var pending = Data()
    var reading = true
    while reading {
      reading = try autoreleasepool {
        guard let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty else { return false }
        var start = chunk.startIndex
        for end in chunk.indices where chunk[end] == 10 {
          pending.append(chunk[start..<end])
          let more = autoreleasepool { visit(pending) }
          pending.removeAll(keepingCapacity: false)
          if !more { return false }
          start = end + 1
        }
        pending.append(chunk[start...])
        return true
      }
    }
    // An unterminated last record may still be in flight, even if its JSON happens to parse.
  }

  static func object(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  static func date(_ value: Any?) -> Date? {
    guard let value = value as? String else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }
}

/// Removes injected blocks before joining user text. A real question beginning with `<` (for
/// example, `<div> overflows`) is also discarded, so it is missing from the context; the turn
/// itself and its reply are kept.
enum SessionPrompt {
  static func text(_ blocks: [String], excluding prefix: String? = nil) -> String? {
    let kept = blocks.compactMap { block -> String? in
      let text = block.replacingOccurrences(
        of: "(?s)<system-reminder>.*?</system-reminder>", with: "", options: .regularExpression
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, !text.hasPrefix("<") else { return nil }
      if let prefix, !prefix.isEmpty, text.hasPrefix(prefix) { return nil }
      return text
    }.joined(separator: "\n")
    return kept.isEmpty ? nil : kept
  }
}
