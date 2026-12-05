import Foundation
import MemoCore

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.lock(); count += 1; lock.unlock() }
  var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class Box<T: Sendable>: @unchecked Sendable {
  var value: T?
}

private func waiting<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> (value: T, seconds: Double) {
  let box = Box<T>()
  let done = DispatchSemaphore(value: 0)
  let start = ContinuousClock.now
  Task.detached {
    box.value = await operation()
    done.signal()
  }
  done.wait()
  let elapsed = ContinuousClock.now - start
  return (box.value!, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
}

func checkFirstResult() {
  let fast = waiting { await firstResult(within: 5, fallback: { "fallback" }, work: { "work" }) }
  expectEqual(fast.value, "work", "work that finishes in time supplies the result")
  check(fast.seconds < 1, "a result that arrives in time does not wait for the limit")

  let finished = Counter()
  let stuck = waiting {
    await firstResult(
      within: 0.1, fallback: { "fallback" }, work: { Thread.sleep(forTimeInterval: 0.6); finished.increment(); return "work" })
  }
  expectEqual(stuck.value, "fallback", "work that overruns the limit gives way to the fallback")
  check(stuck.seconds < 0.5, "the caller is released at the limit, not when the stuck work ends")
  Thread.sleep(forTimeInterval: 0.8)
  expectEqual(finished.value, 1, "work that overruns the limit still ends without resuming the caller twice")

  let evaluated = Counter()
  _ = waiting { await firstResult(within: 0.1, fallback: { evaluated.increment(); return "fallback" }, work: { "work" }) }
  Thread.sleep(forTimeInterval: 0.3)
  expectEqual(evaluated.value, 0, "the fallback is not computed when the work wins")

  let converted = waiting { await CaptureText.markdown(html: "<p>a <b>b</b></p>", plain: "a b", within: 5) }
  expectEqual(converted.value, "a **b**", "a timed conversion returns the converted Markdown")
}
