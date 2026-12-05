import MemoCore

private func down(_ time: Double, _ key: Modifier = .shift, alongside: Set<Modifier> = []) -> KeyInput {
  .modifierDown(key, at: time, alongside: alongside)
}
private func up(_ time: Double, _ key: Modifier = .shift) -> KeyInput { .modifierUp(key, at: time) }
private func other(_ time: Double) -> KeyInput { .otherInput(at: time) }

private func fired(_ inputs: [KeyInput], detector: DoubleTapDetector = DoubleTapDetector()) -> [Bool] {
  var detector = detector
  return inputs.map { detector.feed($0) }
}

func checkDoubleTap() {
  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.3)]),
    [false, false, false, true],
    "double tap fires on the second release only")

  expectEqual(
    fired([down(0), up(0.25), down(0.6), up(0.85)]),
    [false, false, false, true],
    "hold and gap exactly at the limits still count")

  expectEqual(
    fired([down(0), up(0.5), down(0.6), up(0.7)]),
    [false, false, false, false],
    "slow first hold never fires")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.6)]),
    [false, false, false, false],
    "slow second hold never fires")

  expectEqual(
    fired([down(0), up(0.1), down(0.6), up(0.7)]),
    [false, false, false, false],
    "gap longer than maxGap never fires")

  expectEqual(
    fired([down(0), up(0.1), down(0.6), up(0.7), down(0.8), up(0.9)]),
    [false, false, false, false, false, true],
    "after a too-late second tap, that tap counts as the first of a new pair")

  expectEqual(
    fired([down(0), other(0.05), up(0.1), down(0.2), other(0.25), up(0.3)]),
    [false, false, false, false, false, false],
    "typing Shift+A twice never fires")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), other(0.22), up(0.3)]),
    [false, false, false, false, false],
    "a key pressed while the second Shift is held cancels it")

  expectEqual(
    fired([down(0), up(0.1), other(0.15), down(0.2), up(0.3)]),
    [false, false, false, false, false],
    "a key between the two taps cancels the pair")

  expectEqual(
    fired([down(0), other(0.05), up(0.1), down(0.2), other(0.25), up(0.3)]),
    [false, false, false, false, false, false],
    "Shift+click twice never fires")

  expectEqual(
    fired([down(0), other(0.05), other(0.08), other(0.12), up(0.2), down(0.3), up(0.4)]),
    [false, false, false, false, false, false, false],
    "Shift+drag to extend a selection, then one Shift tap, never fires")

  let scrollBurst = { (start: Double) -> [KeyInput] in (1...12).map { other(start + Double($0) * 0.01) } }
  let shiftScroll: [KeyInput] = [down(0)] + scrollBurst(0) + [up(0.2), down(0.3)] + scrollBurst(0.3) + [up(0.45)]
  expectEqual(
    fired(shiftScroll), Array(repeating: false, count: shiftScroll.count), "Shift+scroll twice never fires")

  expectEqual(
    fired([down(0), up(0.1), other(0.15), down(0.2), up(0.3)]),
    [false, false, false, false, false],
    "a click between the two taps cancels the pair")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.3), other(0.31), down(0.4), up(0.5)]),
    [false, false, false, true, false, false, false],
    "input after a fired double tap starts over")

  expectEqual(
    fired([down(0, alongside: [.command]), up(0.1), down(0.2, alongside: [.command]), up(0.3)]),
    [false, false, false, false],
    "Command held through both Shift taps never fires")

  expectEqual(
    fired([down(0, alongside: [.control]), up(0.1), down(0.2, alongside: [.control]), up(0.3)]),
    [false, false, false, false],
    "Control held through both Shift taps never fires")

  expectEqual(
    fired([down(0), up(0.1), down(0.2, alongside: [.command]), up(0.3)]),
    [false, false, false, false],
    "Command held on the second Shift tap only never fires")

  expectEqual(
    fired([down(0, alongside: [.control]), up(0.1), down(0.2), up(0.3)]),
    [false, false, false, false],
    "Control held on the first Shift tap only never fires")

  expectEqual(
    fired([down(0, alongside: [.option]), up(0.1), down(0.2, alongside: [.option]), up(0.3)]),
    [false, false, false, false],
    "Option held through both Shift taps never fires")

  expectEqual(
    fired([down(0, alongside: [.command]), up(0.1), down(0.5), up(0.6), down(0.7), up(0.8)]),
    [false, false, false, false, false, true],
    "after Command is released, a clean double tap fires again")

  expectEqual(
    fired(
      [down(0, .command, alongside: [.shift]), up(0.1, .command), down(0.2, .command, alongside: [.shift]), up(0.3, .command)],
      detector: DoubleTapDetector(modifier: .command)),
    [false, false, false, false],
    "a Command detector ignores taps made with Shift held")

  expectEqual(
    fired([down(0), up(0.1), down(0.2, .command), up(0.25, .command), down(0.3), up(0.4)]),
    [false, false, false, false, false, false],
    "a different modifier going down between taps cancels the pair")

  expectEqual(
    fired([down(0), up(0.1), up(0.15, .option), down(0.2), up(0.3)]),
    [false, false, false, false, true],
    "releasing an unrelated modifier does not cancel the pair")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.3), down(0.4), up(0.5), down(0.6), up(0.7)]),
    [false, false, false, true, false, false, false, true],
    "a third tap starts over, and the fourth completes a new pair")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.3), up(0.35)]),
    [false, false, false, true, false],
    "a stray release after firing does not fire again")

  expectEqual(
    fired([down(0), up(0.1), down(0.2), up(0.3)], detector: DoubleTapDetector(modifier: .option)),
    [false, false, false, false],
    "taps of another modifier are ignored by an option detector")

  expectEqual(
    fired(
      [down(0, .option), up(0.1, .option), down(0.2, .option), up(0.3, .option)],
      detector: DoubleTapDetector(modifier: .option)),
    [false, false, false, true],
    "an option detector fires on option taps")

  expectEqual(
    fired([down(0), up(0.4), down(0.5), up(0.8)], detector: DoubleTapDetector(maxHold: 0.5, maxGap: 0.5)),
    [false, false, false, true],
    "custom maxHold and maxGap are honored")
}
