import Foundation

#if !canImport(Darwin)
  /// Linux has no Objective-C autorelease pools; Foundation there frees objects by reference
  /// counting alone, so the pool is just the body.
  package func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
  }
#endif

#if !canImport(os)
  /// Stand-in for `os.OSAllocatedUnfairLock` where the `os` module is missing (Linux).
  /// The signatures copy Apple's declarations, so code that compiles against this
  /// type also compiles on macOS, where the real lock is used instead.
  package struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private final class Storage {
      let lock = NSLock()
      var state: State
      init(_ state: State) { self.state = state }
    }

    private let storage: Storage

    package init(initialState: State) where State: Sendable {
      storage = Storage(initialState)
    }

    package func withLock<R: Sendable>(_ body: @Sendable (inout State) throws -> R) rethrows -> R {
      storage.lock.lock()
      defer { storage.lock.unlock() }
      return try body(&storage.state)
    }

    package func withLockIfAvailable<R: Sendable>(
      _ body: @Sendable (inout State) throws -> R
    ) rethrows -> R? {
      guard storage.lock.try() else { return nil }
      defer { storage.lock.unlock() }
      return try body(&storage.state)
    }
  }
#endif

#if !canImport(Security)
  /// Security's `errSecParam`, so `MemoryKeychain` rejects an empty secret with the same
  /// `.other` code as `KeychainStore` on macOS.
  package let errSecParam: Int32 = -50
#endif

/// Regular-expression search with Character semantics on every platform. Darwin's
/// `range(of:options: .regularExpression)` already matches by Character, as Swift `Regex` does;
/// swift-corelibs-foundation matches by code point, which splits a letter from its combining
/// marks, decomposed Hangul and "\r\n", so Linux uses `Regex`. Replacements keep
/// `replacingOccurrences(of:with:options:)`, whose results already agree across platforms while
/// `Regex` replacement does not.
package enum TextRegex {
  /// Nil when nothing matches or the pattern does not compile.
  package static func firstRange(of pattern: String, in text: String) -> Range<String.Index>? {
    #if canImport(Darwin)
      text.range(of: pattern, options: .regularExpression)
    #else
      (try? Regex(pattern)).flatMap { text.firstRange(of: $0) }
    #endif
  }

  /// The `String` range of an `NSRegularExpression` match. ICU matches code points, so a match
  /// can end between a letter and its combining mark. Darwin's `Range(_:in:)` then returns
  /// indices at those UTF-16 offsets; swift-corelibs-foundation returns nil. Elsewhere the same
  /// indices are built from the offsets, so both platforms slice the match identically.
  package static func range(_ range: NSRange, in text: String) -> Range<String.Index> {
    #if canImport(Darwin)
      return Range(range, in: text)!
    #else
      let lower = String.Index(utf16Offset: range.lowerBound, in: text)
      let upper = String.Index(utf16Offset: range.upperBound, in: text)
      return lower..<upper
    #endif
  }
}
