// The record store: one JSON file per thread, atomic tmp+rename writes, and a flock(2) lock per record that is held only
// for a read-modify-write of this small file (the kernel drops it when the holder dies: no staleness, no stealing). Never the board lock (ADR 1: the front never waits on the board).

internal import Darwin
internal import Foundation

struct SessionStore: Sendable {
  let layout: SessionLayout

  enum Loaded: Equatable {
    case missing
    case record(SessionRecord)
    /// The file exists but is not a record; the text says why.
    case corrupt(String)
  }

  static func encode(_ record: SessionRecord) throws -> [UInt8] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return Array(try encoder.encode(record)) + [0x0A]
  }

  static func decode(_ bytes: [UInt8]) throws -> SessionRecord {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SessionRecord.self, from: Data(bytes))
  }

  /// Lock-free read: writers replace the file atomically.
  func load(key: String) -> Loaded {
    guard let bytes = SessionFiles.read(layout.recordPath(forKey: key)) else { return .missing }
    do { return .record(try Self.decode(bytes)) } catch { return .corrupt("\(error)") }
  }

  /// Every readable record, oldest first by creation. Unreadable files are skipped (`corrupt` lists them for `status`).
  func loadAll() -> [SessionRecord] {
    var records: [SessionRecord] = []
    for name in SessionFiles.list(layout.sessionsDirectory) where name.hasSuffix(".json") && name != "config.json" {
      guard let bytes = SessionFiles.read(layout.sessionsDirectory + "/" + name),
        let record = try? Self.decode(bytes)
      else { continue }
      records.append(record)
    }
    return records.sorted { ($0.createdAt, $0.key) < ($1.createdAt, $1.key) }
  }

  /// File names that look like records but do not decode.
  func corruptFiles() -> [String] {
    SessionFiles.list(layout.sessionsDirectory).filter { name in
      guard name.hasSuffix(".json"), name != "config.json" else { return false }
      guard let bytes = SessionFiles.read(layout.sessionsDirectory + "/" + name) else { return false }
      return (try? Self.decode(bytes)) == nil
    }
  }

  /// What `update` did.
  enum Outcome: Equatable {
    case unchanged(SessionRecord?)
    case saved(SessionRecord)
    /// The lock could not be taken in time.
    case busy
    case failed(String)
  }

  /// Lock, read the FRESH record, let `body` change it, write it back when `body` returns true.
  /// A missing (or corrupt: replaced, the caller logs through `note`) record starts from `create()`; without `create`
  /// a missing record is `.unchanged(nil)`.
  func update(
    key: String, create: (() -> SessionRecord)?, lockTimeout: TimeInterval = 2,
    note: ((String) -> Void)? = nil, _ body: (inout SessionRecord) -> Bool
  ) -> Outcome {
    do {
      try SessionFiles.ensureDirectory(layout.sessionsDirectory, mode: 0o700)
    } catch {
      return .failed("\(error)")
    }
    guard let lock = FileLock.acquire(path: layout.recordLockPath(forKey: key), timeout: lockTimeout) else {
      return .busy
    }
    defer { lock.release() }
    var record: SessionRecord
    switch load(key: key) {
    case .record(let existing): record = existing
    case .missing:
      guard let create else { return .unchanged(nil) }
      record = create()
    case .corrupt(let reason):
      note?("record \(key) unreadable (\(reason)); starting a new one")
      guard let create else { return .unchanged(nil) }
      record = create()
    }
    guard body(&record) else { return .unchanged(record) }
    do {
      try SessionFiles.writeAtomically(layout.recordPath(forKey: key), bytes: try Self.encode(record), mode: 0o600)
      return .saved(record)
    } catch {
      return .failed("\(error)")
    }
  }

  func delete(key: String) {
    SessionFiles.remove(layout.recordPath(forKey: key))
  }

  /// Forgets the records ADR 3 says to: untouched for 30 days AND without a pull request that is still open or a draft.
  /// Each one is judged again under its own record lock (the front or a worker may have touched it since the listing),
  /// and a record whose lock is busy is left for the next sweep. Returns the keys removed.
  @discardableResult
  func prune(now: Date, records: [SessionRecord]? = nil) -> [String] {
    var removed: [String] = []
    for listed in records ?? loadAll() {
      guard isPrunable(listed, now: now) else { continue }
      guard let lock = FileLock.acquire(path: layout.recordLockPath(forKey: listed.key), timeout: 0.5) else { continue }
      defer { lock.release() }
      // The fresh record decides; one that cannot be read any more is not ours to judge.
      guard case .record(let fresh) = load(key: listed.key), isPrunable(fresh, now: now) else { continue }
      delete(key: fresh.key)
      // The lock file goes with it (while we hold it: a waiter notices the inode changed). The worker's lock file is
      // removed only when no worker holds it.
      unlink(layout.recordLockPath(forKey: fresh.key))
      if let worker = FileLock.acquire(path: layout.workerLockPath(forKey: fresh.key), timeout: 0) {
        unlink(layout.workerLockPath(forKey: fresh.key))
        worker.release()
      }
      removed.append(fresh.key)
    }
    return removed
  }

  private func isPrunable(_ record: SessionRecord, now: Date) -> Bool {
    !record.hasOpenPullRequest && now.timeIntervalSince(record.lastActivity) > SessionLimits.pruneAfter
  }
}
