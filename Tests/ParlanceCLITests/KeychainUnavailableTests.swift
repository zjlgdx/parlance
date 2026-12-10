import Foundation
import ParlanceCore
import Testing

@testable import ParlanceCLI

#if canImport(os)
  import os
#endif

/// Counts every operation; a stored key would be found if anything asked for it.
private final class CountingKeychain: KeychainStoring {
  let operations = OSAllocatedUnfairLock(initialState: 0)
  let memory = MemoryKeychain(initial: [
    "openai": "fake-test-key-keychain",
    "compatible@http://gateway.example": "fake-test-key-keychain",
  ])
  func read(account: String) throws -> String {
    operations.withLock { $0 += 1 }
    return try memory.read(account: account)
  }
  func exists(account: String) throws -> Bool {
    operations.withLock { $0 += 1 }
    return try memory.exists(account: account)
  }
  func write(account: String, secret: String) throws {
    operations.withLock { $0 += 1 }
    try memory.write(account: account, secret: secret)
  }
  func delete(account: String) throws {
    operations.withLock { $0 += 1 }
    try memory.delete(account: account)
  }
}

/// A system without a Keychain (Linux): keys come only from the environment and `api_key_cmd`.
/// The environment flag is injected, so these run on every platform.
private final class NoKeychainHarness: Sendable {
  struct State: Sendable {
    var out = ""
    var err = ""
    var stdinReads = 0
    var passphraseReads = 0
    var commands: [String] = []
    var requests = 0
  }
  let state = OSAllocatedUnfairLock(initialState: State())
  let keychain = CountingKeychain()
  var snapshot: State { state.withLock { $0 } }
  var keychainOperations: Int { keychain.operations.withLock { $0 } }

  func run(
    _ arguments: [String], config: String? = nil, variables: [String: String] = [:],
    stdinTTY: Bool = false, stderrTTY: Bool = true
  ) async -> Int32 {
    var environment = CLIEnvironment(
      variables: variables, stdinIsTTY: stdinTTY, stdoutIsTTY: false, stderrIsTTY: stderrTTY,
      readStdin: {
        self.state.withLock { $0.stdinReads += 1 }
        return Data("fake-test-key\n".utf8)
      },
      stdout: { value in self.state.withLock { $0.out += value } },
      stderr: { value in self.state.withLock { $0.err += value } },
      makeProvider: { _ in
        self.state.withLock { $0.requests += 1 }
        return MockProvider(scripts: [
          [
            .event(
              .text(
                "<best>Ship it.</best><gloss>发布。</gloss><alts><alt><text>Release it.</text><note>正式</note></alt></alts>"
              )),
            .event(.finished(.stop)),
          ]
        ])
      },
      homeDirectory: "/fake/home",
      readConfig: { _ in config.map { Data($0.utf8) } },
      makeKeychain: { _ in self.keychain },
      runKeyCommand: { command, _ in
        self.state.withLock { $0.commands.append(command) }
        return .init(termination: .exit(0), stdout: Data("fake-test-key-cmd\n".utf8))
      },
      readPassphrase: {
        self.state.withLock { $0.passphraseReads += 1 }
        return "fake-test-key-tty"
      })
    environment.keychainAvailable = false
    return await CLIEnvironment.$override.withValue(environment) {
      await PL.execute(arguments: arguments).rawValue
    }
  }
}

struct KeychainUnavailableTests {
  @Test(arguments: [false, true])
  func authSetStopsBeforeReadingAKey(stdinTTY: Bool) async {
    let harness = NoKeychainHarness()
    #expect(await harness.run(["auth", "set", "--provider", "openai"], stdinTTY: stdinTTY) == 3)
    let state = harness.snapshot
    #expect(state.stdinReads == 0 && state.passphraseReads == 0)
    #expect(
      state.err
        == "pl: there is no Keychain on this system. Set OPENAI_API_KEY or configure api_key_cmd.\n"
    )
    #expect(state.out.isEmpty)
    #expect(harness.keychainOperations == 0)
  }

  @Test func authSetNamesTheCompatibleVariableAndStillNeedsItsBaseURL() async {
    let configured = NoKeychainHarness()
    #expect(
      await configured.run(
        ["auth", "set", "--provider", "compatible"],
        config: "[providers.compatible]\nbase_url = 'https://gateway.example/v1'") == 3)
    #expect(
      configured.snapshot.err
        == "pl: there is no Keychain on this system. Set PARLANCE_API_KEY or configure api_key_cmd.\n"
    )
    let missing = NoKeychainHarness()
    #expect(await missing.run(["auth", "set", "--provider", "compatible"]) == 78)
    #expect(missing.snapshot.err.contains("providers.compatible.base_url"))
    #expect(missing.snapshot.stdinReads == 0)
  }

  @Test func authSetForANamedPresetOnAnotherOriginPointsToCompatible() async {
    let harness = NoKeychainHarness()
    #expect(
      await harness.run(
        ["auth", "set", "--provider", "openai"],
        config: "[providers.openai]\nbase_url = 'https://gateway.example/v1'") == 3)
    #expect(
      harness.snapshot.err
        == "pl: there is no Keychain on this system, and a named preset on another origin reads no environment variable or api_key_cmd. Use compatible for a custom origin.\n"
    )
    #expect(harness.snapshot.stdinReads == 0)
  }

  @Test func authRemoveHasNothingToRemove() async {
    let harness = NoKeychainHarness()
    #expect(await harness.run(["auth", "remove", "--provider", "openai"]) == 0)
    #expect(harness.snapshot.err == "pl: there is no Keychain on this system; nothing to remove.\n")
    #expect(harness.keychainOperations == 0)
  }

  @Test func statusAndConfigShowListNoKeychain() async {
    let config = "provider = 'openai'\n[providers.openai]\napi_key_cmd = 'fake-test-helper'"
    let status = NoKeychainHarness()
    #expect(
      await status.run(
        ["auth", "status", "--provider", "openai"], config: config,
        variables: ["OPENAI_API_KEY": "fake-test-key-env"]) == 0)
    #expect(status.snapshot.out == "openai: env (used); cmd configured (fallback)\n")
    let none = NoKeychainHarness()
    #expect(await none.run(["auth", "status", "--provider", "openai"]) == 0)
    #expect(none.snapshot.out == "openai: none\n")
    let show = NoKeychainHarness()
    #expect(await show.run(["config", "show"], config: config) == 0)
    #expect(show.snapshot.out.contains("Key: cmd configured (used)\n"))
    #expect(!(show.snapshot.out + show.snapshot.err).lowercased().contains("keychain"))
    #expect(status.keychainOperations + none.keychainOperations + show.keychainOperations == 0)
  }

  @Test(arguments: [false, true])
  func missingKeyNamesOnlyTheEnvironmentAndHelper(stderrTTY: Bool) async {
    let harness = NoKeychainHarness()
    #expect(await harness.run(["fix", "input", "--provider", "openai"], stderrTTY: stderrTTY) == 3)
    #expect(
      harness.snapshot.err
        == "pl: an API key is required. Please set OPENAI_API_KEY or configure api_key_cmd.\n")
    #expect(harness.snapshot.requests == 0)
  }

  @Test func lookupUsesTheHelperWithoutTouchingTheKeychain() async {
    let harness = NoKeychainHarness()
    #expect(
      await harness.run(
        ["fix", "input", "--provider", "openai"],
        config: "[providers.openai]\napi_key_cmd = 'fake-test-helper'") == 0)
    #expect(harness.snapshot.commands == ["fake-test-helper"])
    #expect(!harness.snapshot.err.contains("Keychain"))
    #expect(harness.keychainOperations == 0)
  }

  @Test func namedPresetOnAnotherOriginExplainsTheMissingSource() async {
    let harness = NoKeychainHarness()
    _ = await harness.run(
      ["fix", "input", "--provider", "openai"],
      config: "[providers.openai]\nbase_url = 'https://gateway.example/v1'",
      variables: ["OPENAI_API_KEY": "fake-test-key-env"])
    #expect(
      harness.snapshot.err.hasPrefix(
        "pl: this named preset has no key source on Linux. Use compatible for a custom origin.\n"))
  }

  @Test func credentialShapedFieldPointsToEnvironmentAndHelper() async {
    let harness = NoKeychainHarness()
    #expect(await harness.run(["fix", "input"], config: "api_key = 'fake-test-key'") == 78)
    #expect(
      harness.snapshot.err.hasSuffix(
        "pl: credential-shaped field in config.toml table root. Use environment variables or api_key_cmd.\n"
      ))
  }

  @Test func plainHTTPCheckCountsOnlyEnvironmentAndHelper() async {
    let config =
      "[providers.compatible]\nbase_url = 'http://gateway.example/v1'\nmodel = 'test-model'"
    let stored = NoKeychainHarness()
    #expect(await stored.run(["fix", "input", "--provider", "compatible"], config: config) == 0)
    #expect(stored.keychainOperations == 0 && stored.snapshot.requests == 1)
    let variable = NoKeychainHarness()
    #expect(
      await variable.run(
        ["fix", "input", "--provider", "compatible"], config: config,
        variables: ["PARLANCE_API_KEY": "fake-test-key-env"]) == 78)
    #expect(variable.snapshot.err.contains("refusing to send an API key over plain HTTP"))
    #expect(variable.snapshot.requests == 0)
  }
}
