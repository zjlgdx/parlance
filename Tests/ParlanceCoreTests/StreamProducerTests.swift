import Foundation
import Testing

@testable import ParlanceCore

/// #543: a stream's termination handler installed after its producer finished is kept and called
/// with `.cancelled` when the stream is released, so a completed answer read as aborted.
@Suite struct StreamProducerTests {
  @Test func handlerInstalledAfterFinishIsCalledAsCancelledOnRelease() async {
    let reasons = Reasons()
    do {
      let (stream, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
      continuation.yield(1)
      continuation.finish()
      continuation.onTermination = { reasons.append("\($0)") }
      for try await _ in stream {}
    } catch {}
    #expect(reasons.values.count == 1)
    #expect(reasons.values.first?.contains("cancelled") == true)
  }

  @Test func producerThatFinishesLeavesTheTokenUncancelledAfterRelease() async throws {
    // The old ordering cancelled the token in roughly 1 of 100 runs; 2000 runs miss it rarely.
    for _ in 0..<2000 {
      let cancellation = LLMCancellation()
      do {
        let (stream, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
        startProducer(continuation, cancellation: cancellation) {
          continuation.yield(1)
          continuation.finish()
        }
        var values: [Int] = []
        for try await value in stream { values.append(value) }
        #expect(values == [1])
      }
      #expect(!cancellation.isCancelled)
    }
  }

  @Test func consumerThatIsCancelledCancelsTheTokenAndTheProducer() async throws {
    let cancellation = LLMCancellation()
    let (stream, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
    let (ended, endedContinuation) = AsyncStream<Void>.makeStream()
    let (received, receivedContinuation) = AsyncStream<Void>.makeStream()
    let (idle, idleContinuation) = AsyncStream<Void>.makeStream()
    defer { idleContinuation.finish() }
    startProducer(continuation, cancellation: cancellation) {
      continuation.yield(1)
      for await _ in idle {}  // Ends when the producing task is cancelled.
      endedContinuation.finish()
    }
    let consumer = Task {
      for try await _ in stream { receivedContinuation.yield() }
    }
    try await bounded {
      for await _ in received { break }
      consumer.cancel()
      _ = await consumer.result
      for await _ in ended {}
    }
    #expect(cancellation.isCancelled)
  }

  // A token cancelled before the producer starts cancels the task once it is stored, even though
  // the stream itself is never terminated.
  @Test func alreadyCancelledTokenCancelsTheProducer() async throws {
    let cancellation = LLMCancellation()
    cancellation.cancel()
    let (stream, continuation) = AsyncThrowingStream<Int, any Error>.makeStream()
    let (ended, endedContinuation) = AsyncStream<Void>.makeStream()
    let (idle, idleContinuation) = AsyncStream<Void>.makeStream()
    defer { idleContinuation.finish() }
    startProducer(continuation, cancellation: cancellation) {
      for await _ in idle {}  // Ends when the producing task is cancelled.
      endedContinuation.finish()
      continuation.finish()
    }
    try await bounded {
      for await _ in ended {}
    }
    _ = stream
  }

}

private final class Reasons: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []
  var values: [String] { lock.withLock { stored } }
  func append(_ value: String) { lock.withLock { stored.append(value) } }
}
