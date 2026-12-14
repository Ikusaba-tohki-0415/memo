import MemoCore

func checkKeyGestureExamples() {
  expectEqual(Modifier.captureChoices.contains(.command), false, "Command is not offered as the capture modifier")
  let text = "{\"keyCode\":56,\"flags\":131330,\"t\":5}\nnot an event\n{\"keyCode\":60,\"flags\":131334,\"t\":6}\n"
  expectEqual(RecordedKey.parse(text).map(\.keyCode), [56, 60], "a keylog file reads one event per line and skips the rest")
}
