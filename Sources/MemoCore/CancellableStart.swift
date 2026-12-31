import Foundation

/// Starts callback-based work for the current task, unless the task is cancelled, and waits for its result. `start` begins
/// the work, hands its result to the function it is given exactly once, and returns what stops it.
///
/// `start` runs on `isolation`, which the wait for the result leaves free. A task that is cancelled only from that actor
/// is therefore never cancelled during `start`: either `start` is over before the cancellation begins, or it is not
/// called. That holds only while both calls below stay there too, so each is given it.
///
/// A cancellation from elsewhere takes turns with `start` under a lock. Once the `cancel()` that cancelled the task has
/// returned, `start` is not called any more, and work that has begun and not ended has been told to stop. A second
/// `cancel()` made meanwhile on another thread returns without waiting. `start` must not cancel its own task, which would
/// wait for itself.
///
/// Work told to stop may already have had its effect: a request that was handed over in time can still reach its server
/// after the cancellation.
public func startedUnlessCancelled<Value: Sendable>(
  isolation: isolated (any Actor)? = #isolation,
  _ start: (@escaping @Sendable (Result<Value, any Error>) -> Void) -> @Sendable () -> Void
) async throws -> Value {
  let gate = StartGate()
  return try await withTaskCancellationHandler(
    operation: {
      try await withCheckedThrowingContinuation(isolation: isolation) { continuation in
        if !gate.open({ start { continuation.resume(with: $0) } }) { continuation.resume(throwing: CancellationError()) }
      }
    }, onCancel: { gate.close() }, isolation: isolation)
}

private final class StartGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isClosed = false
  private var stop: (@Sendable () -> Void)?

  /// Calls `start` and returns true, or returns false when the gate is closed or the current task is cancelled.
  func open(_ start: () -> @Sendable () -> Void) -> Bool {
    lock.withLock {
      // A task counts as cancelled a moment before its cancellation handler runs.
      guard !isClosed, !Task.isCancelled else { return false }
      stop = start()
      return true
    }
  }

  func close() {
    let stop = lock.withLock {
      isClosed = true
      return self.stop
    }
    stop?()
  }
}
