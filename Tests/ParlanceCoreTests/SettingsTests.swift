import Foundation
import Testing

@testable import ParlanceCore

struct SettingsTests {
  @Test func accountDoesNotRequireModel() {
    var settings = ParlanceSettings()
    settings.providerPresetID = "compatible"
    settings.baseURLOverride = "https://example.com/v1"
    #expect(settings.modelFormValidation() == .missingModel)
    #expect(settings.keychainAccount == "compatible@https://example.com")
    settings.baseURLOverride = "ftp://example.com"
    #expect(settings.keychainAccount == nil)
  }

  @Test func defaultsAndRoundTrip() throws {
    var settings = ParlanceSettings()
    #expect(settings.preset == .deepseek)
    #expect(settings.effectiveModel == ProviderPreset.deepseek.defaultModel)
    #expect(settings.targetLanguage == RewriteSettings().targetLanguage)
    #expect(settings.nativeLanguage == RewriteSettings().nativeLanguage)
    #expect(settings.autoExpandItems.isEmpty)
    #expect(!settings.screenContextEnabled)
    settings.tone = .casual
    settings.autoExpandItems = [.vocab, .domain]
    settings.excludedAppBundleIDs = ["com.example.editor"]
    settings.screenContextEnabled = true
    let decoded = try JSONDecoder().decode(
      ParlanceSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
    settings.providerPresetID = "future-provider"
    #expect(settings.preset == .deepseek)
  }

  @Test func compatibleRequiresModelAndURL() {
    var settings = ParlanceSettings()
    settings.providerPresetID = "compatible"
    #expect(settings.modelFormValidation() == .missingModel)
    #expect(settings.keychainAccount == nil)
    settings.modelOverride = "example-model"
    #expect(settings.modelFormValidation() == .missingBaseURL)
    settings.baseURLOverride = "http://localhost:11434/v1"
    #expect(settings.modelFormValidation(savingKey: true) == nil)
    #expect(!settings.effectiveRequiresKey)
    #expect(settings.keychainAccount == "compatible@http://localhost:11434")
  }

  @Test func changedOriginMakesKeyOptionalWithoutChangingPreset() {
    var settings = ParlanceSettings()
    settings.providerPresetID = "claude"
    settings.baseURLOverride = "https://proxy.example/v1"
    #expect(!settings.effectiveRequiresKey)
    #expect(settings.keySources.changedOrigin)
    #expect(settings.keychainAccount == "claude@https://proxy.example")
    #expect(settings.preset == .claude)
    #expect(settings.effectiveModel == ProviderPreset.claude.defaultModel)
    settings.baseURLOverride = "https://API.ANTHROPIC.COM:443/other-path"
    #expect(settings.effectiveRequiresKey)
    #expect(settings.keychainAccount == "claude")
  }

  @Test(arguments: [
    "not a URL", "ftp://example.com", "https:///", "https://user:password@example.com",
    "https://example.com?q=1", "https://example.com/#part",
  ])
  func invalidURLHasNoKeychainAccount(_ url: String) {
    var settings = ParlanceSettings()
    settings.baseURLOverride = url
    #expect(settings.modelFormValidation() == .invalidBaseURL)
    #expect(settings.keychainAccount == nil)
  }

  @Test(arguments: [
    "http://localhost/v1", "http://127.0.0.8:1234", "http://[::1]/v1", "https://example.com",
  ])
  func allowedKeyOrigins(_ url: String) {
    var settings = ParlanceSettings()
    settings.baseURLOverride = url
    #expect(settings.modelFormValidation(savingKey: true) == nil)
  }

  @Test func remoteHTTPRefusesKeyButAllowsKeylessConfiguration() {
    var settings = ParlanceSettings()
    settings.baseURLOverride = "http://example.com/v1"
    #expect(settings.modelFormValidation() == nil)
    #expect(settings.modelFormValidation(savingKey: true) == .insecureKey)
    #expect(!settings.effectiveRequiresKey)
  }

  /// Settings stored before #545 carry neither compatible key.
  private static let storedBefore545 = """
    {"providerPresetID":"compatible","modelOverride":"gemma4:12b",\
    "baseURLOverride":"http://localhost:11434/v1","targetLanguage":"en","nativeLanguage":"zh-Hans",\
    "tone":"casual","autoExpandItems":[],"excludedAppBundleIDs":[],"screenContextEnabled":false
    """

  @Test func olderSettingsReadCompatibleControlsAsDefaults() throws {
    let settings = try JSONDecoder().decode(
      ParlanceSettings.self, from: Data((Self.storedBefore545 + "}").utf8))
    #expect(settings.compatibleThinkingOff == false)
    #expect(settings.compatibleFirstTextTimeout == nil)
    #expect(settings.requestOverride == nil)
    #expect(settings.effectiveFirstTextTimeout == HTTPProvider.Limits.firstToken)
  }

  @Test func compatibleControlsRoundTrip() throws {
    var settings = ParlanceSettings()
    settings.providerPresetID = "compatible"
    settings.compatibleThinkingOff = true
    settings.compatibleFirstTextTimeout = 110
    let decoded = try JSONDecoder().decode(
      ParlanceSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
    #expect(decoded.compatibleThinkingOff)
    #expect(decoded.compatibleFirstTextTimeout == 110)
  }

  @Test(arguments: ["0", "111", "\"60\"", "1.5", "-30", "null"])
  func invalidStoredFirstTextTimeoutReadsAsNil(_ raw: String) throws {
    let json =
      Self.storedBefore545 + #","compatibleThinkingOff":true,"compatibleFirstTextTimeout":"#
      + raw + "}"
    let settings = try JSONDecoder().decode(ParlanceSettings.self, from: Data(json.utf8))
    #expect(settings.compatibleFirstTextTimeout == nil)
    #expect(settings.effectiveFirstTextTimeout == HTTPProvider.Limits.firstToken)
    #expect(settings.compatibleThinkingOff)
    #expect(settings.providerPresetID == "compatible")
    #expect(settings.modelOverride == "gemma4:12b")
    #expect(settings.baseURLOverride == "http://localhost:11434/v1")
  }

  @Test(arguments: [1, 30, 60, 110])
  func storedFirstTextTimeoutInRangeIsKept(_ seconds: Int) throws {
    let json = Self.storedBefore545 + #","compatibleFirstTextTimeout":\#(seconds)}"#
    let settings = try JSONDecoder().decode(ParlanceSettings.self, from: Data(json.utf8))
    #expect(settings.compatibleFirstTextTimeout == seconds)
    #expect(settings.effectiveFirstTextTimeout == .seconds(seconds))
  }

  @Test func requestOverrideOnlyForCompatibleWithThinkingOff() throws {
    var settings = ParlanceSettings()
    settings.providerPresetID = "compatible"
    #expect(settings.requestOverride == nil)
    settings.compatibleThinkingOff = true
    let override = try #require(settings.requestOverride)
    #expect(override == ModelOverride(extraBody: ["reasoning_effort": .string("none")]))
    #expect(throws: Never.self) { try override.validate() }
    for preset in ProviderPreset.all where preset != .compatible {
      settings.providerPresetID = preset.id
      #expect(settings.requestOverride == nil)
    }
  }

  @Test func namedPresetsKeepTheCoreFirstTextLimit() {
    var settings = ParlanceSettings()
    settings.compatibleFirstTextTimeout = 60
    for preset in ProviderPreset.all where preset != .compatible {
      settings.providerPresetID = preset.id
      #expect(settings.effectiveFirstTextTimeout == HTTPProvider.Limits.firstToken)
    }
    settings.providerPresetID = "compatible"
    #expect(settings.effectiveFirstTextTimeout == .seconds(60))
    settings.compatibleFirstTextTimeout = nil
    #expect(settings.effectiveFirstTextTimeout == HTTPProvider.Limits.firstToken)
  }

  /// A value set in code outside the shared range falls back like a damaged stored one.
  @Test(arguments: [0, -30, 111, 600])
  func outOfRangeWaitUsesTheCoreDefault(_ seconds: Int) {
    var settings = ParlanceSettings()
    settings.providerPresetID = "compatible"
    settings.compatibleFirstTextTimeout = seconds
    #expect(settings.effectiveFirstTextTimeout == HTTPProvider.Limits.firstToken)
  }

  @Test(arguments: ["\"yes\"", "1", "0", "null", "[]"])
  func wrongTypedThinkingOffReadsAsOff(_ raw: String) throws {
    let json =
      Self.storedBefore545 + #","compatibleFirstTextTimeout":60,"compatibleThinkingOff":"#
      + raw + "}"
    let settings = try JSONDecoder().decode(ParlanceSettings.self, from: Data(json.utf8))
    #expect(!settings.compatibleThinkingOff)
    #expect(settings.requestOverride == nil)
    #expect(settings.compatibleFirstTextTimeout == 60)
    #expect(settings.providerPresetID == "compatible")
    #expect(settings.modelOverride == "gemma4:12b")
    #expect(settings.baseURLOverride == "http://localhost:11434/v1")
  }

  /// The whole-request limit keeps running, so the longest first-text wait must leave room for text.
  @Test func firstTextTimeoutRangeEndsBeforeTheTotalLimit() {
    #expect(
      Duration.seconds(HTTPProvider.Limits.firstTextTimeoutRange.upperBound)
        < HTTPProvider.Limits.total)
  }
}
