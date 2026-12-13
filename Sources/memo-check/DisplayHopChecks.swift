import CoreGraphics
import MemoCore

func checkDisplayHop() {
  let laptop = CGRect(x: 0, y: 0, width: 1512, height: 944)
  let monitor = CGRect(x: 1512, y: 0, width: 2560, height: 1415)
  // 340 x 560, 24 pt from the right and top edges: where the panel opens the first time.
  let topRight = CGRect(x: 1148, y: 360, width: 340, height: 560)

  expectEqual(DisplayHop.frame(of: topRight, among: [laptop]), nil, "with one display the panel has nowhere to go")
  expectEqual(DisplayHop.frame(of: topRight, among: []), nil, "with no display the panel has nowhere to go")

  let onMonitor = DisplayHop.frame(of: topRight, among: [laptop, monitor])
  expectEqual(onMonitor, CGRect(x: 3708, y: 831, width: 340, height: 560),
    "a panel 24 pt from the laptop's right and top edges lands 24 pt from the monitor's right and top edges")
  expectEqual(onMonitor.flatMap { DisplayHop.frame(of: $0, among: [laptop, monitor]) }, topRight, "moving there and back returns the panel to where it was")
  let nearLeft = CGRect(x: 40, y: 100, width: 340, height: 560)
  expectEqual(DisplayHop.frame(of: nearLeft, among: [laptop, monitor]), CGRect(x: 1552, y: 100, width: 340, height: 560),
    "a panel nearer the left and bottom edges keeps its distance from those edges")

  let (a, b, c) = (CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800), CGRect(x: 2000, y: 0, width: 1000, height: 800))
  let onA = CGRect(x: 10, y: 380, width: 300, height: 400)
  let onB = DisplayHop.frame(of: onA, among: [b, a, c])
  expectEqual(onB, CGRect(x: 1010, y: 380, width: 300, height: 400), "with three displays the panel moves to the one on the right, in any order the displays are listed")
  let onC = onB.flatMap { DisplayHop.frame(of: $0, among: [b, a, c]) }
  expectEqual(onC, CGRect(x: 2010, y: 380, width: 300, height: 400), "and from there to the next one on the right")
  expectEqual(onC.flatMap { DisplayHop.frame(of: $0, among: [b, a, c]) }, onA, "and from the rightmost display back to the leftmost")

  let above = CGRect(x: -524, y: 944, width: 2560, height: 1415)
  expectEqual(DisplayHop.frame(of: topRight, among: [laptop, above]), CGRect(x: 1672, y: 1775, width: 340, height: 560),
    "with the monitor above the laptop the panel still moves to the monitor's same corner")

  let big = CGRect(x: 1600, y: 100, width: 2000, height: 1200)
  let shrunk = DisplayHop.frame(of: big, among: [laptop, monitor])
  expectEqual(shrunk, laptop, "a panel bigger than the next display shrinks to fill it")
  let narrow = CGRect(x: 0, y: 944, width: 1512, height: 200)
  let floored = DisplayHop.frame(of: topRight, among: [laptop, narrow])
  expectEqual(floored.map(\.size), CGSize(width: 340, height: 320), "but never below the panel's smallest size of 280 x 320")
  expectEqual(floored.map(\.maxY), narrow.maxY, "and a display too short for that keeps the panel's top edge on screen")

  let mostlyOnLaptop = CGRect(x: 1300, y: 360, width: 340, height: 560)
  check(DisplayHop.frame(of: mostlyOnLaptop, among: [laptop, monitor]).map(monitor.contains) == true,
    "a panel across two displays counts as on the one it overlaps more and moves to the other")
  let mostlyOnMonitor = CGRect(x: 1400, y: 360, width: 340, height: 560)
  check(DisplayHop.frame(of: mostlyOnMonitor, among: [laptop, monitor]).map(laptop.contains) == true,
    "and the same the other way round")
  let offScreen = CGRect(x: -20000, y: -20000, width: 340, height: 560)
  check(DisplayHop.frame(of: offScreen, among: [laptop, monitor]).map(monitor.contains) == true,
    "a panel on no display counts as on the nearest one")
}
