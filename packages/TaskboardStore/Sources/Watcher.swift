// Change detection primitive for `TaskboardStore.events()`: a kqueue watch on the DIRECTORY (an atomic tmp+rename
// is a write to the directory, observed in about 18 ms) plus a timer floor, so a missed kernel event costs at most
// one floor period (the reference polled every 1500 ms).

internal import Darwin
internal import Dispatch

/// What woke the watcher.
enum WatchTrigger: Sendable {
  /// The directory changed (or the watcher just started).
  case directory
  /// The floor timer fired.
  case floor
}

/// Calls `onTrigger` on every directory event and on every floor tick. Triggers carry no information: the
/// receiver compares fingerprints, so a duplicate or a spurious trigger is harmless.
// SAFETY: every stored property is read and written only on `queue` (the initializer hands the setup over to it).
final class DirectoryWatcher: @unchecked Sendable {
  private let queue = DispatchQueue(label: "taskboard.directory-watcher")
  private let directory: String
  private let onTrigger: @Sendable (WatchTrigger) -> Void
  private var source: (any DispatchSourceFileSystemObject)?
  private var timer: (any DispatchSourceTimer)?
  private var cancelled = false

  init(directory: String, floor: Duration, onTrigger: @escaping @Sendable (WatchTrigger) -> Void) {
    self.directory = directory
    self.onTrigger = onTrigger
    queue.async { [self] in
      openSource()
      let timer = DispatchSource.makeTimerSource(queue: queue)
      let period = DispatchTimeInterval.milliseconds(Int(floor.milliseconds))
      timer.schedule(deadline: .now() + period, repeating: period)
      timer.setEventHandler { [self] in
        if source == nil { openSource() }  // the directory may not have existed yet
        onTrigger(.floor)
      }
      timer.resume()
      self.timer = timer
      onTrigger(.directory)
    }
  }

  func cancel() {
    queue.async { [self] in
      cancelled = true
      source?.cancel()
      source = nil
      timer?.cancel()
      timer = nil
    }
  }

  /// Opens the directory for events; silently does nothing while it does not exist (the next tick retries).
  private func openSource() {
    guard !cancelled, source == nil else { return }
    let fd = open(directory, O_EVTONLY)
    guard fd >= 0 else { return }
    let watched = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .link, .delete, .rename], queue: queue)
    watched.setEventHandler { [self] in
      // The directory itself went away or was replaced: drop the watch, the next tick opens the new one.
      if !watched.data.isDisjoint(with: [.delete, .rename]) {
        watched.cancel()
        source = nil
      }
      onTrigger(.directory)
    }
    watched.setCancelHandler { close(fd) }
    watched.resume()
    source = watched
  }
}
