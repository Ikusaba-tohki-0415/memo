import Foundation
import MemoCore

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.lock(); count += 1; lock.unlock() }
  var value: Int { lock.lock(); defer { lock.unlock() }; return count }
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
