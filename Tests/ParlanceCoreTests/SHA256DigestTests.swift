import Foundation
import Testing

@testable import ParlanceCore

#if canImport(CryptoKit)
  import CryptoKit
#endif

struct SHA256DigestTests {
  private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  @Test func nistShortMessageVectors() {
    let vectors: [(String, String)] = [
      ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
      ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
      (
        "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
      ),
      (
        "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
        "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
      ),
    ]
    for (message, digest) in vectors {
      #expect(hex(SHA256Digest.hash(Array(message.utf8))) == digest, "\(message.utf8.count) bytes")
    }
  }

  @Test func millionAs() {
    #expect(
      hex(SHA256Digest.hash(repeatElement(UInt8(ascii: "a"), count: 1_000_000)))
        == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
  }

  /// Every padding boundary (55, 56, 63, 64 bytes and their multiples) falls inside 0..<300.
  @Test func paddingBoundaryLengthsHashToDistinct32Bytes() {
    let digests = (0..<300).map { SHA256Digest.hash([UInt8](repeating: 0x61, count: $0)) }
    #expect(digests.allSatisfy { $0.count == 32 })
    #expect(Set(digests.map(hex)).count == digests.count)
  }

  #if canImport(CryptoKit)
    @Test func matchesCryptoKitOnRandomInputs() {
      var generator = SystemRandomNumberGenerator()
      for _ in 0..<1_000 {
        let bytes = (0..<Int.random(in: 0..<300, using: &generator)).map { _ in
          UInt8.random(in: 0...255, using: &generator)
        }
        #expect(SHA256Digest.hash(bytes) == Array(SHA256.hash(data: Data(bytes))), "\(bytes)")
      }
    }
  #endif
}
