import AppKit
import MemoCore
import UniformTypeIdentifiers

extension UTType {
  static let memoNotes = UTType(exportedAs: "io.github.ikusaba-tohki-0415.memo.notes", conformingTo: .data)
}

/// A card drag is AppKit's own drag of one pasteboard item per file, as Finder drags several files. The first item also
/// holds the ids, as JSON under a type only MEMO understands, and the notes' text. Each file is the URL of a copy
/// (`AttachmentIntake.dragCopies`).
///
/// Measured with tests/probes/drop-files-lab.sh (2026-12-01): a page in Chrome takes every file, in order, and the text
/// from such a drag, and SwiftUI drop targets for the notes type take it. One SwiftUI `NSItemProvider` holds one file
/// URL, so it handed a page one file of two, with or without the legacy NSFilenamesPboardType.
/// The notes type alone reaches no SwiftUI drop target; beside plain text (drop-lab, 2026-11-20) or a file URL (the
/// dragout e2e moves a card that is only a picture, 2026-12-01) it does.
enum NoteDrag {
  static func items(for ids: [NoteID], text: String?, files: [URL]) -> [NSPasteboardItem] {
    let first = NSPasteboardItem()
    // The file before the text: a receiver that takes the first thing it can use, such as Finder, then gets the file,
    // not a clipping of the text. A chat page reads both.
    if let file = files.first { first.setString(file.absoluteString, forType: .fileURL) }
    let notes = Diagnostics.drag.withIntervalSignpost("encode") { (try? JSONEncoder().encode(ids)) ?? Data() }
    first.setData(notes, forType: NSPasteboard.PasteboardType(UTType.memoNotes.identifier))
    if let text { first.setString(text, forType: .string) }
    return [first] + files.dropFirst().map { file in
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: .fileURL)
      return item
    }
  }

  static func ids(from data: Data?) -> [NoteID] {
    data.flatMap { try? JSONDecoder().decode([NoteID].self, from: $0) } ?? []
  }

  /// Starts the drag of `items` from the card under `event`'s pointer, which sits at `pointer` within a card of `size`.
  /// The drag shows the card's own pixels. Nothing starts while the card is being edited, or while another card drag is
  /// under way: AppKit's drag loop takes the mouse, so the gesture that started it never ends. Each call, and each
  /// refusal with its reason, is a signpost (`Diagnostics.drag`).
  @MainActor static func begin(
    event: NSEvent?, editing: Bool, pointer: CGPoint, size: CGSize, items: () -> [NSPasteboardItem], ended: @escaping () -> Void
  ) {
    let signposter = Diagnostics.drag
    let age = event.map { (ProcessInfo.processInfo.systemUptime - $0.timestamp) * 1000 } ?? -1
    signposter.emitEvent(
      "gesture",
      "event=\(event?.type.rawValue ?? 0, privacy: .public) age=\(age, format: .fixed(precision: 1), privacy: .public) dragging=\(Source.shared.dragging, privacy: .public) editing=\(editing, privacy: .public)"
    )
    func refuse(_ reason: String) { signposter.emitEvent("refused", "reason=\(reason, privacy: .public)") }
    guard !editing else { return refuse("editing") }
    guard !Source.shared.dragging else { return refuse("dragging") }
    guard let event else { return refuse("noEvent") }
    guard event.type == .leftMouseDragged else { return refuse("eventType") }
    guard let view = event.window?.contentView else { return refuse("noView") }
    let interval = signposter.beginInterval("begin")
    let point = view.convert(event.locationInWindow, from: nil)
    let card = CGRect(
      x: point.x - pointer.x, y: view.isFlipped ? point.y - pointer.y : point.y - (size.height - pointer.y),
      width: size.width, height: size.height)
    let picture = signposter.withIntervalSignpost("cacheDisplay") {
      view.bitmapImageRepForCachingDisplay(in: card).map { bitmap in
        view.cacheDisplay(in: card, to: bitmap)
        let image = NSImage(size: card.size)
        image.addRepresentation(bitmap)
        return image
      }
    }
    let dragging = signposter.withIntervalSignpost("dragItems") { items() }.enumerated().map { index, item in
      let dragging = NSDraggingItem(pasteboardWriter: item)
      dragging.setDraggingFrame(card, contents: index == 0 ? picture : nil)
      return dragging
    }
    Source.shared.ended = ended
    signposter.withIntervalSignpost("beginDraggingSession") {
      _ = view.beginDraggingSession(with: dragging, event: event, source: Source.shared)
    }
    signposter.endInterval("begin", interval)
  }

  /// A card moves within the panel and is copied anywhere else, so a Finder folder copies its file.
  @MainActor final class Source: NSObject, NSDraggingSource {
    static let shared = Source()
    /// Called when the drag under way ends; nil while none is.
    var ended: (() -> Void)?
    var dragging: Bool { ended != nil }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
      context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
      Diagnostics.drag.emitEvent("sessionBegan")
    }

    /// Each pointer move the drag loop handles, where the drag image goes: the drag bench times how far it trails the
    /// pointer.
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
      Diagnostics.drag.emitEvent(
        "moved", "x=\(screenPoint.x, format: .fixed(precision: 1), privacy: .public) y=\(screenPoint.y, format: .fixed(precision: 1), privacy: .public)")
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
      Diagnostics.drag.emitEvent("sessionEnded", "operation=\(operation.rawValue, privacy: .public)")
      let ended = self.ended
      self.ended = nil
      ended?()
    }
  }
}
