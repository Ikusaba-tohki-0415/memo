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

func finishChecks() -> Never {
  if Checks.failures.isEmpty {
    print("memo-check: \(Checks.passed) checks passed")
    exit(0)
  }
  print("memo-check: \(Checks.failures.count) failed, \(Checks.passed) passed")
  exit(1)
}
