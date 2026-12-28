import Foundation
import MemoEvents

/// Why the notes file and the board are out of step. Each case carries the system's description of the error.
public enum SyncFailure: Equatable, Sendable {
  /// Something is at the path but cannot be read, so nothing is written there until a read succeeds.
  case unreadable(String)
  /// The board could not be written. It keeps its unsaved changes and the next sync tries again.
  case unwritable(String)
}

/// The notes file and what MEMO last knew of it. `sync` reconciles a board with the disk and converges
/// however often it runs: it takes in outside edits first, then writes only a board with unsaved changes.
struct NotesFile {
  let url: URL
  /// Where a board that cannot be saved goes on quit when the notes folder will not take it either.
  let fallbackFolders: [URL]
  /// The text last read from or written to the file, to tell an outside edit from MEMO's own write.
  private var seen: String?
  /// `seen` as a board. Merges start from it, and a board that serializes differently has unsaved changes.
  private var base = Board()
  /// The first write of a launch first copies the file it replaces to `notes.md.bak`. Once per launch, not per
  /// write: saves follow every edit, so a per-write backup would trail the file by a keystroke, while this
  /// one keeps the file as the last session left it until MEMO starts again.
  private var backedUp = false
  /// The undecodable file last kept beside the notes, so retrying the sync does not keep it again.
  private var keptUndecodable: Data?
  /// The last sync found the file empty although it held notes, and left it for the next sync to confirm,
  /// since a writer that empties the file before writing it looks the same for a moment.
  private(set) var holdingEmptyRead = false
  private(set) var failure: SyncFailure?
  /// The last flush could neither save the board nor keep a copy of it anywhere.
  private(set) var lostUnsavedNotes = false
  /// Copies kept beside the file so nothing is lost: an original MEMO had to convert, an outside version
  /// that overlapped local edits, or a board that could not be saved before quitting, which may go to a
  /// fallback folder instead.
  private(set) var keptCopies: [URL] = []

  init(url: URL, fallbackFolders: [URL] = []) {
    self.url = url
    self.fallbackFolders = fallbackFolders
  }

  /// Where reads and writes go. Following the link keeps a symlinked notes file a symlink after a save.
  var target: URL { url.resolvingLinks }

  func hasUnsavedChanges(_ board: Board) -> Bool {
    MarkdownFile.serialize(board) != MarkdownFile.serialize(base)
  }

  /// Reads the file at launch. Nil means nothing is at the path, the only case that counts as a first run.
  mutating func load() -> Board? {
    if case .missing = Contents(of: target) { return nil }
    return sync(Board())
  }

  /// Takes in an outside edit, then writes the board if it has unsaved changes. Returns the board to show.
  mutating func sync(_ board: Board) -> Board {
    let target = target
    var board = board
    var rewrite = false
    var previous: Data?
    let heldEmptyRead = holdingEmptyRead
    holdingEmptyRead = false
    switch Contents(of: target) {
    case .missing:
      break
    case .unreadable(let error):
      failure = .unreadable(error.localizedDescription)
      Events.record(.notesTakeIn, .failed(.unreadable, error))
      return board
    case .undecodable(let bytes):
      if bytes != keptUndecodable, (try? keep(bytes, as: "unreadable")) != nil { keptUndecodable = bytes }
      let error = CocoaError(.fileReadUnknownStringEncoding, userInfo: [NSURLErrorKey: target])
      failure = .unreadable(error.localizedDescription)
      Events.record(.notesTakeIn, .failed(.undecodable))
      return board
    case .text(let text, let bytes, let isUTF8):
      if bytes.isEmpty, seen?.isEmpty == false, !heldEmptyRead {
        holdingEmptyRead = true
        return board
      }
      if text != seen {
        if !isUTF8 {
          do { try keep(bytes, as: "unreadable") } catch {
            failure = .unreadable(error.localizedDescription)
            Events.record(.notesTakeIn, .failed(.unreadable, error))
            return board
          }
        }
        board = takeIn(text, over: board)
      }
      rewrite = !isUTF8
      previous = isUTF8 ? bytes : nil
    }
    guard rewrite || hasUnsavedChanges(board) else {
      failure = nil
      return board
    }
    let start = ContinuousClock.now
    let text = MarkdownFile.serialize(board)
    do {
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !backedUp, let previous {
        do {
          try previous.write(to: target.appendingPathExtension("bak"), options: .atomic)
          Events.record(.notesBackup)
        } catch {
          Events.record(.notesBackup, .failed(.unwritable, error))
        }
      }
      backedUp = true
      try Data(text.utf8).write(to: target, options: .atomic)
      seen = text
      base = board
      failure = nil
      Events.record(.notesSave, since: start, count: board.allNotes.count)
    } catch {
      failure = .unwritable(error.localizedDescription)
      Events.record(.notesSave, .failed(.unwritable, error), since: start, count: board.allNotes.count)
    }
    return board
  }

  /// The last sync before quitting. A board that still cannot be saved is kept beside the file instead, or in
  /// the first fallback folder that takes it.
  mutating func flush(_ board: Board) -> Board {
    let start = ContinuousClock.now
    let board = sync(board)
    let bytes = Data(MarkdownFile.serialize(board).utf8)
    let folders = [target.deletingLastPathComponent()] + fallbackFolders
    let saved = !hasUnsavedChanges(board)
    let kept = saved || folders.contains { (try? keep(bytes, as: "unsaved", in: $0)) != nil }
    lostUnsavedNotes = !kept
    Events.record(.notesFlush, saved ? .ok : .failed(kept ? .unwritable : .notesLost), since: start)
    return board
  }

  /// Merges an outside edit into a board with unsaved changes. When both changed the same note, the
  /// outside version is also kept as it was, beside the file.
  private mutating func takeIn(_ text: String, over board: Board) -> Board {
    let theirs = MarkdownFile.parse(text)
    var merged = theirs
    if hasUnsavedChanges(board) {
      let result = Board.merge(base: base, ours: board, theirs: theirs)
      merged = result.board
      if result.conflicted { try? keep(Data(text.utf8), as: "conflict") }
    }
    seen = text
    base = theirs
    Events.record(.notesTakeIn, count: theirs.allNotes.count)
    return merged.keepingIDs(from: board)
  }

  /// Writes `bytes` beside the file, or in `folder`, as `notes.<kind>-<time>.md`, never replacing a file there.
  private mutating func keep(_ bytes: Data, as kind: String, in folder: URL? = nil) throws {
    let target = target
    let ext = target.pathExtension.isEmpty ? "" : "." + target.pathExtension
    let now = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
    let stamp = String(
      format: "%04ld%02ld%02ld-%02ld%02ld%02ld", now.year!, now.month!, now.day!, now.hour!, now.minute!, now.second!)
    for attempt in 1... {
      let suffix = attempt == 1 ? "" : "-\(attempt)"
      let name = "\(target.deletingPathExtension().lastPathComponent).\(kind)-\(stamp)\(suffix)\(ext)"
      let copy = (folder ?? target.deletingLastPathComponent()).appending(path: name)
      do {
        try bytes.write(to: copy, options: .withoutOverwriting)
        keptCopies.append(copy)
        Events.record(.notesKeepCopy)
        return
      } catch CocoaError.fileWriteFileExists where attempt < 100 {
        continue
      } catch {
        Events.record(.notesKeepCopy, .failed(.unwritable, error))
        throw error
      }
    }
  }
}

/// What is at the notes path. Only `.missing` means there is no file: any other failure to read leaves it alone.
private enum Contents {
  case missing
  case unreadable(any Error)
  /// Bytes that no encoding MEMO knows reads back exactly, so the file is treated as unreadable.
  case undecodable(Data)
  /// `isUTF8` is false when `text` came from another encoding, so `bytes` are the only exact copy of the file.
  case text(String, bytes: Data, isUTF8: Bool)

  init(of url: URL) {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      self = .missing
      return
    } catch {
      self = .unreadable(error)
      return
    }
    let afterMark = bytes.dropFirst(2)
    let readings: [(encoding: String.Encoding, bytes: Data)] =
      [(.utf8, bytes)]
      + (bytes.starts(with: [0xFE, 0xFF]) ? [(.utf16BigEndian, afterMark)] : [])
      + (bytes.starts(with: [0xFF, 0xFE]) ? [(.utf16LittleEndian, afterMark)] : [])
      + [(.shiftJIS, bytes), (.japaneseEUC, bytes)]
    for reading in readings {
      guard let text = String(data: reading.bytes, encoding: reading.encoding),
        text.data(using: reading.encoding) == reading.bytes
      else { continue }
      self = .text(text, bytes: bytes, isUTF8: reading.encoding == .utf8)
      return
    }
    self = .undecodable(bytes)
  }
}

extension URL {
  /// The file a chain of symlinks ends at, as an absolute standardized URL.
  var resolvingLinks: URL {
    var target = self
    for _ in 0..<32 {
      guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) else { break }
      target =
        destination.hasPrefix("/")
        ? URL(fileURLWithPath: destination)
        : target.deletingLastPathComponent().appending(path: destination)
    }
    return target.standardizedFileURL
  }
}
