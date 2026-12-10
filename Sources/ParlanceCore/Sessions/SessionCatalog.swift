import Foundation

public enum AgentSessionKind: String, CaseIterable, Sendable {
  case claude, codex, pi
}

public struct SessionListing: Sendable {
  public var sessions: [(kind: AgentSessionKind, ref: SessionRef)]
  /// Sources with unrecognized inspected candidates and no recognized session.
  public var unrecognized: [AgentSessionKind]

  public init(
    sessions: [(kind: AgentSessionKind, ref: SessionRef)], unrecognized: [AgentSessionKind]
  ) {
    self.sessions = sessions
    self.unrecognized = unrecognized
  }
}

public enum SessionCatalog {
  public static func recent(access: SessionFileAccess, limit: Int = 8) -> SessionListing {
    guard limit > 0 else { return SessionListing(sessions: [], unrecognized: []) }
    let claude = ClaudeSessionSource(access: access)
    let codex = CodexSessionSource(access: access)
    let pi = PiSessionSource(access: access)
    let sources: [(AgentSessionKind, [String])] = [
      (.claude, claude.files()), (.codex, codex.files()), (.pi, pi.files()),
    ]
    let candidates = sources.flatMap { kind, paths in
      paths.compactMap { path -> (kind: AgentSessionKind, path: String, modified: Date)? in
        guard let modified = try? access.modificationDate(path) else { return nil }
        return (kind, path, modified)
      }
    }.sorted {
      // Stable ties keep a menu from shuffling when files share a timestamp.
      if $0.modified != $1.modified { return $0.modified > $1.modified }
      if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
      return $0.path < $1.path
    }
    var sessions: [(kind: AgentSessionKind, ref: SessionRef)] = []
    var unrecognizedSources: Set<AgentSessionKind> = []
    var recognized: Set<AgentSessionKind> = []
    for candidate in candidates {
      let metadata: SessionMetadata
      switch candidate.kind {
      case .claude: metadata = claude.metadata(path: candidate.path, modified: candidate.modified)
      case .codex: metadata = codex.metadata(path: candidate.path, modified: candidate.modified)
      case .pi: metadata = pi.metadata(path: candidate.path, modified: candidate.modified)
      }
      switch metadata {
      case .session(let ref):
        recognized.insert(candidate.kind)
        sessions.append((candidate.kind, ref))
      case .skipped: continue
      case .unrecognized:
        unrecognizedSources.insert(candidate.kind)
        continue
      }
      if sessions.count == limit { break }
    }
    // Candidates below the limit have not been read, so they cannot diagnose a format failure.
    let unrecognized = AgentSessionKind.allCases.filter {
      unrecognizedSources.contains($0) && !recognized.contains($0)
    }
    return SessionListing(sessions: sessions, unrecognized: unrecognized)
  }
}
