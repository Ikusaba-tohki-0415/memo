import Foundation
import MemoCore

extension StoreOracle {
  @MainActor
  final class StoreScene {
    let dir = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())/store-oracle/\(UUID().uuidString)")
    let notes: URL
    let target: URL
    let fallbacks: [URL]
    var folder: URL { target.deletingLastPathComponent() }
    let start = ContinuousClock.now
    var store: BoardStore!
    var editing: (id: NoteID, original: String, slot: Placement?)?

    init(_ setup: StoreSetup) {
      let files = FileManager.default
      let base = dir.appending(path: "notes")
      try? files.createDirectory(at: base, withIntermediateDirectories: true)
      fallbacks = [dir.appending(path: "missing"), dir.appending(path: "fallback")]
      try? files.createDirectory(at: fallbacks[1], withIntermediateDirectories: true)
      switch setup.path {
      case .plain: (notes, target) = (base.appending(path: "notes.md"), base.appending(path: "notes.md"))
      case .nested: (notes, target) = (base.appending(path: "sub/notes.md"), base.appending(path: "sub/notes.md"))
      case .symlink, .dangling:
        let linked = setup.path == .symlink ? "real/notes.md" : "elsewhere/notes.md"
        (notes, target) = (base.appending(path: "notes.md"), base.appending(path: linked))
        if setup.path == .symlink { try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try? files.createSymbolicLink(atPath: notes.path, withDestinationPath: linked)
      }
      put(setup.start)
      if setup.startLocked { chmod(target.path, 0) }
    }

    func put(_ disk: StoreDisk) {
      switch disk {
      case .missing: break
      case .folder: try? FileManager.default.createDirectory(at: target.appending(path: "inside"), withIntermediateDirectories: true)
      case .text(let text, _): FileManager.default.createFile(atPath: target.path, contents: Data(text.utf8))
      case .bytes(let bytes, _, _), .undecodable(let bytes): FileManager.default.createFile(atPath: target.path, contents: bytes)
      }
    }

    func launch(fallbacks: Bool = true) { store = BoardStore(fileURL: notes, fallbackFolders: fallbacks ? self.fallbacks : []) }

    func id(_ text: String) -> NoteID? { store.board.allNotes.first { $0.text == text }?.id }

    func play(_ action: StoreAction, undo: Bool = true) {
      switch action {
      case .add(let text, let title):
        let section = store.board.sections.first { $0.title == title }?.id
        store.update { $0.add(text, to: section) }
      case .edit(let text, let new): if let id = id(text) { store.update { $0.setText(new, of: id) } }
      case .toggle(let text): if let id = id(text) { store.update { $0.toggleDone([id]) } }
      case .delete(let text): if let id = id(text) { store.update { $0.delete([id]) } }
      case .type(let text, let new, let ms): if let id = id(text) { store.updateText(of: id, to: new, at: start + .milliseconds(ms)) }
      case .undo: if undo { store.undo() }
      case .redo: store.redo()
      case .beginEdit(let text):
        if let id = id(text) { editing = (id, text, Placement.after(id, in: store.board.sections)) }
      case .saveEdit(let draft):
        if let editing { store.update { $0.saveEdit(draft, of: editing.id, from: editing.original, at: editing.slot) } }
        editing = nil
      case .write(let disk): put(disk)
      case .remove: try? FileManager.default.removeItem(at: target)
      case .removeFolder: try? FileManager.default.removeItem(at: folder)
      case .lockFile: chmod(target.path, 0)
      case .unlockFile: chmod(target.path, 0o644)
      case .lockFolder: chmod(folder.path, 0o555)
      case .unlockFolder: chmod(folder.path, 0o755)
      case .lockFallback: chmod(fallbacks[1].path, 0o555)
      case .unlockFallback: chmod(fallbacks[1].path, 0o755)
      case .flush: store.flush()
      case .relaunch: launch()
      }
    }

    var view: StoreView {
      let files = FileManager.default
      var isFolder: ObjCBool = false
      let file: FileView =
        if !files.fileExists(atPath: target.path, isDirectory: &isFolder) { .missing }
        else if isFolder.boolValue { .folder }
        else { files.contents(atPath: target.path).map(FileView.bytes) ?? .unreadable }
      let same = { (a: URL, b: URL) in a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }
      let kept = store.keptCopies.map { copy in
        let place: KeptPlace = same(copy.deletingLastPathComponent(), folder) ? .beside : same(copy.deletingLastPathComponent(), fallbacks[1]) ? .fallback : .elsewhere
        let name = copy.lastPathComponent
        let kind = name.wholeMatch(of: /notes\.([a-z]+)-\d{8}-\d{6}(?:-\d+)?\.md/).map { String($0.1) } ?? name
        return KeptView(place: place, kind: kind, bytes: files.contents(atPath: copy.path))
      }
      let failure: FailureView? = switch store.failure {
      case .unreadable: .unreadable
      case .unwritable: .unwritable
      case nil: nil
      }
      return StoreView(
        firstRun: store.isFirstRun, board: BoardSketch(store.board), file: file,
        link: try? files.destinationOfSymbolicLink(atPath: notes.path), failure: failure, kept: kept,
        lost: store.lostUnsavedNotes, backup: files.contents(atPath: target.path + ".bak"))
    }

    func clear() {
      for folder in [folder, fallbacks[1]] { chmod(folder.path, 0o755) }
      chmod(target.path, 0o644)
      try? FileManager.default.removeItem(at: dir)
    }
  }

  struct StoreDriver {
    var beforeLaunch: @MainActor (StoreScene) -> Void = { _ in }
    var afterEach: @MainActor (StoreScene) -> Void = { _ in }
    var undo = true
    var fallbacks = true
  }
}
