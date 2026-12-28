import Foundation

enum Checks {
  nonisolated(unsafe) static var passed = 0
  nonisolated(unsafe) static var failures: [String] = []
}

func check(_ condition: Bool, _ label: String) {
  if condition {
    Checks.passed += 1
  } else {
    Checks.failures.append(label)
    print("FAIL  \(label)")
  }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
  let equal = actual == expected
  check(equal, label)
  if !equal {
    print("  expected: \(String(reflecting: expected))")
    print("  actual:   \(String(reflecting: actual))")
  }
}

private final class Box<T: Sendable>: @unchecked Sendable {
  var value: T?
}

/// What `operation` gives, and how long it took, for a check that is not itself async.
func waiting<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> (value: T, seconds: Double) {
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

func finishChecks() -> Never {
  if Checks.failures.isEmpty {
    print("memo-check: \(Checks.passed) checks passed")
    exit(0)
  }
  print("memo-check: \(Checks.failures.count) failed, \(Checks.passed) passed")
  exit(1)
}
