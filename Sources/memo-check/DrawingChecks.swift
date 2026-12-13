import CoreGraphics
import Foundation
import MemoCore

private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

@MainActor
func checkDrawing() {
  let root = FileManager.default.temporaryDirectory.appending(path: "memo-check-drawing-\(getpid())")
  defer { try? FileManager.default.removeItem(at: root) }
  checkDrawingNote(in: scratch(root, "note"))
}

/// What Save does with a finished drawing: its picture becomes a file beside the notes file and a note of its own.
@MainActor
private func checkDrawingNote(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("## Work\n- [ ] first\n\n## Ideas\n- [ ] second\n", to: url)
  let store = BoardStore(fileURL: url)
  let work = store.board.sections[1].id

  var editor = DrawingEditor()
  editor.choose(.rectangle)
  editor.pointerDown(at: point(10, 10))
  editor.pointerUp(at: point(210, 110))
  guard let png = DrawingRenderer.pngData(of: editor.shapes) else { return check(false, "a drawn box has a picture to save") }
  let when = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 15, minute: 30, second: 12))!
  let saved = store.attachments.addAll([.image(png, title: "Drawing", at: when)])
  expectEqual(saved.added.map(\.name), ["Drawing-2026-11-18-153012.png"], "a drawing is saved under a name that says when")
  expectEqual(try? Data(contentsOf: store.attachments.url.appending(path: "Drawing-2026-11-18-153012.png")), png, "the file in the folder is the picture")

  let id = store.addNote(referencing: saved.added, to: work)
  expectEqual(id.flatMap { store.board.note($0)?.text }, "![](attachments/Drawing-2026-11-18-153012.png)", "the note holds the reference and no other text")
  expectEqual(store.board.sections[1].notes.map(\.text), ["first", "![](attachments/Drawing-2026-11-18-153012.png)"], "it lands at the end of the section the panel is aiming at")
  expectEqual(store.board.sections[2].notes.map(\.text), ["second"], "and no other section changes")
  store.flush()
  check(read(url)?.contains("- [ ] ![](attachments/Drawing-2026-11-18-153012.png)\n") == true, "the notes file holds the note")

  let again = store.attachments.addAll([.image(png, title: "Drawing", at: when)])
  expectEqual(again.added.map(\.name), ["Drawing-2026-11-18-153012-2.png"], "a second drawing in the same second gets its own file")
  let added = store.addNote(referencing: again.added, to: SectionID())
  check(added.flatMap { store.board.note($0) } != nil && store.board.sections.last?.notes.last?.id == added, "a section that is gone sends the note to the last one, as a capture does")

  store.undo()
  check(store.board.sections.last?.notes.map(\.text) == ["second"], "undo takes the note out in one step")
  check(FileManager.default.fileExists(atPath: store.attachments.url.appending(path: "Drawing-2026-11-18-153012-2.png").path), "and leaves its picture in the folder")

  let before = store.board
  check(store.addNote(referencing: [], to: work) == nil && store.board == before, "nothing to reference adds no note")
}
