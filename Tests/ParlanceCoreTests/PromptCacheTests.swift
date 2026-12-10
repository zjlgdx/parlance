import Foundation
import Testing

@testable import ParlanceCore

/// #540: only a claude document-mode follow-up asks for Anthropic automatic caching.
struct PromptCacheTests {
  private static let ephemeral = JSONValue.object(["type": .string("ephemeral")])

  private func provider(
    _ preset: ProviderPreset, baseURL: String = "https://example.invalid/v1",
    override: ModelOverride? = nil
  ) -> ResolvedProvider {
    ResolvedProvider(
      preset: preset, baseURL: URL(string: baseURL)!, model: preset.defaultModel ?? "test-model",
      override: override)
  }

  private func followUp(_ mode: ExplainMode) -> LLMRequest {
    let subject = PreparedSubject(
      subject: ExplainSubject(input: "A fictional design note.", inputRedaction: .redact))
    let conversation = ExplainConversation(subject: subject, quickResult: "<gist>Fictional.</gist>")
    return ExplainPrompt.followUp(
      question: "Why?", conversation: conversation, settings: ExplainSettings(), mode: mode)
  }

  @Test func onlyDocumentFollowUpsAskForCaching() {
    #expect(followUp(.document).cachesPrompt)
    for mode in [ExplainMode.quick, .digest] {
      #expect(!followUp(mode).cachesPrompt, "\(mode)")
    }
    let subject = PreparedSubject(
      subject: ExplainSubject(input: "A fictional design note.", inputRedaction: .redact))
    let settings = ExplainSettings()
    // First readings, digests (also used by `session watch`), translations and deep sections.
    var others = [
      ExplainPrompt.quick(subject: subject, settings: settings),
      ExplainPrompt.translation(subject: subject, settings: settings),
      ExplainPrompt.digest(subject: subject, settings: settings),
      ExplainPrompt.document(subject: subject, settings: settings),
    ]
    others += ExplainDeepSection.allCases.map {
      ExplainPrompt.deep($0, subject: subject, settings: settings)
    }
    for request in others { #expect(!request.cachesPrompt) }
  }

  @Test func rewriteRequestsDoNotAskForCaching() async throws {
    let provider = MockProvider(scripts: [[.error(.auth(status: 401))]])
    for try await _ in RewriteRunner.run(
      input: "Fix this sentence.", settings: RewriteSettings(), provider: provider,
      cancellation: LLMCancellation())
    {}
    let request = try #require(provider.recordedRequests.first)
    #expect(!request.cachesPrompt)
  }

  @Test func claudeBodyCarriesTopLevelCacheControl() {
    var request = followUp(.document)
    let cached = provider(.claude).requestBody(for: request)
    #expect(cached["cache_control"] == Self.ephemeral)
    request.cachesPrompt = false
    var plain = cached
    plain["cache_control"] = nil
    #expect(provider(.claude).requestBody(for: request) == plain)
  }

  // Chat Completions presets, including compatible pointed at an Anthropic-compatible host, send
  // the same body whether or not the request asks for caching.
  @Test(arguments: ProviderPreset.all.filter { $0.wire == .chatCompletions })
  func otherPresetsIgnoreTheHint(preset: ProviderPreset) throws {
    var request = followUp(.document)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for baseURL in ["https://example.invalid/v1", "https://api.anthropic.com/v1"] {
      let resolved = provider(preset, baseURL: baseURL)
      request.cachesPrompt = true
      let hinted = try encoder.encode(resolved.requestBody(for: request))
      request.cachesPrompt = false
      #expect(hinted == (try encoder.encode(resolved.requestBody(for: request))))
    }
  }

  @Test func userCacheControlFromExtraBodyIsKept() {
    let own = JSONValue.object(["type": .string("ephemeral"), "ttl": .string("1h")])
    let resolved = provider(.claude, override: ModelOverride(extraBody: ["cache_control": own]))
    var request = followUp(.document)
    #expect(resolved.requestBody(for: request)["cache_control"] == own)
    request.cachesPrompt = false
    #expect(resolved.requestBody(for: request)["cache_control"] == own)
  }
}
