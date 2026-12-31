import Foundation

func checkBoat() {
  let tests = Process()
  tests.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  tests.arguments = ["python3", "-I", repoRoot.appending(path: "tests/boat/test_boat.py").path]
  tests.standardInput = FileHandle.nullDevice
  do {
    try tests.run()
    tests.waitUntilExit()
    check(tests.terminationStatus == 0, "Boat offline tests pass")
  } catch {
    check(false, "cannot run Boat offline tests: \(error)")
  }
}
