import Foundation

/// Runs `work` on its own thread and returns its result, or `fallback()` if `seconds` pass first.
/// Work that overruns keeps its thread and its result is dropped, so stuck work never holds the caller.
public func firstResult<T: Sendable>(
  within seconds: TimeInterval, fallback: @escaping @Sendable () -> T, work: @escaping @Sendable () -> T
) async -> T {
  await withCheckedContinuation { continuation in
    let slot = Slot(continuation)
    Thread.detachNewThread {
      let result = work()
      slot.take()?.resume(returning: result)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
      guard let waiting = slot.take() else { return }
      waiting.resume(returning: fallback())
    }
  }
}

private final class Slot<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T, Never>?

  init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

  func take() -> CheckedContinuation<T, Never>? {
    lock.lock()
    defer { lock.unlock() }
    let taken = continuation
    continuation = nil
    return taken
  }
}
