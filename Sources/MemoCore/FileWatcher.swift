import Foundation

/// Watches one path across atomic replaces, deletes and restores. A rename or delete re-opens whatever
/// is at the path, and a file that shows up again after the path was empty counts as a change.
@MainActor
public final class FileWatcher {
  private let url: URL
  private let onChange: () -> Void
  private var source: DispatchSourceFileSystemObject?

  public init(url: URL, onChange: @escaping () -> Void) {
    self.url = url
    self.onChange = onChange
    arm()
  }

  /// A source left running keeps its descriptor open after the watcher is gone.
  deinit { source?.cancel() }

  @discardableResult
  private func arm() -> Bool {
    source?.cancel()
    source = nil
    let fd = open(url.path, O_EVTONLY)
    guard fd >= 0 else {
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(500))
        guard let self, self.arm() else { return }
        self.onChange()
      }
      return false
    }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let current = self.source else { return }
        if !current.data.isDisjoint(with: [.delete, .rename]) { self.arm() }
        self.onChange()
      }
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    self.source = source
    return true
  }
}
