import AppKit
import ImageIO
import MemoCore
import MemoEvents
import SwiftUI

/// The attachments of a note, or the ones waiting in the composer, as tiles that wrap onto further rows.
struct AttachmentStrip: View {
  let model: PanelModel
  let attachments: [Attachment]
  /// The note that holds them, or nil in the composer, where there is no note yet to put an edited picture in.
  var note: NoteID?
  /// Set for the composer, where each tile can be taken back before the note is saved.
  var remove: ((Attachment) -> Void)?
  /// The note is nothing but its attachments.
  var isOnlyContent = false

  var body: some View {
    let side = AttachmentTile.side
    Group {
      if let only = attachments.first, attachments.count == 1, only.kind == .image, isOnlyContent {
        // A note that is one picture, such as a drawing, shows it large enough to read.
        AttachmentTile(model: model, attachment: only, note: note, remove: nil, isLarge: true)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: side, maximum: side), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
          ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
            AttachmentTile(model: model, attachment: attachment, note: note, remove: remove)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A square tile, or for a note that is one picture the card's whole width at the picture's shape, never taller than
/// `maxHeight`.
struct TileSize: ViewModifier {
  static let maxHeight: CGFloat = 220
  let isLarge: Bool
  let aspect: CGFloat?

  func body(content: Content) -> some View {
    if isLarge {
      content.frame(maxWidth: .infinity).aspectRatio(aspect ?? 1.5, contentMode: .fit).frame(maxHeight: Self.maxHeight)
    } else {
      content.frame(width: AttachmentTile.side, height: AttachmentTile.side)
    }
  }
}

/// A click or a double click on a tile only selects its card. The file opens only from the tile's menu: a click that
/// opened it, or a double click that opened the note's Markdown for editing, got in the way of selecting and dragging
/// cards. Edit on a picture in a note opens it in the drawing window, and Open opens it in its app, such as Preview.
/// Edit on anything else, or on a picture still in the composer, opens it in its app.
struct AttachmentTile: View {
  static let side: CGFloat = 72

  let model: PanelModel
  let attachment: Attachment
  var note: NoteID?
  var remove: ((Attachment) -> Void)?
  var isLarge = false
  @State private var thumbnail: NSImage?
  /// A picture the system cannot decode, such as an SVG, ends up shown as a file once decoding has failed.
  @State private var decoding = true

  var body: some View {
    let url = model.store.attachments.fileURL(for: attachment)
    let exists = FileManager.default.fileExists(atPath: url.path)
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    ZStack {
      shape.fill(Color.primary.opacity(0.06))
      if !exists {
        label(symbol: "exclamationmark.triangle", detail: "Missing")
      } else if attachment.kind == .image, let thumbnail {
        // A square tile crops to fill. A picture shown on its own is shown whole.
        if isLarge { Image(nsImage: thumbnail).resizable().scaledToFit() } else { Image(nsImage: thumbnail).resizable().scaledToFill() }
      } else if attachment.kind == .image, decoding {
        Image(systemName: "photo").foregroundStyle(.tertiary)
      } else {
        fileLabel(url)
      }
    }
    .modifier(TileSize(isLarge: isLarge, aspect: isLarge && exists ? Thumbnails.aspect(of: url) : nil))
    .clipShape(shape)
    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    .contentShape(shape)
    // Takes the double click from the card, which would edit the note.
    .onTapGesture(count: 2) {}
    .help(exists ? attachment.label : "\(attachment.label) is missing from the attachments folder")
    .task(id: exists ? url : nil) {
      thumbnail = nil
      decoding = true
      thumbnail = await Thumbnails.image(for: exists && attachment.kind == .image ? url : nil)
      decoding = false
    }
    .contextMenu {
      if exists {
        Button("Edit") { edit(url) }
        if drawsOnPicture { Button("Open") { openInApp(url) } }
        Button("Copy Full Path") { model.copyPath(of: attachment) }
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([url])
          Events.record(.attachmentReveal)
        }
      }
      if let remove { Button("Remove") { remove(attachment) } }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(attachment.kind == .image ? "Image" : "File") attachment \(attachment.label)\(exists ? "" : ", missing")")
    .accessibilityIdentifier("attachment")
    .accessibilityAction(named: "Edit") { if exists { edit(url) } }
    // After the tile's own accessibility element, so the remove button is a separate element a screen reader can reach.
    .overlay(alignment: .topTrailing) { if let remove { removeButton(remove) } }
  }

  /// A picture the system decoded for its thumbnail, in a note it can go back into once it is drawn on.
  private var drawsOnPicture: Bool { note != nil && attachment.kind == .image && thumbnail != nil }

  private func edit(_ url: URL) {
    if drawsOnPicture, let note { model.editPicture(attachment, in: note) } else { openInApp(url) }
  }

  private func openInApp(_ url: URL) {
    Events.record(.attachmentOpen, NSWorkspace.shared.open(url) ? .ok : .failed(.openFailed))
  }

  private func fileLabel(_ url: URL) -> some View {
    VStack(spacing: 3) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 30, height: 30)
      Text(attachment.label).font(.system(size: 9.5)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
    }
    .padding(4)
  }

  private func label(symbol: String, detail: String) -> some View {
    VStack(spacing: 3) {
      Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.secondary)
      Text(attachment.label).font(.system(size: 9.5)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
      Text(detail).font(.system(size: 9)).foregroundStyle(.secondary)
    }
    .padding(4)
  }

  private func removeButton(_ remove: @escaping (Attachment) -> Void) -> some View {
    Button { remove(attachment) } label: {
      Image(systemName: "xmark.circle.fill")
        .font(.system(size: 14))
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, Color.black.opacity(0.55))
        .shadow(color: .black.opacity(0.35), radius: 1)
        .padding(3)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Remove \(attachment.label)")
    .accessibilityIdentifier("remove-attachment")
  }
}

/// Small pictures for the tiles, decoded off the main thread and kept until the file changes.
@MainActor
enum Thumbnails {
  private static let cache = NSCache<NSString, NSImage>()

  static func image(for url: URL?) async -> NSImage? {
    guard let url else { return nil }
    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
    let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let decoded = await decode(url)
    guard let decoded else { return nil }
    let image = NSImage(cgImage: decoded.image, size: NSSize(width: decoded.image.width / 2, height: decoded.image.height / 2))
    cache.setObject(image, forKey: key)
    return image
  }

  private static let shapes = NSCache<NSString, NSNumber>()

  /// Width over height of the picture in the file as shown, or nil when it cannot be read.
  static func aspect(of url: URL) -> CGFloat? {
    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
    let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)" as NSString
    if let hit = shapes.object(forKey: key) { return hit.doubleValue > 0 ? CGFloat(hit.doubleValue) : nil }
    let aspect = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(PictureShape.aspect) ?? 0
    shapes.setObject(NSNumber(value: aspect), forKey: key)
    return aspect > 0 ? CGFloat(aspect) : nil
  }

  private struct Decoded: @unchecked Sendable { let image: CGImage }

  private static func decode(_ url: URL) async -> Decoded? {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async { continuation.resume(returning: thumbnail(of: url).map(Decoded.init)) }
    }
  }

  /// Twice the largest tile's width in pixels, so it stays sharp on a Retina screen.
  private nonisolated static func thumbnail(of url: URL) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 360,
    ]
    return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
  }
}
