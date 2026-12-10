import Foundation
import Testing

@testable import ParlanceCLI

struct ProxyEnvironmentTests {
  @Test(
    arguments: [
      // Every loopback host `BaseURLPolicy` accepts is added as itself, lowercased.
      ("http://127.0.0.1:8080/v1", nil, nil, "127.0.0.1"),
      ("http://LOCALHOST:11434/v1", nil, nil, "localhost"),
      ("http://127.255.0.7/v1", nil, nil, "127.255.0.7"),
      // The user's own exceptions stay, in the variable libcurl reads.
      ("http://127.0.0.1:1/v1", "example.internal", nil, "example.internal,127.0.0.1"),
      ("http://127.0.0.1:1/v1", nil, "example.internal", "example.internal,127.0.0.1"),
      ("http://127.0.0.1:1/v1", "", "example.internal", "example.internal,127.0.0.1"),
      // A non-empty lowercase value is the only one libcurl reads.
      ("http://127.0.0.1:1/v1", "127.0.0.6", "*", "127.0.0.6,127.0.0.1"),
      // Only the exact value `*` exempts every host; libcurl reads these as host lists.
      ("http://127.0.0.1:1/v1", " * ", nil, " * ,127.0.0.1"),
      ("http://127.0.0.1:1/v1", "*,localhost", nil, "*,localhost,127.0.0.1"),
    ] as [(String, String?, String?, String)])
  func addsTheLoopbackHost(
    _ url: String, _ lowercase: String?, _ uppercase: String?, _ expected: String
  ) throws {
    let url = try #require(URL(string: url))
    #expect(
      CLIProxyEnvironment.noProxy(adding: url, lowercase: lowercase, uppercase: uppercase)
        == expected)
  }

  @Test(
    arguments: [
      // `*` already exempts every host, whichever variable holds it.
      ("http://127.0.0.1:1/v1", "*", nil),
      ("http://127.0.0.1:1/v1", nil, "*"),
      ("http://127.0.0.1:1/v1", "", "*"),
      // The host is listed already.
      ("http://127.0.0.1:1/v1", "example.internal, 127.0.0.1 ", nil),
      ("http://localhost:1/v1", "LOCALHOST", nil),
      ("http://127.0.0.1:1/v1", nil, "127.0.0.1"),
      // Not loopback: proxy routing stays the user's.
      ("https://api.openai.com/v1", nil, nil),
      ("http://gateway.example/v1", "example.internal", nil),
      ("http://127.0.0.1.example.com/v1", nil, nil),
    ] as [(String, String?, String?)])
  func leavesTheEnvironmentAlone(_ url: String, _ lowercase: String?, _ uppercase: String?) throws {
    let url = try #require(URL(string: url))
    #expect(
      CLIProxyEnvironment.noProxy(adding: url, lowercase: lowercase, uppercase: uppercase) == nil)
  }

  /// A loopback host lands in the lowercase variable, which libcurl reads first, whichever
  /// variable held the user's value; nothing else is written.
  @Test(
    arguments: [
      ("http://127.0.0.1:8080/v1", [:], "127.0.0.1"),
      ("http://localhost:1/v1", ["NO_PROXY": "example.internal"], "example.internal,localhost"),
      ("http://127.0.0.1:1/v1", ["no_proxy": "example.internal"], "example.internal,127.0.0.1"),
      // A non-empty lowercase value wins over the uppercase one.
      ("http://127.0.0.1:1/v1", ["no_proxy": "127.0.0.6", "NO_PROXY": "*"], "127.0.0.6,127.0.0.1"),
    ] as [(String, [String: String], String)])
  func excludeLoopbackWritesLowercaseNoProxy(
    _ url: String, _ variables: [String: String], _ expected: String
  ) throws {
    let url = try #require(URL(string: url))
    var written: [String: String] = [:]
    CLIProxyEnvironment.excludeLoopback(
      url, read: { variables[$0] }, write: { written[$0] = $1 })
    #expect(written == ["no_proxy": expected])
  }

  @Test(
    arguments: [
      ("http://127.0.0.1:1/v1", ["no_proxy": "*"]),
      ("http://127.0.0.1:1/v1", ["NO_PROXY": "*"]),
      ("http://127.0.0.1:1/v1", ["no_proxy": "", "NO_PROXY": "*"]),
      ("http://127.0.0.1:1/v1", ["no_proxy": "*", "NO_PROXY": "example.internal"]),
      ("http://127.0.0.1:1/v1", ["no_proxy": "example.internal,127.0.0.1"]),
      ("http://localhost:1/v1", ["NO_PROXY": "localhost"]),
      ("https://api.openai.com/v1", [:]),
      ("http://gateway.example/v1", ["no_proxy": "example.internal"]),
    ] as [(String, [String: String])])
  func excludeLoopbackLeavesTheEnvironmentAlone(_ url: String, _ variables: [String: String])
    throws
  {
    let url = try #require(URL(string: url))
    var written: [String: String] = [:]
    CLIProxyEnvironment.excludeLoopback(
      url, read: { variables[$0] }, write: { written[$0] = $1 })
    #expect(written.isEmpty)
  }
}
