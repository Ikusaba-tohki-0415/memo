import AppKit
import MemoCore
import MemoEvents
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  /// A file another app promises to write once it is dropped. Browsers offer a picture dragged out of a page this way,
  /// with the page's URL beside it and no file URL or image data, so a panel that takes only files and pictures took
  /// nothing from Chrome. It is the pasteboard type NSFilePromiseReceiver reads.
  static let promisedFile = UTType("com.apple.pasteboard.promised-file-content-type")!

  /// What the panel's drop targets register for besides notes and text.
  static let attachable: [UTType] = [.fileURL, .image, .promisedFile]
  /// The composer and the panel's background also take dropped text.
  static let attachableOrText: [UTType] = attachable + [.plainText]
  /// A card takes notes being moved and files for itself.
  static let notesOrAttachable: [UTType] = [.memoNotes] + attachable
}

/// The file promises on the drag pasteboard of the drag under way.
@MainActor
enum DragPromises {
  static var present: Bool { NSPasteboard(name: .drag).canReadObject(forClasses: [NSFilePromiseReceiver.self]) }

  static func receivers() -> [NSFilePromiseReceiver] {
    NSPasteboard(name: .drag).readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
  }
}

/// What a drag may carry for the panel to attach: files, pictures with no file behind them, or files promised.
extension DropInfo {
  @MainActor var carriesFiles: Bool {
    (hasItemsConforming(to: [.fileURL, .image]) || DragPromises.present) && !hasItemsConforming(to: [.memoNotes])
  }

  /// Every item's types, read from the drag pasteboard, for the drop log. Not from SwiftUI's item providers: asking them
  /// for every item of a Chrome picture drag raised "Could not get filename from URL:" and cancelled the drop
  /// (tests/probes/drop-lab.swift, 2026-11-18).
  @MainActor var typeSummary: String {
    (NSPasteboard(name: .drag).pasteboardItems ?? []).map { "[" + $0.types.map(\.rawValue).joined(separator: ",") + "]" }.joined(separator: " ")
  }
}

/// A text field's editor takes whatever is dropped on it, a file as its path typed into the text, and a drag from
/// Finder carries the path as text too, so dropping a file on a focused composer would type its path instead of
/// attaching it. The editor takes no drops while a drag is under way, and the panel's own drop targets take them
/// instead. AppKit gives the editor its drop types back without a notification, so they are taken away again when
/// a drag starts, which another app's drag shows as a change of the drag pasteboard.
@MainActor
final class FieldEditorDrops: NSObject {
  private weak var window: NSWindow?
  private var seenDrag = NSPasteboard(name: .drag).changeCount
  /// Held for as long as the panel lives.
  private var monitor: Any?

  init(window: NSWindow) {
    self.window = window
    super.init()
    for name in [NSText.didBeginEditingNotification, NSTextView.didChangeSelectionNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(editorChanged(_:)), name: name, object: nil)
    }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
      MainActor.assumeIsolated { self?.mouseDragged() }
    }
  }

  @objc private func editorChanged(_ note: Notification) {
    guard let editor = note.object as? NSTextView, editor.isFieldEditor, editor.window === window else { return }
    Self.refuseDrops(editor)
  }

  private func mouseDragged() {
    let count = NSPasteboard(name: .drag).changeCount
    guard count != seenDrag else { return }
    seenDrag = count
    if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor { Self.refuseDrops(editor) }
  }

  static func refuseDrops(_ editor: NSTextView) {
    if !editor.registeredDraggedTypes.isEmpty { editor.unregisterDraggedTypes() }
  }
}

/// Files dropped on the composer, or anywhere in the panel that is not a card, and text dropped there too, which the
/// composer's own text field no longer takes.
struct FileDropDelegate: DropDelegate {
  let model: PanelModel
  let target: AttachTarget
  var takesText = false

  func validateDrop(info: DropInfo) -> Bool {
    // A card carries its text too, so the panel's own card drags are refused here, or a card dropped on the composer
    // would type its own text.
    let valid = info.carriesFiles || (takesText && info.hasItemsConforming(to: [.plainText]) && !info.hasItemsConforming(to: [.memoNotes]))
    if !valid {
      Diagnostics.drop.notice("\(String(describing: target), privacy: .public) refused types=\(info.typeSummary, privacy: .public)")
    }
    return valid
  }

  func dropEntered(info: DropInfo) {
    Diagnostics.drop.notice(
      "entered \(String(describing: target), privacy: .public) carriesFiles=\(info.carriesFiles, privacy: .public) types=\(info.typeSummary, privacy: .public)"
    )
    model.state.attachDrop = target
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    if model.state.attachDrop != target { model.state.attachDrop = target }
    return DropProposal(operation: .copy)
  }

  func dropExited(info: DropInfo) { if model.state.attachDrop == target { model.state.attachDrop = nil } }

  func performDrop(info: DropInfo) -> Bool {
    Diagnostics.drop.notice(
      "perform \(String(describing: target), privacy: .public) carriesFiles=\(info.carriesFiles, privacy: .public) types=\(info.typeSummary, privacy: .public)"
    )
    if info.carriesFiles {
      // Read now, while the drop is under way. SwiftUI's providers fail a browser's picture: the file provider it makes
      // from the browser's promise has no types, and the picture provider answers -1000, inside this call or after it.
      let items = AttachmentIntake.droppedItems(from: NSPasteboard(name: .drag))
      // A promise only when nothing else is there, and never Chrome's (DropContents.take): receiving it raises.
      let takes = items.map(DropContents.take)
      let promised = takes.contains(.promise) && takes.allSatisfy { $0 == .promise || $0 == .nothing } ? DragPromises.receivers() : []
      model.drop(items, promises: promised.isEmpty ? nil : AttachmentIntake.PromisedFiles(promised), onto: target)
      return true
    }
    guard takesText, let provider = info.itemProviders(for: [.plainText]).first else {
      Events.record(.textDrop, .failed(.nothingUsable))
      return false
    }
    model.dropText(provider)
    return true
  }
}

/// Notes dragged to a new place, and, on a card, files dragged onto it to attach them.
struct NoteDropDelegate: DropDelegate {
  let model: PanelModel
  /// Set on a card. A section heading takes notes only.
  var files: AttachTarget?
  let placement: (CGPoint) -> Placement?

  private func takesFiles(_ info: DropInfo) -> FileDropDelegate? {
    files.flatMap { info.carriesFiles ? FileDropDelegate(model: model, target: $0) : nil }
  }

  func validateDrop(info: DropInfo) -> Bool {
    let valid = info.hasItemsConforming(to: [.memoNotes]) || takesFiles(info) != nil
    if !valid { Diagnostics.drop.notice("card refused types=\(info.typeSummary, privacy: .public)") }
    return valid
  }

  func dropEntered(info: DropInfo) {
    Diagnostics.drop.notice("notes entered at \(Int(info.location.y), privacy: .public) types=\(info.typeSummary, privacy: .public)")
    if let files = takesFiles(info) { files.dropEntered(info: info) } else { aim(at: info.location) }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    if let files = takesFiles(info) { return files.dropUpdated(info: info) }
    aim(at: info.location)
    return DropProposal(operation: .move)
  }

  func dropExited(info: DropInfo) {
    model.aim(nil)
    takesFiles(info)?.dropExited(info: info)
  }

  func performDrop(info: DropInfo) -> Bool {
    if let files = takesFiles(info) { return files.performDrop(info: info) }
    model.aim(nil)
    let target = placement(info.location)
    let provider = info.itemProviders(for: [.memoNotes]).first
    Diagnostics.drop.notice(
      "notes perform at \(Int(info.location.y), privacy: .public) target=\(target.map { "\($0)" } ?? "none", privacy: .public) provider=\(provider != nil, privacy: .public)")
    guard let target, let provider else {
      Events.record(.noteMove, .failed(.nothingUsable))
      return false
    }
    let model = model
    _ = provider.loadDataRepresentation(for: .memoNotes) { data, error in
      let ids = NoteDrag.ids(from: data)
      if ids.isEmpty { Events.record(.noteMove, .failed(data == nil ? .unreadable : .undecodable, error.map { SystemCode($0) })) }
      Task { @MainActor in model.drop(ids, at: target) }
    }
    return true
  }

  private func aim(at location: CGPoint) { model.aim(placement(location)) }
}

struct InsertionLine: View {
  var body: some View {
    Capsule()
      .fill(Color.memoAccent)
      .frame(height: 2)
      .padding(.horizontal, 2)
      .allowsHitTesting(false)
  }
}

/// The insertion line, while notes dragged over the panel would go to `placement`. A view of its own, so a new drop
/// target redraws these and not the cards around them.
struct InsertionMark: View {
  let model: PanelModel
  let placement: Placement

  var body: some View {
    if model.dropTarget == placement { InsertionLine() }
  }
}
