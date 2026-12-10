import Foundation
import ParlanceCore

#if canImport(os)
  import os
#endif

/// The provider starts after the core has yielded .prepared. Write start synchronously here so
/// it also precedes the provider call when the consumer of .prepared has not been scheduled yet.
struct ExplainStartingProvider: LLMProvider {
  let provider: any LLMProvider
  let events: ExplainJSONStream?

  func stream(_ request: LLMRequest, cancellation: LLMCancellation) -> AsyncThrowingStream<
    LLMEvent, any Error
  > {
    do { try events?.start() } catch {
      return AsyncThrowingStream { $0.finish(throwing: error) }
    }
    return provider.stream(request, cancellation: cancellation)
  }
}

final class ExplainJSONStream: Sendable {
  private let environment: CLIEnvironment
  private let mode: ExplainMode
  private let provider: ResolvedProvider
  private let started = OSAllocatedUnfairLock(initialState: false)

  init(environment: CLIEnvironment, mode: ExplainMode, provider: ResolvedProvider) {
    self.environment = environment
    self.mode = mode
    self.provider = provider
  }

  func start() throws {
    try started.withLock { started in
      guard !started else { return }
      try write([
        "type": .string("start"), "schema": .integer(1), "command": .string("explain"),
        "mode": .string(mode.rawValue), "provider": .string(provider.preset.id),
        "model": .string(TerminalText.display(safeConfigValue(provider.model))),
      ])
      started = true
    }
  }

  /// One call to stdout per complete NDJSON line; JSON escaping keeps embedded newlines inside it.
  func write(_ object: [String: JSONValue]) throws {
    environment.stdout(
      String(decoding: try JSONEncoder().encode(JSONValue.object(object)), as: UTF8.self) + "\n")
  }
}

extension ExplainOutput {
  static func safeJSON(_ value: String) -> JSONValue { .string(TerminalText.display(value)) }

  static func termJSON(_ term: ExplainSections.Term) -> JSONValue {
    .object([
      "word": safeJSON(term.word), "ipa": term.ipa.map(safeJSON) ?? .null,
      "meaning": safeJSON(term.meaning), "here": safeJSON(term.here),
    ])
  }

  mutating func renderEvents(_ snapshot: SectionsSnapshot) throws {
    guard events != nil else { return }
    switch mode {
    case .digest: try renderDigestEvents(snapshot)
    case .document: try renderDocumentEvents(snapshot)
    case .quick:
      let decoded = ExplainSections(
        snapshot: snapshot, input: input, format: format, settings: settings)
      var seen = Set<String>()
      for section in snapshot.sections where seen.insert(section.name).inserted {
        if section.name == "terms" {
          try items("terms", values: decoded.terms.map(Self.termJSON), nodes: section.children)
        } else {
          guard section.isClosed else { return }
          switch section.name {
          case "translation": try field("translation", Self.safeJSON(decoded.translation))
          case "plain": try field("plain", Self.safeJSON(decoded.plain))
          case "command":
            let parts = (decoded.command ?? []).map { part in
              JSONValue.object([
                "code": Self.safeJSON(part.code), "does": Self.safeJSON(part.does),
                "effects": .array(part.effects.map { .string($0.rawValue) }),
              ])
            }
            try field("command", .array(parts))
          case "vocab", "domain": try field(section.name, Self.safeJSON(section.text))
          default: break
          }
        }
        guard section.isClosed else { return }
      }
    }
  }

  private mutating func field(_ name: String, _ value: JSONValue) throws {
    guard eventFields.insert(name).inserted else { return }
    try events?.write(["type": .string("field"), "name": .string(name), "value": value])
  }

  private mutating func items(_ name: String, values: [JSONValue], nodes: [SectionNode]) throws {
    let count = min(values.count, nodes.prefix { $0.isClosed }.count)
    for index in (eventItems[name] ?? 0)..<max(eventItems[name] ?? 0, count) {
      try events?.write([
        "type": .string("item"), "name": .string(name), "index": .integer(index),
        "value": values[index],
      ])
      eventItems[name] = index + 1
    }
  }

  private mutating func renderDigestEvents(_ snapshot: SectionsSnapshot) throws {
    func section(_ name: String) -> SectionNode? { snapshot.sections.first { $0.name == name } }
    guard section("gist")?.isClosed == true else { return }
    let decoded = DigestDisplay(ExplainDigestSections(snapshot: snapshot, input: input))
    if !digestTermsOnly && !decoded.gist.isEmpty { try field("gist", Self.safeJSON(decoded.gist)) }
    let asks = decoded.asks
    if !digestTermsOnly {
      try items("asks", values: asks.map(Self.safeJSON), nodes: section("asks")?.children ?? [])
    }
    guard let askSection = section("asks"), askSection.isClosed,
      asks.count == min(3, askSection.children.prefix { $0.isClosed }.count)
    else { return }
    try items(
      "terms", values: decoded.terms.map(Self.termJSON), nodes: section("terms")?.children ?? [])
  }

  private mutating func renderDocumentEvents(_ snapshot: SectionsSnapshot) throws {
    func section(_ name: String) -> SectionNode? { snapshot.sections.first { $0.name == name } }
    let decoded = ExplainDocumentSections(snapshot: snapshot, input: input)
    guard section("gist")?.isClosed == true else { return }
    try field("gist", Self.safeJSON(decoded.gist))
    guard section("decisions")?.isClosed == true else { return }
    try field("decisions", .array(decoded.decisions.map(Self.safeJSON)))
    try items(
      "parts",
      values: decoded.parts.map {
        .object(["heading": Self.safeJSON($0.heading), "plain": Self.safeJSON($0.plain)])
      }, nodes: section("parts")?.children ?? [])
    guard section("parts")?.isClosed == true else { return }
    try items(
      "terms", values: decoded.terms.map(Self.termJSON), nodes: section("terms")?.children ?? [])
  }
}
