// The tracked pull requests of every record, per linked task: built ONCE per worker run (lazily, on the first plan that
// needs it) or once per sweep, instead of re-reading every record file for every plan. A merge completes the task only
// when no other tracked pull request of it is open (G4), and "other" means other records too.

internal import Synchronization

final class PullRequestIndex: Sendable {
  struct Entry: Equatable, Sendable {
    var taskId: String
    var prs: [TrackedPullRequest]
  }

  private let state: Mutex<[String: Entry]?>
  private let load: @Sendable () -> [SessionRecord]

  /// Reads the records on first use.
  init(store: SessionStore) {
    state = Mutex(nil)
    load = { store.loadAll() }
  }

  /// Reads the records with `load`, once, on first use.
  init(load: @escaping @Sendable () -> [SessionRecord]) {
    state = Mutex(nil)
    self.load = load
  }

  /// From records the caller has already read (the sweep).
  init(records: [SessionRecord]) {
    state = Mutex(Self.entries(of: records))
    load = { records }
  }

  private static func entries(of records: [SessionRecord]) -> [String: Entry] {
    var entries: [String: Entry] = [:]
    for record in records { if let entry = entry(of: record) { entries[record.key] = entry } }
    return entries
  }

  private static func entry(of record: SessionRecord) -> Entry? {
    guard let link = record.link, !record.prs.isEmpty else { return nil }
    return Entry(taskId: link.taskId, prs: record.prs)
  }

  /// The pull requests of every record but `key`, per task id.
  func others(excluding key: String) -> [String: [TrackedPullRequest]] {
    state.withLock { entries in
      let all = entries ?? Self.entries(of: load())
      entries = all
      var byTask: [String: [TrackedPullRequest]] = [:]
      for (other, entry) in all where other != key { byTask[entry.taskId, default: []].append(contentsOf: entry.prs) }
      return byTask
    }
  }

  /// What a record holds now (the sweep, after a pass changed it).
  func refresh(_ record: SessionRecord) {
    state.withLock { entries in
      var all = entries ?? Self.entries(of: load())
      all[record.key] = Self.entry(of: record)
      entries = all
    }
  }
}
