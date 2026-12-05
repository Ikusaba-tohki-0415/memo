import CoreGraphics
import Foundation
import MemoCore

private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

/// Presses at `from`, moves through `via` and lets go at `to`, the way a window forwards a drag.
private func drag(_ editor: inout DrawingEditor, from: CGPoint, via: [CGPoint] = [], to: CGPoint) {
  editor.pointerDown(at: from)
  for step in via { editor.pointerDragged(to: step) }
  editor.pointerUp(at: to)
}

private func drawn(_ tool: DrawingTool, from: CGPoint, to: CGPoint, color: DrawingColor = .ink) -> DrawingEditor {
  var editor = DrawingEditor()
  editor.color = color
  editor.choose(tool)
  drag(&editor, from: from, to: to)
  return editor
}

private func kinds(_ editor: DrawingEditor) -> [DrawingShape.Kind] { editor.shapes.map(\.kind) }

@MainActor
func checkDrawing() {
  let root = FileManager.default.temporaryDirectory.appending(path: "memo-check-drawing-\(getpid())")
  defer { try? FileManager.default.removeItem(at: root) }
  checkDrawingNote(in: scratch(root, "note"))
  checkDrawingTools()
  checkDrawingSelection()
  checkDrawingHistory()
  checkGestureEndedBySave()
  checkDrawingGeometry()
}

private func checkDrawingTools() {
  var editor = DrawingEditor()
  expectEqual(editor.tool, .pen, "the pen is in hand when a drawing opens")
  check(editor.isEmpty && !editor.canUndo && !editor.canRedo, "a new drawing is empty and has nothing to undo")

  editor.choose(.rectangle)
  editor.pointerDown(at: point(10, 20))
  editor.pointerDragged(to: point(110, 70))
  check(editor.isEmpty, "a shape being drawn is not part of the drawing until the pointer lets go")
  expectEqual(editor.draft?.kind, .rectangle(CGRect(x: 10, y: 20, width: 100, height: 50)), "the draft follows the pointer")
  expectEqual(editor.visibleShapes.count, 1, "the canvas shows the draft")
  editor.pointerUp(at: point(110, 70))
  expectEqual(kinds(editor), [.rectangle(CGRect(x: 10, y: 20, width: 100, height: 50))], "dragging with the rectangle tool adds that box")
  check(editor.draft == nil && editor.canUndo, "the draft is gone and the shape is one undo step")

  expectEqual(
    kinds(drawn(.rectangle, from: point(110, 70), to: point(10, 20))),
    [.rectangle(CGRect(x: 10, y: 20, width: 100, height: 50))],
    "a box dragged up and to the left is the same box")

  expectEqual(
    kinds(drawn(.ellipse, from: point(50, 40), to: point(10, 10))),
    [.ellipse(CGRect(x: 10, y: 10, width: 40, height: 30))],
    "the ellipse tool takes the box between the corners")

  expectEqual(
    kinds(drawn(.line, from: point(5, 5), to: point(95, 45))), [.line(from: point(5, 5), to: point(95, 45))],
    "the line tool keeps its two ends in the order they were dragged")
  expectEqual(
    kinds(drawn(.arrow, from: point(95, 45), to: point(5, 5))), [.arrow(from: point(95, 45), to: point(5, 5))],
    "the arrow points where the pointer let go")

  expectEqual(drawn(.rectangle, from: point(0, 0), to: point(30, 30), color: .blue).shapes.first?.color, .blue, "a shape takes the color in hand")
  var recolored = drawn(.line, from: point(0, 0), to: point(30, 30), color: .red)
  recolored.color = .green
  drag(&recolored, from: point(0, 50), to: point(30, 80))
  expectEqual(recolored.shapes.map(\.color), [.red, .green], "changing the color leaves the shapes already drawn alone")

  for tool in [DrawingTool.rectangle, .ellipse, .line, .arrow] {
    let click = drawn(tool, from: point(40, 40), to: point(41, 41))
    check(click.isEmpty && !click.canUndo, "a click with the \(tool) tool that barely moves adds nothing and no undo step")
  }

  var pen = DrawingEditor()
  drag(&pen, from: point(0, 0), via: [point(0.4, 0.4), point(10, 0), point(10.5, 0.2), point(20, 10)], to: point(20, 10))
  expectEqual(kinds(pen), [.stroke([point(0, 0), point(10, 0), point(20, 10)])], "the pen keeps the points that moved at least a step and drops the ones a hair apart")

  var dot = DrawingEditor()
  drag(&dot, from: point(30, 30), to: point(30, 30))
  expectEqual(kinds(dot), [.stroke([point(30, 30)])], "a click with the pen leaves a dot")

  var abandoned = DrawingEditor()
  abandoned.choose(.line)
  abandoned.pointerDown(at: point(0, 0))
  abandoned.pointerDragged(to: point(50, 50))
  abandoned.choose(.rectangle)
  abandoned.pointerUp(at: point(80, 80))
  check(abandoned.isEmpty && abandoned.draft == nil && !abandoned.canUndo, "picking a tool in the middle of a drag drops the shape being drawn")

  var text = DrawingEditor()
  text.choose(.text)
  text.color = .purple
  text.pointerDown(at: point(5, 5))
  text.pointerUp(at: point(5, 5))
  check(text.isEmpty, "a click with the text tool adds nothing until text is typed")
  text.addText("\n  Sign in\nwith email \n", at: point(40, 60))
  expectEqual(kinds(text), [.text("  Sign in\nwith email", at: point(40, 60))], "text keeps its lines and the spaces that start it, and loses blank lines and space at its ends")
  expectEqual(text.shapes.first?.color, .purple, "text takes the color in hand")
  text.addText(" \n ", at: point(0, 0))
  expectEqual(text.shapes.count, 1, "blank text adds nothing")
  text.addText("one\r\ntwo\rthree", at: point(0, 100))
  expectEqual(text.shapes.last?.kind, .text("one\ntwo\nthree", at: point(0, 100)), "Windows and old Mac line endings become newlines, so pasted text keeps its lines")
}

private func checkDrawingSelection() {
  var editor = DrawingEditor()
  editor.choose(.rectangle)
  drag(&editor, from: point(100, 100), to: point(200, 180))
  editor.choose(.line)
  drag(&editor, from: point(0, 300), to: point(100, 300))
  editor.choose(.select)
  let (box, line) = (editor.shapes[0].id, editor.shapes[1].id)

  editor.pointerDown(at: point(100, 140))
  editor.pointerUp(at: point(100, 140))
  expectEqual(editor.selection, box, "the select tool picks the shape under the pointer")
  check(editor.canUndo && editor.shapes.count == 2, "picking a shape changes nothing")
  var undoSteps = 0
  var probe = editor
  while probe.canUndo { probe.undo(); undoSteps += 1 }
  expectEqual(undoSteps, 2, "picking a shape without moving it is not an undo step")

  editor.pointerDown(at: point(150, 140))
  editor.pointerUp(at: point(150, 140))
  check(editor.selection == nil, "a click inside an empty box picks nothing, since only its outline counts")
  editor.pointerDown(at: point(50, 350))
  check(editor.selection == nil, "a click on empty canvas clears the selection")
  editor.pointerUp(at: point(50, 350))

  editor.pointerDown(at: point(50, 303))
  editor.pointerUp(at: point(50, 303))
  expectEqual(editor.selection, line, "a click a few points from a line still picks it")
  editor.pointerDown(at: point(50, 312))
  editor.pointerUp(at: point(50, 312))
  check(editor.selection == nil, "a click far from every line picks nothing")

  editor.pointerDown(at: point(100, 140))
  editor.pointerDragged(to: point(130, 150))
  expectEqual(editor.selected?.kind, .rectangle(CGRect(x: 130, y: 110, width: 100, height: 80)), "dragging a picked shape moves it with the pointer")
  editor.pointerDragged(to: point(110, 150))
  expectEqual(editor.selected?.kind, .rectangle(CGRect(x: 110, y: 110, width: 100, height: 80)), "the move follows the pointer from where it was picked, not step by step")
  editor.pointerUp(at: point(110, 150))
  expectEqual(editor.shapes[0].kind, .rectangle(CGRect(x: 110, y: 110, width: 100, height: 80)), "the shape stays where the pointer let go")
  editor.undo()
  expectEqual(editor.shapes.map(\.kind), [.rectangle(CGRect(x: 100, y: 100, width: 100, height: 80)), .line(from: point(0, 300), to: point(100, 300))], "a whole drag is a single undo step, and only the move is undone")
  editor.redo()
  expectEqual(editor.shapes.map(\.kind), [.rectangle(CGRect(x: 110, y: 110, width: 100, height: 80)), .line(from: point(0, 300), to: point(100, 300))], "redo moves it again")

  editor.pointerDown(at: point(110, 150))
  editor.pointerDragged(to: point(400, 400))
  editor.choose(.pen)
  editor.pointerUp(at: point(400, 400))
  expectEqual(editor.shapes[0].kind, .rectangle(CGRect(x: 110, y: 110, width: 100, height: 80)), "picking another tool in the middle of a move puts the shape back")
  check(editor.selection == nil, "a drawing tool clears the selection")

  var overlap = DrawingEditor()
  overlap.choose(.rectangle)
  drag(&overlap, from: point(0, 0), to: point(100, 100))
  overlap.choose(.rectangle)
  drag(&overlap, from: point(0, 0), to: point(100, 100))
  overlap.choose(.select)
  overlap.pointerDown(at: point(0, 0))
  overlap.pointerUp(at: point(0, 0))
  expectEqual(overlap.selection, overlap.shapes[1].id, "the shape drawn last is on top, so it is the one picked")

  var deleting = DrawingEditor()
  deleting.choose(.line)
  for y in [10, 60, 110] as [CGFloat] { drag(&deleting, from: point(0, y), to: point(100, y)) }
  let ids = deleting.shapes.map(\.id)
  deleting.choose(.select)
  deleting.deleteSelection()
  expectEqual(deleting.shapes.count, 3, "delete with nothing picked removes nothing")
  deleting.pointerDown(at: point(50, 60))
  deleting.pointerUp(at: point(50, 60))
  deleting.deleteSelection()
  expectEqual(deleting.shapes.map(\.id), [ids[0], ids[2]], "delete removes the picked shape")
  check(deleting.selection == nil, "nothing is picked after a delete")
  deleting.undo()
  expectEqual(deleting.shapes.map(\.id), ids, "undo brings it back in its place in the stack")
  deleting.redo()
  expectEqual(deleting.shapes.map(\.id), [ids[0], ids[2]], "redo deletes it again")

  var text = DrawingEditor()
  text.choose(.text)
  text.addText("Hello", at: point(100, 100))
  text.choose(.select)
  text.pointerDown(at: point(110, 110))
  text.pointerDragged(to: point(160, 140))
  text.pointerUp(at: point(160, 140))
  expectEqual(kinds(text), [.text("Hello", at: point(150, 130))], "text is picked anywhere in its box and moves like any shape")
}

/// Save pressed in the middle of a drag: the gesture ends where the pointer is, as letting go there would.
private func checkGestureEndedBySave() {
  var editor = DrawingEditor()
  editor.choose(.pen)
  editor.pointerDown(at: CGPoint(x: 10, y: 10))
  editor.pointerDragged(to: CGPoint(x: 60, y: 40))
  editor.endGesture()
  check(editor.shapes.count == 1 && editor.draft == nil && editor.canUndo, "a stroke still being drawn when Save is pressed is part of the drawing, and one undo step")
  editor.choose(.select)
  editor.pointerDown(at: CGPoint(x: 35, y: 25))
  editor.pointerDragged(to: CGPoint(x: 135, y: 25))
  editor.endGesture()
  check(editor.canUndo && editor.canRedo == false, "a move under way when Save is pressed ends as a move")
  editor.undo()
  check(editor.shapes.count == 1 && editor.canUndo, "and one undo takes the move back, keeping the stroke")
}

private func checkDrawingHistory() {
  var editor = DrawingEditor()
  editor.undo()
  editor.redo()
  check(editor.isEmpty, "undo and redo on a new drawing do nothing")

  editor.choose(.rectangle)
  drag(&editor, from: point(0, 0), to: point(50, 50))
  editor.choose(.line)
  drag(&editor, from: point(0, 0), to: point(80, 80))
  editor.choose(.text)
  editor.addText("a", at: point(10, 10))
  expectEqual(editor.shapes.count, 3, "three edits make three shapes")
  editor.undo()
  editor.undo()
  expectEqual(kinds(editor), [.rectangle(CGRect(x: 0, y: 0, width: 50, height: 50))], "undo takes the latest edits back one at a time")
  check(editor.canRedo, "an undone edit can be redone")
  editor.redo()
  expectEqual(editor.shapes.count, 2, "redo puts the next one back")
  editor.choose(.arrow)
  drag(&editor, from: point(0, 0), to: point(20, 20))
  check(!editor.canRedo, "a new edit ends the redo history")
  editor.redo()
  expectEqual(editor.shapes.count, 3, "redo after a new edit does nothing")
  while editor.canUndo { editor.undo() }
  check(editor.isEmpty, "undo goes all the way back to a blank canvas")
  while editor.canRedo { editor.redo() }
  expectEqual(editor.shapes.count, 3, "and redo all the way forward")

  var mid = DrawingEditor()
  mid.choose(.rectangle)
  drag(&mid, from: point(0, 0), to: point(50, 50))
  mid.pointerDown(at: point(60, 60))
  mid.pointerDragged(to: point(90, 90))
  mid.undo()
  check(mid.shapes.count == 1 && mid.draft != nil, "undo is ignored while a shape is being drawn")
  mid.pointerUp(at: point(90, 90))
  expectEqual(mid.shapes.count, 2, "the shape is still drawn after an ignored undo")
}

private func checkDrawingGeometry() {
  let stroke = DrawingShape(kind: .stroke([point(10, 10), point(30, 50)]))
  let strokeBox = stroke.bounds
  check(
    abs(strokeBox.minX - 8.5) < 0.001 && abs(strokeBox.minY - 8.5) < 0.001 && abs(strokeBox.width - 23) < 0.001 && abs(strokeBox.height - 43) < 0.001,
    "a stroke's bounds reach half a line width past its points")

  let arrow = DrawingShape(kind: .arrow(from: point(0, 100), to: point(100, 100)))
  check(arrow.bounds.minY < 90 && arrow.bounds.maxY > 110 && arrow.bounds.maxX > 100, "an arrow's bounds hold its head")

  let rect = DrawingShape(kind: .rectangle(CGRect(x: 10, y: 10, width: 100, height: 60)))
  check(rect.distance(to: point(10, 40)) == 0, "a point on an outline is at distance zero")
  check(rect.distance(to: point(60, 40)) > 25, "the middle of a box is far from its outline")
  check(abs(rect.distance(to: point(10, 100)) - 28.5) < 0.001, "outside a box, the distance is to its nearest edge less half a line")
  let circle = DrawingShape(kind: .ellipse(CGRect(x: 0, y: 0, width: 100, height: 100)))
  check(circle.distance(to: point(100, 50)) == 0, "the edge of an ellipse is on its outline")
  check(circle.distance(to: point(50, 50)) > 40, "the middle of an ellipse is far from its outline")
  check(circle.distance(to: point(2, 2)) > 10, "a corner of an ellipse's box is off its outline")

  let word = DrawingShape(kind: .text("Hello", at: point(100, 100)))
  let size = DrawingText.size(of: "Hello")
  check(size.width > 20 && size.width < 100 && size.height >= DrawingStyle.fontSize, "text has a size of its own")
  expectEqual(word.bounds, CGRect(origin: point(100, 100), size: size), "text bounds start at its anchor")
  check(word.distance(to: point(100 + size.width / 2, 100 + size.height / 2)) == 0, "a point inside text is on it")
  check(word.distance(to: point(100 + size.width + 50, 100)) > 40, "a point beside text is not")
  let two = DrawingText.size(of: "Hello\nHello")
  check(abs(two.height - 2 * size.height) < 0.001 && abs(two.width - size.width) < 0.001, "a second line adds one line of height and no width")

  expectEqual(
    stroke.translated(by: CGVector(dx: 5, dy: -5)).kind, .stroke([point(15, 5), point(35, 45)]), "translating a stroke moves every point")
  expectEqual(arrow.translated(by: CGVector(dx: 1, dy: 2)).id, arrow.id, "a moved shape is still the same shape")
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
