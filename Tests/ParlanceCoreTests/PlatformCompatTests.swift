import ParlanceCore
import Testing

#if !canImport(Darwin)
  struct PlatformCompatTests {
    @Test func sharedAutoreleasepoolReturnsAndRethrows() {
      enum Failure: Error, Equatable { case expected }
      var calls = 0
      let value = ParlanceCore.autoreleasepool {
        calls += 1
        return 42
      }
      #expect(value == 42)
      #expect(calls == 1)
      #expect(throws: Failure.expected) {
        try ParlanceCore.autoreleasepool { throw Failure.expected }
      }
    }
  }
#endif
