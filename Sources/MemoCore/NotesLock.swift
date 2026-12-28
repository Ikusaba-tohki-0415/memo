import Foundation

/// An exclusive lock beside the notes file, held for the life of the process, so a second MEMO on the same
/// file can tell and step aside. The kernel releases it when the process exits, even after a crash.
public final class NotesLock {
  private let descriptor: Int32
  /// The errno that kept this one from taking the lock, nil when it holds it.
  public let failure: Int32?

  /// Nil only when another process holds the lock. Any other failure to take it says nothing about a second
  /// MEMO, so this one runs without the lock and logs why.
  public init?(notesURL: URL) {
    let target = NotesFile(url: notesURL).target
    let folder = target.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: ".\(target.lastPathComponent).lock").path
    descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
    if descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
      failure = nil
      return
    }
    let error = errno
    if error == EWOULDBLOCK {
      close(descriptor)
      return nil
    }
    failure = error
    NSLog("MEMO runs without the single-instance lock: \(String(cString: strerror(error)))")
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
  }
}
