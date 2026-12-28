import AppKit
import MemoCore
import MemoEvents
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

  /// The widest a drag image gets, in points. The card's snapshot is drawn on the main thread before the session can
  /// begin, in about 6 ms plus time in proportion to its pixels: 17 ms for a 316 pt picture card on a Retina screen,
  /// 8 ms at 160 pt. At 160 pt a cold grab of a picture or sketch card moved its image 17 to 19 ms sooner, about one
  /// frame (image-size ablation, 2026-12-13).
  static let imageWidth: CGFloat = 160

  /// The card's own pixels as a drag image, scaled down to `imageWidth` when the card is wider, and the frame to show
  /// it in: the card's rect scaled about `point`, so the spot the pointer grabbed stays under the pointer.
  @MainActor static func picture(of view: NSView, card: CGRect, at point: CGPoint) -> (frame: CGRect, image: NSImage)? {
    let scale = min(1, imageWidth / card.width)
    let frame = CGRect(
      x: point.x - (point.x - card.minX) * scale, y: point.y - (point.y - card.minY) * scale,
      width: card.width * scale, height: card.height * scale)
    // A bitmap of the frame's size in the view's own color space, drawn with the card's whole rect.
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: frame) else { return nil }
    bitmap.size = card.size
    view.cacheDisplay(in: card, to: bitmap)
    bitmap.size = frame.size
    let image = NSImage(size: frame.size)
    image.addRepresentation(bitmap)
    return (frame, image)
  }

  /// Why the gesture under way got no drag. SwiftUI asks again on each pointer move of one gesture, so it is recorded
  /// once, when the gesture ends (`gestureEnded`), unless a later ask began the drag.
  @MainActor private static var refusal: Outcome?

  /// The pointer came up without AppKit's drag loop having taken the mouse, which a drag that began does.
  @MainActor static func gestureEnded() {
    if let refusal { Events.record(.cardDrag, refusal) }
    refusal = nil
  }

  /// Starts the drag of `items` from the card under `event`'s pointer, which sits at `pointer` within a card of `size`.
  /// The drag shows the card's own pixels (`picture`). Nothing starts while the card is being edited, or while another
  /// card drag is under way: AppKit's drag loop takes the mouse, so the gesture that started it never ends. Each call,
  /// and each refusal with its reason, is a signpost (`Diagnostics.drag`).
  @MainActor static func begin(
    event: NSEvent?, editing: Bool, pointer: CGPoint, size: CGSize, items: () -> [NSPasteboardItem], ended: @escaping () -> Void
  ) {
    let signposter = Diagnostics.drag
    let age = event.map { (ProcessInfo.processInfo.systemUptime - $0.timestamp) * 1000 } ?? -1
    signposter.emitEvent(
      "gesture",
      "event=\(event?.type.rawValue ?? 0, privacy: .public) age=\(age, format: .fixed(precision: 1), privacy: .public) dragging=\(Source.shared.dragging, privacy: .public) editing=\(editing, privacy: .public)"
    )
    func refuse(_ reason: String, _ outcome: Outcome = .failed(.dragNotStarted)) {
      signposter.emitEvent("refused", "reason=\(reason, privacy: .public)")
      refusal = outcome
    }
    guard !editing else { return refuse("editing", .skipped(.editing)) }
    guard !Source.shared.dragging else { return refuse("dragging", .skipped(.busy)) }
    guard let event else { return refuse("noEvent") }
    guard event.type == .leftMouseDragged else { return refuse("eventType") }
    guard let view = event.window?.contentView else { return refuse("noView") }
    refusal = nil
    let interval = signposter.beginInterval("begin")
    let point = view.convert(event.locationInWindow, from: nil)
    let card = CGRect(
      x: point.x - pointer.x, y: view.isFlipped ? point.y - pointer.y : point.y - (size.height - pointer.y),
      width: size.width, height: size.height)
    let picture = signposter.withIntervalSignpost("cacheDisplay") { Self.picture(of: view, card: card, at: point) }
    let dragging = signposter.withIntervalSignpost("dragItems") { items() }.enumerated().map { index, item in
      let dragging = NSDraggingItem(pasteboardWriter: item)
      dragging.setDraggingFrame(picture?.frame ?? card, contents: index == 0 ? picture?.image : nil)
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
      // What SwiftUI asked for while this drag ran was this drag.
      NoteDrag.refusal = nil
      Events.record(.cardDrag, operation.isEmpty ? .skipped(.noReceiver) : .ok)
    }
  }
}
