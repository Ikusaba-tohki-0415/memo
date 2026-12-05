import AppKit
import MemoCore
import UniformTypeIdentifiers

extension UTType {
  static let memoNotes = UTType(exportedAs: "io.github.ikusaba-tohki-0415.memo.notes", conformingTo: .data)
}

/// A card drag is AppKit's own drag of one pasteboard item per file, as Finder drags several files. The first item also
/// holds the ids, as JSON under a type only MEMO understands, and the notes' text. Each file is the URL of a copy
/// (`AttachmentIntake.dragCopy`).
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
    first.setData((try? JSONEncoder().encode(ids)) ?? Data(), forType: NSPasteboard.PasteboardType(UTType.memoNotes.identifier))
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
  /// The drag shows the card's own pixels. Nothing starts while another card drag is under way: AppKit's drag loop
  /// takes the mouse, so the gesture that started it never ends.
  @MainActor static func begin(event: NSEvent?, pointer: CGPoint, size: CGSize, items: () -> [NSPasteboardItem]) {
    guard !Source.shared.dragging, let event, event.type == .leftMouseDragged, let view = event.window?.contentView else { return }
    let point = view.convert(event.locationInWindow, from: nil)
    let card = CGRect(
      x: point.x - pointer.x, y: view.isFlipped ? point.y - pointer.y : point.y - (size.height - pointer.y),
      width: size.width, height: size.height)
    let picture = view.bitmapImageRepForCachingDisplay(in: card).map { bitmap in
      view.cacheDisplay(in: card, to: bitmap)
      let image = NSImage(size: card.size)
      image.addRepresentation(bitmap)
      return image
    }
    let dragging = items().enumerated().map { index, item in
      let dragging = NSDraggingItem(pasteboardWriter: item)
      dragging.setDraggingFrame(card, contents: index == 0 ? picture : nil)
      return dragging
    }
    Source.shared.dragging = true
    view.beginDraggingSession(with: dragging, event: event, source: Source.shared)
  }

  /// A card moves within the panel and is copied anywhere else, so a Finder folder copies its file.
  @MainActor final class Source: NSObject, NSDraggingSource {
    static let shared = Source()
    var dragging = false

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
      context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
      dragging = false
    }
  }
}
