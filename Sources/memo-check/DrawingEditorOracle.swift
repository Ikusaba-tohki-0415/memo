import CoreGraphics
import Foundation
import MemoCore

extension DrawingEditorOracle {
  enum SketchAction {
    case choose(DrawingTool)
    case color(DrawingColor)
    case down(CGPoint)
    case drag(CGPoint)
    case up(CGPoint)
    case save
    case text(String, at: CGPoint)
    case delete
    case undo
    case redo
  }

  struct Piece: Equatable {
    let id: Int
    var kind: DrawingShape.Kind
    let color: DrawingColor
  }

  struct SketchView: Equatable {
    var shapes: [Piece]
    var draft: Piece?
    var visible: [Int]
    var tool: DrawingTool
    var color: DrawingColor
    var selection: Int?
    var selected: Int?
    var canUndo: Bool
    var canRedo: Bool
    var isEmpty: Bool
  }

  enum SketchTag: String, CaseIterable {
    case rectangle = "the rectangle tool keeps a box"
    case ellipse = "the ellipse tool keeps an ellipse"
    case line = "the line tool keeps a line"
    case arrow = "the arrow tool keeps an arrow"
    case upLeft = "a box dragged up and to the left is kept"
    case tooSmall = "a shape tool click that barely moves adds nothing"
    case smallest = "a line or box exactly smallestSize across is kept"
    case penDrops = "the pen drops a point less than a step from the last one kept"
    case penAtStep = "the pen keeps a point exactly a step from the last one kept"
    case dot = "a pen click leaves a dot"
    case dropsDraft = "picking a tool mid-drawing drops the draft"
    case restoresMove = "picking a tool mid-move puts the shape back"
    case picked = "the select tool picks a shape"
    case atTolerance = "a click exactly the pick tolerance from the ink picks"
    case pastTolerance = "a click just past the pick tolerance picks nothing"
    case insideMissed = "a click inside a box, clear of its outline, picks nothing"
    case cleared = "a click on empty canvas clears the selection"
    case onTop = "a click on two shapes picks the one drawn last"
    case moved = "a picked shape is moved and kept"
    case movedBack = "a shape moved back where it was is no undo step"
    case movedTwice = "a move follows the pointer through two drags"
    case textMoved = "text is picked and moved"
    case deleted = "delete removes the picked shape"
    case deleteNothing = "delete with nothing picked removes nothing"
    case undoDelete = "undo brings a deleted shape back in its place"
    case trimmed = "typed text loses blank lines and space at its ends"
    case keepsLead = "typed text keeps the spaces that start it"
    case blank = "blank text adds nothing"
    case endings = "text typed with Windows or old Mac line endings keeps its lines"
    case undoIgnored = "undo during a gesture is ignored"
    case redoCleared = "a new edit ends the redo history"
    case undoToBlank = "undo goes back to a blank canvas past two edits"
    case redoForward = "redo goes forward past two edits"
    case saveDraws = "Save mid-drawing keeps the shape"
    case saveMoves = "Save mid-move keeps the move"
    case newColor = "a shape drawn after a color change takes the new color"
    case colorMidDraw = "a color change mid-drawing leaves the draft's color"
  }

  struct SketchModel {
    enum Press {
      case drawing(DrawingTool, origin: CGPoint, pointer: CGPoint, draft: Piece)
      case moving(Int, grab: CGPoint, before: [Piece], drags: Int)
    }

    enum Pick {
      case found(Int?)
      case unsure
    }

    var shapes: [Piece] = []
    var tool: DrawingTool = .pen
    var color: DrawingColor = .ink
    var selection: Int?
    var press: Press?
    var past: [[Piece]] = []
    var future: [[Piece]] = []
    var made = 0
    var tags: Set<SketchTag> = []
    var unsure = false

    var view: SketchView {
      var draft: Piece?
      if case .drawing(_, _, _, let piece)? = press { draft = piece }
      let selected = shapes.contains { $0.id == selection } ? selection : nil
      return SketchView(
        shapes: shapes, draft: draft, visible: (shapes + (draft.map { [$0] } ?? [])).map(\.id), tool: tool, color: color,
        selection: selection, selected: selected, canUndo: !past.isEmpty && press == nil, canRedo: !future.isEmpty && press == nil,
        isEmpty: shapes.isEmpty)
    }

    func pick(_ p: CGPoint) -> Pick {
      for piece in shapes.reversed() {
        let reach = Ink.reach(piece.kind, from: p)
        let band: CGFloat = reach.exact ? 0 : 1e-9
        if reach.within.hi <= OwnerDrawing.pickTolerance - band { return .found(piece.id) }
        if reach.within.lo <= OwnerDrawing.pickTolerance + band { return .unsure }
      }
      return .found(nil)
    }

    func decides(_ p: CGPoint) -> Bool {
      var after = self
      after.cancel()
      if case .found = after.pick(p) { return true }
      return false
    }

    static func shape(_ tool: DrawingTool, from a: CGPoint, to b: CGPoint) -> DrawingShape.Kind {
      let corner = CGPoint(x: min(a.x, b.x), y: min(a.y, b.y))
      let box = CGRect(origin: corner, size: CGSize(width: max(a.x, b.x) - corner.x, height: max(a.y, b.y) - corner.y))
      switch tool {
      case .rectangle: return .rectangle(box)
      case .ellipse: return .ellipse(box)
      case .arrow: return .arrow(from: a, to: b)
      default: return .line(from: a, to: b)
      }
    }

    static func typed(_ text: String) -> String? {
      var scalars = String.UnicodeScalarView()
      var afterReturn = false
      for scalar in text.unicodeScalars {
        if scalar == "\n", afterReturn {
          afterReturn = false
          continue
        }
        afterReturn = scalar == "\r"
        scalars.append(afterReturn ? "\n" : scalar)
      }
      var characters = Array(String(scalars))
      while characters.last?.isWhitespace == true { characters.removeLast() }
      guard let words = characters.firstIndex(where: { !$0.isWhitespace }) else { return nil }
      let lineStart = characters[..<words].lastIndex(of: "\n").map { $0 + 1 } ?? 0
      return String(characters[lineStart...])
    }

    mutating func cancel() {
      if case .moving(_, _, let before, _)? = press { shapes = before }
      press = nil
    }

    mutating func commit(_ next: [Piece]) {
      if !future.isEmpty { tags.insert(.redoCleared) }
      past.append(shapes)
      future = []
      shapes = next
    }

    mutating func follow(_ p: CGPoint) {
      switch press {
      case .drawing(let tool, let origin, _, var draft)?:
        if case .stroke(var points) = draft.kind {
          let last = points[points.count - 1]
          let squared = (p.x - last.x) * (p.x - last.x) + (p.y - last.y) * (p.y - last.y)
          let step = OwnerDrawing.penStep * OwnerDrawing.penStep
          if squared >= step {
            points.append(p)
            if squared == step { tags.insert(.penAtStep) }
          } else if squared > 0 {
            tags.insert(.penDrops)
          }
          draft.kind = .stroke(points)
        } else {
          draft.kind = Self.shape(tool, from: origin, to: p)
        }
        press = .drawing(tool, origin: origin, pointer: p, draft: draft)
      case .moving(let id, let grab, let before, let drags)?:
        guard let original = before.first(where: { $0.id == id }), let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        shapes[index].kind = Ink.moved(original.kind, by: CGVector(dx: p.x - grab.x, dy: p.y - grab.y))
        let moves = shapes[index] != original ? drags + 1 : drags
        if moves >= 2 { tags.insert(.movedTwice) }
        press = .moving(id, grab: grab, before: before, drags: moves)
      case nil:
        break
      }
    }

    mutating func end(bySave: Bool) {
      guard let current = press else { return }
      press = nil
      switch current {
      case .drawing(let tool, let origin, let pointer, let draft):
        guard Ink.worthKeeping(draft.kind) else {
          tags.insert(.tooSmall)
          return
        }
        if shapes.contains(where: { $0.color != draft.color }) { tags.insert(.newColor) }
        commit(shapes + [draft])
        if bySave { tags.insert(.saveDraws) }
        switch draft.kind {
        case .stroke(let points): if points.count == 1 { tags.insert(.dot) }
        case .line(let a, let b), .arrow(let a, let b):
          tags.insert(tool == .line ? .line : .arrow)
          if (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) == OwnerDrawing.smallestSize * OwnerDrawing.smallestSize { tags.insert(.smallest) }
        case .rectangle(let r), .ellipse(let r):
          tags.insert(tool == .rectangle ? .rectangle : .ellipse)
          if max(r.width, r.height) == OwnerDrawing.smallestSize { tags.insert(.smallest) }
          if pointer.x < origin.x, pointer.y < origin.y { tags.insert(.upLeft) }
        case .text: break
        }
      case .moving(let id, _, let before, let drags):
        if shapes != before {
          if !future.isEmpty { tags.insert(.redoCleared) }
          past.append(before)
          future = []
          tags.insert(.moved)
          if bySave { tags.insert(.saveMoves) }
          if case .text? = shapes.first(where: { $0.id == id })?.kind { tags.insert(.textMoved) }
        } else if drags > 0 {
          tags.insert(.movedBack)
        }
      }
    }

    mutating func show(_ restored: [Piece]) {
      shapes = restored
      if let selection, !restored.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    var pressLaw: SketchLaw {
      switch press {
      case .drawing?: .draws
      case .moving?: .moves
      case nil: tool == .select ? .moves : tool == .text ? .text : .draws
      }
    }

    mutating func apply(_ action: SketchAction) -> SketchLaw {
      switch action {
      case .choose(let next):
        switch press {
        case .drawing?: tags.insert(.dropsDraft)
        case .moving(_, _, let before, _)? where before != shapes: tags.insert(.restoresMove)
        default: break
        }
        cancel()
        tool = next
        if next != .select { selection = nil }
        return .tools
      case .color(let next):
        if case .drawing(_, _, _, let draft)? = press, draft.color != next { tags.insert(.colorMidDraw) }
        color = next
        return .tools
      case .down(let p):
        cancel()
        switch tool {
        case .select:
          guard case .found(let id) = pick(p) else {
            unsure = true
            return .picks
          }
          note(pickAt: p, found: id)
          selection = id
          if let id { press = .moving(id, grab: p, before: shapes, drags: 0) }
          return .picks
        case .text:
          selection = nil
          return .text
        default:
          made += 1
          let kind = tool == .pen ? DrawingShape.Kind.stroke([p]) : Self.shape(tool, from: p, to: p)
          press = .drawing(tool, origin: p, pointer: p, draft: Piece(id: made, kind: kind, color: color))
          return .draws
        }
      case .drag(let p):
        let law = pressLaw
        follow(p)
        return law
      case .up(let p):
        let law = pressLaw
        guard press != nil else { return law }
        follow(p)
        end(bySave: false)
        return law
      case .save:
        end(bySave: true)
        return .save
      case .text(let text, let p):
        let clean = Self.typed(text)
        if clean == nil { tags.insert(.blank) }
        guard press == nil, let clean else { return .text }
        if clean != text { tags.insert(.trimmed) }
        if clean.first?.isWhitespace == true { tags.insert(.keepsLead) }
        if text.contains("\r") && clean.contains("\n") { tags.insert(.endings) }
        made += 1
        commit(shapes + [Piece(id: made, kind: .text(clean, at: p), color: color)])
        return .text
      case .delete:
        guard press == nil, let selection, shapes.contains(where: { $0.id == selection }) else {
          if press == nil, selection == nil, !shapes.isEmpty { tags.insert(.deleteNothing) }
          return .deletes
        }
        commit(shapes.filter { $0.id != selection })
        self.selection = nil
        tags.insert(.deleted)
        return .deletes
      case .undo:
        if press != nil, !past.isEmpty { tags.insert(.undoIgnored) }
        guard press == nil, let previous = past.popLast() else { return .history }
        if previous.count == shapes.count + 1, previous.dropLast().map(\.id) != shapes.map(\.id) { tags.insert(.undoDelete) }
        future.append(shapes)
        if previous.isEmpty, future.count >= 2 { tags.insert(.undoToBlank) }
        show(previous)
        return .history
      case .redo:
        guard press == nil, let next = future.popLast() else { return .history }
        if past.count >= 2 { tags.insert(.redoForward) }
        past.append(shapes)
        show(next)
        return .history
      }
    }

    mutating func note(pickAt p: CGPoint, found: Int?) {
      let tolerance = OwnerDrawing.pickTolerance
      let reaches = shapes.map { Ink.reach($0.kind, from: p) }
      if let found {
        tags.insert(.picked)
        if let reach = shapes.firstIndex(where: { $0.id == found }).map({ reaches[$0] }), reach.exact, reach.within.hi == tolerance { tags.insert(.atTolerance) }
        if reaches.filter({ $0.within.hi <= tolerance }).count >= 2 { tags.insert(.onTop) }
      } else {
        if selection != nil { tags.insert(.cleared) }
        if reaches.contains(where: { $0.exact && $0.within.lo > tolerance && $0.within.lo <= tolerance + 0.5 }) { tags.insert(.pastTolerance) }
        let inside = shapes.contains { piece in
          switch piece.kind {
          case .rectangle(let r), .ellipse(let r): r.insetBy(dx: 1, dy: 1).contains(p)
          default: false
          }
        }
        if inside { tags.insert(.insideMissed) }
      }
    }
  }

  enum SketchLaw: OracleLaw {
    case tools, draws, picks, moves, text, deletes, history, save

    var text: LawText {
      switch self {
      case .tools:
        LawText(
          statement: "A drawing opens empty with the pen in hand and ink color. Picking a tool ends any gesture without keeping it, a moved shape going back where it was, and a tool other than select clears the selection. A color change leaves every shape already drawn, and the draft, alone.",
          authority: "DrawingEditor.choose(_:)'s doc comment; 'the pen is in hand when a drawing opens', 'a new drawing is empty and has nothing to undo', 'picking a tool in the middle of a drag drops the shape being drawn', 'picking another tool in the middle of a move puts the shape back', 'a drawing tool clears the selection', 'changing the color leaves the shapes already drawn alone'.",
          limits: "None.")
      case .draws:
        LawText(
          statement: "A press with a drawing tool starts a draft in the color in hand, which the canvas shows on top and which follows the pointer: the box between press and pointer for a rectangle or ellipse, the two ends in order for a line or arrow, and for the pen every point at least penStep from the last one kept. Letting go keeps it as one undo step when it is worth keeping; a stroke always is, so a pen click is a dot.",
          authority: "DrawingEditor's doc comment ('a drag is one edit', 'the draft until the pointer lets go'); pointerDragged's 'points a hair apart'; DrawingShape.isSubstantial; penStep 1.5 and smallestSize 3, taken as the owner's numbers; the labels of checkDrawingTools.",
          limits: "Judges the editor's public state; how the window draws it is DrawingRenderChecks'.")
      case .picks:
        LawText(
          statement: "A press with the select tool picks the topmost shape whose ink is within the pick tolerance, so an outline is picked at its line and not inside, text anywhere in its box, and the shape drawn last wins. A press on nothing clears the selection. A press with the text tool clears it too. Picking alone is no edit.",
          authority: "DrawingEditor.shape(at:tolerance:)'s doc comment and its default tolerance of 6; 'the select tool picks the shape under the pointer', 'picking a shape without moving it is not an undo step', 'a click inside an empty box picks nothing, since only its outline counts', 'a click a few points from a line still picks it', 'the shape drawn last is on top, so it is the one picked'.",
          limits: "Histories press only where the model is sure of the answer, which leaves out clicks near an ellipse's outline the approximation could call either way, and near the edge of a text box, whose size the model knows only to OwnerDrawing's brackets.")
      case .moves:
        LawText(
          statement: "While the pointer is down on a picked shape, the shape is where it was when picked, moved by how far the pointer is from where it was pressed. Letting go keeps it there as one undo step, and no step when it ends where it began.",
          authority: "DrawingEditor's doc comment ('a moved shape follows the pointer from where it started'); 'dragging a picked shape moves it with the pointer', 'the move follows the pointer from where it was picked, not step by step', 'the shape stays where the pointer let go', 'a whole drag is a single undo step, and only the move is undone', 'text is picked anywhere in its box and moves like any shape'.",
          limits: "None.")
      case .text:
        LawText(
          statement: "Typed text becomes one shape at the point given, in the color in hand, as one undo step: line endings become newlines, blank lines before the first words and blank space after the last go, and the first line keeps its leading spaces. Blank text, or text typed during a gesture, adds nothing.",
          authority: "DrawingEditor.addText(_:at:)'s doc comment; 'text keeps its lines and the spaces that start it, and loses blank lines and space at its ends', 'blank text adds nothing', 'Windows and old Mac line endings become newlines, so pasted text keeps its lines', 'text takes the color in hand'.",
          limits: "Blank means Character.isWhitespace.")
      case .deletes:
        LawText(
          statement: "Delete removes the picked shape as one undo step and leaves nothing picked; with nothing picked, or during a gesture, it does nothing.",
          authority: "'delete with nothing picked removes nothing', 'delete removes the picked shape', 'nothing is picked after a delete'.",
          limits: "None.")
      case .history:
        LawText(
          statement: "Undo puts back the shapes as they were before the latest kept edit and redo walks forward again; a new edit ends the redo history; neither works during a gesture; a selected shape that undo or redo takes away is no longer selected.",
          authority: "'undo takes the latest edits back one at a time', 'an undone edit can be redone', 'a new edit ends the redo history', 'undo goes all the way back to a blank canvas', 'undo brings it back in its place in the stack', 'undo is ignored while a shape is being drawn'.",
          limits: "None.")
      case .save:
        LawText(
          statement: "Save during a gesture ends it where the pointer last was, as letting go there would: a draft worth keeping is kept and a move stays, each one undo step.",
          authority: "DrawingEditor.endGesture()'s doc comment; 'a stroke still being drawn when Save is pressed is part of the drawing, and one undo step', 'a move under way when Save is pressed ends as a move'.",
          limits: "None.")
      }
    }
  }

  private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

  private static func drag(_ from: CGPoint, via: [CGPoint] = [], to: CGPoint) -> [SketchAction] {
    [.down(from)] + via.map { .drag($0) } + [.up(to)]
  }
}

enum DrawingEditorOracle: Oracle {
  typealias Setup = Void
  typealias Action = SketchAction
  typealias Value = SketchView
  typealias Law = SketchLaw

  static let id = "drawing-editor"
  static let owns = ["Sources/MemoCore/DrawingEditor.swift", "Sources/MemoCore/DrawingShape.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func replay(_ history: Run) -> SketchModel {
    var model = SketchModel()
    for action in history.actions { _ = model.apply(action) }
    return model
  }

  static func wellFormed(_ history: Run) -> Bool { !replay(history).unsure }

  static func model(_ history: Run) -> [Expected<Self>] {
    var model = SketchModel()
    var expected: [Expected<Self>] = [Expected(checkpoint: .start, value: model.view, law: .tools)]
    for (index, action) in history.actions.enumerated() {
      let law = model.apply(action)
      expected.append(Expected(checkpoint: .action(index), value: model.view, law: law))
    }
    return expected
  }

  static func perform(_ action: SketchAction, _ editor: inout DrawingEditor) {
    switch action {
    case .choose(let tool): editor.choose(tool)
    case .color(let color): editor.color = color
    case .down(let point): editor.pointerDown(at: point)
    case .drag(let point): editor.pointerDragged(to: point)
    case .up(let point): editor.pointerUp(at: point)
    case .save: editor.endGesture()
    case .text(let text, let point): editor.addText(text, at: point)
    case .delete: editor.deleteSelection()
    case .undo: editor.undo()
    case .redo: editor.redo()
    }
  }

  static func drive(_ history: Run, _ observe: (Step, SketchView) -> Void) {
    drive(history, perform: perform, observe)
  }

  static func drive(_ history: Run, perform: (SketchAction, inout DrawingEditor) -> Void, _ observe: (Step, SketchView) -> Void) {
    var editor = DrawingEditor()
    var numbers: [ShapeID: Int] = [:]
    func number(_ id: ShapeID) -> Int {
      if let known = numbers[id] { return known }
      numbers[id] = numbers.count + 1
      return numbers.count
    }
    func piece(_ shape: DrawingShape) -> Piece { Piece(id: number(shape.id), kind: shape.kind, color: shape.color) }
    func view() -> SketchView {
      let shapes = editor.shapes.map(piece)
      let draft = editor.draft.map(piece)
      return SketchView(
        shapes: shapes, draft: draft, visible: editor.visibleShapes.map { number($0.id) }, tool: editor.tool, color: editor.color,
        selection: editor.selection.map(number), selected: editor.selected.map { number($0.id) }, canUndo: editor.canUndo,
        canRedo: editor.canRedo, isEmpty: editor.isEmpty)
    }
    observe(.start, view())
    for (index, action) in history.actions.enumerated() {
      perform(action, &editor)
      observe(.action(index), view())
    }
  }

  static func generate(_ random: inout Lcg) -> Run {
    var model = SketchModel()
    var actions: [SketchAction] = []
    func add(_ action: SketchAction) {
      _ = model.apply(action)
      actions.append(action)
    }
    func spot() -> CGPoint { p(Ink.quarter(&random, 200), Ink.quarter(&random, 200)) }
    func tool() -> DrawingTool { random.next(3) == 0 ? .select : DrawingTool.allCases[random.next(DrawingTool.allCases.count)] }
    func press() -> CGPoint {
      guard model.tool == .select else { return spot() }
      for _ in 0..<8 {
        var candidate = spot()
        if !model.shapes.isEmpty, random.next(5) != 0 {
          let marks = Ink.marks(model.shapes[random.next(model.shapes.count)].kind)
          let mark = marks[random.next(marks.count)]
          let d = Ink.offsetNear(&random)
          candidate = p(mark.x + d.dx, mark.y + d.dy)
        }
        if model.decides(candidate) { return candidate }
      }
      return p(-500, -500)
    }
    func step(_ from: CGPoint, _ origin: CGPoint) -> CGPoint {
      let tiny: [CGVector] = [
        CGVector(dx: 0.25, dy: 0.25), CGVector(dx: 0.5, dy: 0), CGVector(dx: 1, dy: 1), CGVector(dx: 1.25, dy: 0.75),
        CGVector(dx: 1.5, dy: 0), CGVector(dx: 0, dy: -1.5), CGVector(dx: -0.75, dy: 1.25), CGVector(dx: 1.25, dy: 0), CGVector(dx: 0, dy: 0),
      ]
      switch random.next(4) {
      case 0:
        let d = tiny[random.next(tiny.count)]
        return p(from.x + d.dx, from.y + d.dy)
      case 1:
        let d = Ink.nearDelta(&random)
        return p(origin.x + d.dx, origin.y + d.dy)
      default:
        let d = Ink.nearDelta(&random)
        return p(from.x + d.dx, from.y + d.dy)
      }
    }
    func text() -> String {
      random.next(6) == 0 ? [" ", "\n \n", "\t\r\n", ""][random.next(4)] : Ink.drawnText(&random, endings: ["\n", "\r\n", "\r", "\n\n"])
    }
    func interrupt() {
      switch random.next(8) {
      case 0: add(.undo)
      case 1: add(.redo)
      case 2: add(.delete)
      case 3: add(.text(text(), at: spot()))
      case 4: add(.color(DrawingColor.allCases[random.next(DrawingColor.allCases.count)]))
      case 5: add(.save)
      case 6: add(.choose(tool()))
      default: add(.down(press()))
      }
    }
    for _ in 0..<(4 + random.next(18)) {
      switch random.next(100) {
      case 0..<14: add(.choose(tool()))
      case 14..<19: add(.color(DrawingColor.allCases[random.next(DrawingColor.allCases.count)]))
      case 19..<57:
        let origin = press()
        add(.down(origin))
        var last = origin
        for _ in 0..<random.next(5) {
          if random.next(10) == 0 { interrupt() }
          last = step(last, origin)
          add(.drag(last))
        }
        switch random.next(12) {
        case 0: add(.save)
        case 1: add(.choose(tool()))
        case 2: break
        case 3: add(.up(last))
        default: add(.up(step(last, origin)))
        }
      case 57..<61:
        switch random.next(3) {
        case 0: add(.drag(spot()))
        case 1: add(.up(spot()))
        default: add(.down(press()))
        }
      case 61..<69: add(.text(text(), at: spot()))
      case 69..<75: add(.delete)
      case 75..<87: add(.undo)
      case 87..<95: add(.redo)
      default: add(.save)
      }
    }
    return History(setup: (), actions: actions)
  }

  static var fixed: [FixedHistory<Void, SketchAction>] {
    func named(_ name: String, _ actions: [SketchAction]) -> FixedHistory<Void, SketchAction> {
      FixedHistory(name: name, history: History(setup: (), actions: actions))
    }
    let twoShapes: [SketchAction] =
      [.choose(.rectangle)] + drag(p(100, 100), to: p(200, 180)) + [.choose(.line)] + drag(p(0, 300), to: p(100, 300)) + [.choose(.select)]
    return [
      named("the pen is in hand when a drawing opens; a new drawing is empty and has nothing to undo", []),
      named(
        "a shape being drawn is not part of the drawing until the pointer lets go; the draft follows the pointer; the canvas shows the draft; dragging with the rectangle tool adds that box; the draft is gone and the shape is one undo step",
        [.choose(.rectangle), .down(p(10, 20)), .drag(p(110, 70)), .up(p(110, 70))]),
      named("a box dragged up and to the left is the same box", [.choose(.rectangle)] + drag(p(110, 70), to: p(10, 20))),
      named("the ellipse tool takes the box between the corners", [.choose(.ellipse)] + drag(p(50, 40), to: p(10, 10))),
      named("the line tool keeps its two ends in the order they were dragged", [.choose(.line)] + drag(p(5, 5), to: p(95, 45))),
      named("the arrow points where the pointer let go", [.choose(.arrow)] + drag(p(95, 45), to: p(5, 5))),
      named("a shape takes the color in hand", [.color(.blue), .choose(.rectangle)] + drag(p(0, 0), to: p(30, 30))),
      named(
        "changing the color leaves the shapes already drawn alone",
        [.color(.red), .choose(.line)] + drag(p(0, 0), to: p(30, 30)) + [.color(.green)] + drag(p(0, 50), to: p(30, 80))),
      named(
        "a click with a shape tool that barely moves adds nothing and no undo step",
        [DrawingTool.rectangle, .ellipse, .line, .arrow].flatMap { [.choose($0)] + drag(p(40, 40), to: p(41, 41)) }),
      named(
        "the pen keeps the points that moved at least a step and drops the ones a hair apart",
        drag(p(0, 0), via: [p(0.4, 0.4), p(10, 0), p(10.5, 0.2), p(20, 10)], to: p(20, 10))),
      named("a click with the pen leaves a dot", drag(p(30, 30), to: p(30, 30))),
      named(
        "picking a tool in the middle of a drag drops the shape being drawn",
        [.choose(.line), .down(p(0, 0)), .drag(p(50, 50)), .choose(.rectangle), .up(p(80, 80))]),
      named(
        "a click with the text tool adds nothing until text is typed; text keeps its lines and the spaces that start it, and loses blank lines and space at its ends; text takes the color in hand; blank text adds nothing; Windows and old Mac line endings become newlines, so pasted text keeps its lines",
        [
          .choose(.text), .color(.purple), .down(p(5, 5)), .up(p(5, 5)), .text("\n  Sign in\nwith email \n", at: p(40, 60)),
          .text(" \n ", at: p(0, 0)), .text("one\r\ntwo\rthree", at: p(0, 100)),
        ]),
      named(
        "the select tool picks the shape under the pointer; picking a shape changes nothing; picking a shape without moving it is not an undo step",
        twoShapes + [.down(p(100, 140)), .up(p(100, 140)), .undo, .undo, .undo]),
      named(
        "a click inside an empty box picks nothing, since only its outline counts; a click on empty canvas clears the selection; a click a few points from a line still picks it; a click far from every line picks nothing",
        twoShapes + [
          .down(p(150, 140)), .up(p(150, 140)), .down(p(100, 140)), .up(p(100, 140)), .down(p(50, 350)), .up(p(50, 350)),
          .down(p(50, 303)), .up(p(50, 303)), .down(p(50, 312)), .up(p(50, 312)),
        ]),
      named(
        "dragging a picked shape moves it with the pointer; the move follows the pointer from where it was picked, not step by step; the shape stays where the pointer let go; a whole drag is a single undo step, and only the move is undone; redo moves it again; picking another tool in the middle of a move puts the shape back; a drawing tool clears the selection",
        twoShapes + [
          .down(p(100, 140)), .drag(p(130, 150)), .drag(p(110, 150)), .up(p(110, 150)), .undo, .redo, .down(p(110, 150)),
          .drag(p(400, 400)), .choose(.pen), .up(p(400, 400)),
        ]),
      named(
        "the shape drawn last is on top, so it is the one picked",
        [.choose(.rectangle)] + drag(p(0, 0), to: p(100, 100)) + [.choose(.rectangle)] + drag(p(0, 0), to: p(100, 100))
          + [.choose(.select), .down(p(0, 0)), .up(p(0, 0))]),
      named(
        "delete with nothing picked removes nothing; delete removes the picked shape; nothing is picked after a delete; undo brings it back in its place in the stack; redo deletes it again",
        [.choose(.line)] + [10, 60, 110].flatMap { drag(p(0, $0), to: p(100, $0)) }
          + [.choose(.select), .delete, .down(p(50, 60)), .up(p(50, 60)), .delete, .undo, .redo]),
      named(
        "text is picked anywhere in its box and moves like any shape",
        [.choose(.text), .text("Hello", at: p(100, 100)), .choose(.select), .down(p(110, 110)), .drag(p(160, 140)), .up(p(160, 140))]),
      named(
        "a stroke still being drawn when Save is pressed is part of the drawing, and one undo step; a move under way when Save is pressed ends as a move; and one undo takes the move back, keeping the stroke",
        [.choose(.pen), .down(p(10, 10)), .drag(p(60, 40)), .save, .choose(.select), .down(p(35, 25)), .drag(p(135, 25)), .save, .undo]),
      named(
        "undo and redo on a new drawing do nothing; three edits make three shapes; undo takes the latest edits back one at a time; an undone edit can be redone; redo puts the next one back; a new edit ends the redo history; redo after a new edit does nothing; undo goes all the way back to a blank canvas; and redo all the way forward",
        [.undo, .redo, .choose(.rectangle)] + drag(p(0, 0), to: p(50, 50)) + [.choose(.line)] + drag(p(0, 0), to: p(80, 80))
          + [.choose(.text), .text("a", at: p(10, 10)), .undo, .undo, .redo, .choose(.arrow)] + drag(p(0, 0), to: p(20, 20))
          + [.redo, .undo, .undo, .undo, .undo, .redo, .redo, .redo, .redo]),
      named(
        "undo is ignored while a shape is being drawn; the shape is still drawn after an ignored undo",
        [.choose(.rectangle)] + drag(p(0, 0), to: p(50, 50)) + [.down(p(60, 60)), .drag(p(90, 90)), .undo, .up(p(90, 90))]),
    ]
  }

  static var states: [DeclaredState<Void, SketchAction>] {
    SketchTag.allCases.map { tag in DeclaredState(name: tag.rawValue) { replay($0).tags.contains(tag) } }
  }

  static var calibrations: [Calibration<DrawingEditorOracle>] {
    func views(_ change: @escaping (SketchView) -> SketchView) -> Calibration<DrawingEditorOracle>.Wrong {
      .trace { _, observed in observed.map { Observed(checkpoint: $0.checkpoint, value: change($0.value)) } }
    }
    func except(_ wrong: @escaping (SketchAction, inout DrawingEditor) -> Bool) -> Calibration<DrawingEditorOracle>.Wrong {
      .driver { history, _, observe in
        drive(history, perform: { action, editor in if !wrong(action, &editor) { perform(action, &editor) } }, observe)
      }
    }
    return [
      Calibration(law: .tools, wrong: "picking a tool keeps the gesture under way", answer: except { action, editor in
        if case .choose = action { editor.endGesture() }
        return false
      }),
      Calibration(law: .draws, wrong: "the rectangle tool draws ellipses", answer: views { view in
        func swap(_ piece: Piece) -> Piece {
          guard case .rectangle(let r) = piece.kind else { return piece }
          return Piece(id: piece.id, kind: .ellipse(r), color: piece.color)
        }
        var changed = view
        changed.shapes = view.shapes.map(swap)
        changed.draft = view.draft.map(swap)
        return changed
      }),
      Calibration(law: .picks, wrong: "a select tool that never shows a selection", answer: views { view in
        var changed = view
        changed.selection = nil
        changed.selected = nil
        return changed
      }),
      Calibration(law: .moves, wrong: "a picked shape that stays where it was pressed", answer: .driver { history, _, observe in
        var grab: CGPoint?
        drive(history, perform: { action, editor in
          switch action {
          case .down(let point):
            perform(action, &editor)
            grab = editor.tool == .select && editor.selection != nil ? point : nil
          case .drag: perform(grab.map { .drag($0) } ?? action, &editor)
          case .up:
            perform(grab.map { .up($0) } ?? action, &editor)
            grab = nil
          default:
            perform(action, &editor)
            grab = nil
          }
        }, observe)
      }),
      Calibration(law: .text, wrong: "text placed a point right of where it was typed", answer: except { action, editor in
        guard case .text(let text, let point) = action else { return false }
        editor.addText(text, at: CGPoint(x: point.x + 1, y: point.y))
        return true
      }),
      Calibration(law: .deletes, wrong: "a delete that does nothing", answer: except { action, _ in if case .delete = action { true } else { false } }),
      Calibration(law: .history, wrong: "an undo that does nothing", answer: except { action, _ in if case .undo = action { true } else { false } }),
      Calibration(law: .save, wrong: "Save that drops the gesture under way", answer: except { action, editor in
        guard case .save = action else { return false }
        editor.choose(editor.tool)
        return true
      }),
    ]
  }

  static func describe(_ setup: Void) -> String { "a new drawing" }

  static func describe(_ action: SketchAction) -> String {
    switch action {
    case .text(let text, let point): "text \(String(reflecting: text)) at \(point)"
    default: "\(action)"
    }
  }

  static func show(_ view: SketchView) -> String {
    func piece(_ piece: Piece) -> String { "#\(piece.id) \(piece.color) \(piece.kind)" }
    return "shapes [\(view.shapes.map(piece).joined(separator: "; "))]" + (view.draft.map { ", draft \(piece($0))" } ?? "")
      + ", visible \(view.visible), \(view.tool) \(view.color), selection \(view.selection.map { "#\($0)" } ?? "none")"
      + ", selected \(view.selected.map { "#\($0)" } ?? "none"), canUndo \(view.canUndo), canRedo \(view.canRedo), isEmpty \(view.isEmpty)"
  }
}
