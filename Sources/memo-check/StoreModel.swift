import Foundation

extension BoardSketch {
  var markdown: String {
    let chunks = sections.compactMap { section -> String? in
      let lines = (section.title.map { ["## " + $0] } ?? []) + section.notes.map { ($0.done ? "- [x] " : "- [ ] ") + $0.text }
      return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    return chunks.isEmpty ? "" : chunks.joined(separator: "\n\n") + "\n"
  }

  static let empty = BoardSketch(sections: [])
}

extension StoreOracle {
  enum StorePath {
    case plain
    case nested
    case symlink
    case dangling
  }

  enum StoreDisk: Equatable {
    case missing
    case folder
    case text(String, means: BoardSketch)
    case bytes(Data, text: String, means: BoardSketch)
    case undecodable(Data)
  }

  struct StoreSetup {
    var path: StorePath
    var start: StoreDisk
    var startLocked = false
  }

  enum StoreAction: Equatable {
    case add(String, to: String?)
    case edit(String, to: String)
    case toggle(String)
    case delete(String)
    case type(String, to: String, atMs: Int)
    case undo, redo
    case beginEdit(String)
    case saveEdit(draft: String)
    case write(StoreDisk)
    case remove
    case removeFolder
    case lockFile, unlockFile
    case lockFolder, unlockFolder
    case lockFallback, unlockFallback
    case flush
    case relaunch
  }

  enum FileView: Equatable {
    case missing, folder, unreadable
    case bytes(Data)
  }

  enum FailureView: Equatable { case unreadable, unwritable }

  enum KeptPlace: Equatable { case beside, fallback, elsewhere }

  struct KeptView: Equatable {
    let place: KeptPlace
    let kind: String
    var bytes: Data?
  }

  struct StoreView: Equatable {
    var firstRun: Bool
    var board: BoardSketch
    var file: FileView
    var link: String?
    var failure: FailureView?
    var kept: [KeptView]
    var lost: Bool
    var backup: Data?
  }

  struct StoreModel {
    let path: StorePath
    var disk: StoreDisk
    var fileLocked: Bool
    var folderLocked = false
    var folderExists: Bool
    var fallbackLocked = false
    var backup: Data?
    var kept: [KeptView] = []

    var firstRun = false
    var board = BoardSketch.empty
    var seen: String?
    var base = BoardSketch.empty
    var backedUp = false
    var keptUndecodable: Data?
    var holdingEmpty = false
    var failure: FailureView?
    var lost = false
    var undo: [BoardSketch] = []
    var redo: [BoardSketch] = []
    var typing: (note: String, ms: Int)?
    var editing: (original: String, next: String?, section: String?)?

    init(_ setup: StoreSetup) {
      path = setup.path
      disk = setup.start
      fileLocked = setup.startLocked
      folderExists = setup.path == .plain || setup.path == .symlink
      launch()
    }

    var unsaved: Bool { board.markdown != base.markdown }
    var writable: Bool { folderExists && !folderLocked && !fileLocked && disk != .folder }
    var fileThere: Bool {
      switch disk {
      case .text, .bytes, .undecodable: true
      case .missing, .folder: false
      }
    }

    var view: StoreView {
      let file: FileView
      switch disk {
      case .missing: file = .missing
      case .folder: file = .folder
      case .text(let text, _): file = fileLocked ? .unreadable : .bytes(Data(text.utf8))
      case .bytes(let bytes, _, _), .undecodable(let bytes): file = fileLocked ? .unreadable : .bytes(bytes)
      }
      let link: String? = switch path {
      case .symlink: "real/notes.md"
      case .dangling: "elsewhere/notes.md"
      case .plain, .nested: nil
      }
      return StoreView(firstRun: firstRun, board: board, file: file, link: link, failure: failure, kept: kept, lost: lost, backup: backup)
    }

    mutating func launch() {
      (seen, base, backedUp, keptUndecodable, holdingEmpty, failure, lost) = (nil, .empty, false, nil, false, nil, false)
      kept = []
      (undo, redo, typing, editing) = ([], [], nil, nil)
      firstRun = disk == .missing
      board = firstRun ? Self.starterSketch : .empty
      _ = sync()
      _ = sync()
    }

    mutating func keep(_ bytes: Data, as kind: String, in place: KeptPlace = .beside) -> Bool {
      let takes = switch place {
      case .beside: folderExists && !folderLocked
      case .fallback: !fallbackLocked
      case .elsewhere: false
      }
      if takes { kept.append(KeptView(place: place, kind: kind, bytes: bytes)) }
      return takes
    }

    mutating func sync() -> StoreLaw {
      let heldEmpty = holdingEmpty
      holdingEmpty = false
      var rewrite = false
      var previous: Data?
      var law = StoreLaw.save
      switch disk {
      case .missing: break
      case .folder:
        failure = .unreadable
        return .unreadable
      case _ where fileLocked:
        failure = .unreadable
        return .unreadable
      case .undecodable(let bytes):
        if bytes != keptUndecodable, keep(bytes, as: "unreadable") { keptUndecodable = bytes }
        failure = .unreadable
        return .unreadable
      case .text(let text, let theirs):
        if text.isEmpty, seen?.isEmpty == false, !heldEmpty {
          holdingEmpty = true
          return .emptyRead
        }
        if text != seen { law = takeIn(text, theirs) }
        if text.isEmpty && heldEmpty { law = .emptyRead }
        previous = Data(text.utf8)
      case .bytes(let bytes, let text, let theirs):
        law = .encoding
        if text != seen {
          guard keep(bytes, as: "unreadable") else {
            failure = .unreadable
            return .encoding
          }
          _ = takeIn(text, theirs)
        }
        rewrite = true
      }
      guard rewrite || unsaved else {
        failure = nil
        return law
      }
      folderExists = true
      if !backedUp, let previous, !folderLocked { backup = previous }
      backedUp = true
      guard !folderLocked else {
        failure = .unwritable
        return law == .save ? .failure : law
      }
      let text = board.markdown
      disk = .text(text, means: board)
      seen = text
      base = board
      failure = nil
      return law
    }

    mutating func takeIn(_ text: String, _ theirs: BoardSketch) -> StoreLaw {
      var next = theirs
      let law: StoreLaw
      if unsaved {
        let result = Self.mergedSketch(base: base, ours: board, theirs: theirs)
        next = result.board
        if result.conflicted { _ = keep(Data(text.utf8), as: "conflict") }
        law = .merge
      } else {
        law = .outside
      }
      seen = text
      base = theirs
      if next != board {
        board = next
        (undo, redo, typing) = ([], [], nil)
      }
      return law
    }

    mutating func flush() -> StoreLaw {
      let law = sync()
      guard unsaved else {
        lost = false
        return law
      }
      let bytes = Data(board.markdown.utf8)
      lost = ![KeptPlace.beside, .elsewhere, .fallback].contains { keep(bytes, as: "unsaved", in: $0) }
      return law
    }

    mutating func change(_ edit: (inout BoardSketch) -> Void) {
      typing = nil
      let before = board
      edit(&board)
      guard board != before else { return }
      undo.append(before)
      redo = []
    }

    func place(of text: String) -> (section: Int, index: Int)? {
      for (section, notes) in board.sections.map(\.notes).enumerated() {
        if let index = notes.firstIndex(where: { $0.text == text }) { return (section, index) }
      }
      return nil
    }

    mutating func step(_ action: StoreAction) -> StoreLaw {
      switch action {
      case .add(let text, let title):
        change { board in
          let section = board.sections.firstIndex { $0.title == title } ?? board.sections.count - 1
          board.sections[section].notes.append(NoteSketch(text: text))
        }
      case .edit(let text, let new):
        guard let at = place(of: text) else { return .history }
        change { $0.sections[at.section].notes[at.index].text = new }
      case .toggle(let text):
        guard let at = place(of: text) else { return .history }
        change { $0.sections[at.section].notes[at.index].done.toggle() }
      case .delete(let text):
        guard let at = place(of: text) else { return .history }
        change { _ = $0.sections[at.section].notes.remove(at: at.index) }
      case .type(let text, let new, let ms):
        guard let at = place(of: text), new != text else { return .history }
        let continues = typing.map { $0.note == text && ms - $0.ms < 1000 } ?? false
        if !continues {
          undo.append(board)
          redo = []
        }
        board.sections[at.section].notes[at.index].text = new
        typing = (new, ms)
      case .undo:
        typing = nil
        if let previous = undo.popLast() {
          redo.append(board)
          board = previous
        }
      case .redo:
        typing = nil
        if let next = redo.popLast() {
          undo.append(board)
          board = next
        }
      case .beginEdit(let text):
        guard let at = place(of: text) else { return .editAcross }
        let notes = board.sections[at.section].notes
        editing = (text, at.index + 1 < notes.count ? notes[at.index + 1].text : nil, board.sections[at.section].title)
        return .editAcross
      case .saveEdit(let draft):
        guard let editing else { return .editAcross }
        self.editing = nil
        var next = board
        if let at = place(of: editing.original) {
          next.sections[at.section].notes[at.index].text = draft
        } else if draft != editing.original {
          if let following = editing.next, let at = place(of: following) {
            next.sections[at.section].notes.insert(NoteSketch(text: draft), at: at.index)
          } else if editing.next == nil, let section = next.sections.firstIndex(where: { $0.title == editing.section }) {
            next.sections[section].notes.append(NoteSketch(text: draft))
          } else {
            next.sections[next.sections.count - 1].notes.append(NoteSketch(text: draft))
          }
        }
        change { $0 = next }
        return .editAcross
      case .write(let contents):
        disk = contents
        folderExists = true
        return .outside
      case .remove:
        disk = .missing
        fileLocked = false
        return .outside
      case .removeFolder:
        (disk, fileLocked, folderExists, backup) = (.missing, false, false, nil)
        kept = kept.map { $0.place == .beside ? KeptView(place: .beside, kind: $0.kind, bytes: nil) : $0 }
        return .outside
      case .lockFile, .unlockFile:
        fileLocked = action == .lockFile
        return .outside
      case .lockFolder, .unlockFolder:
        folderLocked = action == .lockFolder
        return .outside
      case .lockFallback, .unlockFallback:
        fallbackLocked = action == .lockFallback
        return .outside
      case .flush: return flush()
      case .relaunch:
        let law = Self.launchLaw(disk, locked: fileLocked)
        launch()
        return law
      }
      return .history
    }

    static func launchLaw(_ disk: StoreDisk, locked: Bool) -> StoreLaw {
      switch disk {
      case .missing: .launch
      case .folder: .unreadable
      case _ where locked: .unreadable
      case .undecodable: .unreadable
      case .bytes: .encoding
      case .text: .launch
      }
    }

    static let starterSketch = BoardSketch(sections: [
      SectionSketch(title: "Notes", notes: [NoteSketch(text: "Select text in any app and **double-tap Shift** to keep it here.")]),
    ])

    static func mergedSketch(base: BoardSketch, ours: BoardSketch, theirs: BoardSketch) -> (board: BoardSketch, conflicted: Bool) {
      enum Entry: Hashable {
        case heading(String)
        case note(String, done: Bool)
      }
      func entries(_ sketch: BoardSketch) -> [Entry] {
        sketch.sections.flatMap { section in
          (section.title.map { [Entry.heading($0)] } ?? []) + section.notes.map { .note($0.text, done: $0.done) }
        }
      }
      let original = entries(base)
      func added(_ side: [Entry]) -> (removed: Set<Int>, at: [Int: [Entry]]) {
        let kept = Set(side)
        var at: [Int: [Entry]] = [:]
        var slot = 0
        for entry in side {
          if let index = original.firstIndex(of: entry) { slot = index + 1 } else { at[slot, default: []].append(entry) }
        }
        return (Set(original.indices.filter { !kept.contains(original[$0]) }), at)
      }
      let mine = added(entries(ours))
      let yours = added(entries(theirs))
      let both = Set(mine.at.values.joined()).intersection(yours.at.values.joined())
      var merged: [Entry] = []
      var conflicted = false
      for slot in 0...original.count {
        let ours = mine.at[slot] ?? []
        let theirs = (yours.at[slot] ?? []).filter { !both.contains($0) }
        let split = { (entries: [Entry]) -> (notes: [Entry], sections: [Entry]) in
          let heading = entries.firstIndex { if case .heading = $0 { true } else { false } } ?? entries.count
          return (Array(entries[..<heading]), Array(entries[heading...]))
        }
        merged += split(ours).notes + split(theirs).notes + split(ours).sections + split(theirs).sections
        guard slot < original.count else { continue }
        let removedBy = (mine.removed.contains(slot), yours.removed.contains(slot))
        if removedBy == (true, true), mine.at[slot] ?? [] != yours.at[slot] ?? [] { conflicted = true }
        if removedBy == (false, false) { merged.append(original[slot]) }
      }
      var sections = [SectionSketch(title: nil)]
      for entry in merged {
        switch entry {
        case .heading(let title): sections.append(SectionSketch(title: title))
        case .note(let text, let done): sections[sections.count - 1].notes.append(NoteSketch(text: text, done: done))
        }
      }
      return (BoardSketch(sections: sections), conflicted)
    }
  }
}
