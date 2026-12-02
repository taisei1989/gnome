// Where the session files live: next to the board (the dev board when `TASKBOARD_FILE` is set), ADR 0005 section 4.
//
//   <board dir>/sessions/<key>.json            one record per thread (<key>.lock is its flock lock)
//   <board dir>/sessions/config.json           optional {"enabled": true, "classifier": [...]}
//   <board dir>/sessions/spool/<ts>-<pid>-<rand>.json   events the front wrote and `session-hook --ingest` has not merged yet
//   <board dir>/sessions/hook.log              one line per decision or failure (rotated at 1 MiB)
//   <board dir>/sessions/runs-v1.jsonl         run records (docs/AUTOMATIONS.md), one per board change
//   <board dir>/automations/t3-sessions.json   the manifest that makes it visible in Settings > 定期実行

internal import Foundation
internal import TaskboardStore

struct SessionLayout: Equatable, Sendable {
  let boardDirectory: String

  init(boardDirectory: String) { self.boardDirectory = boardDirectory }

  /// From `TASKBOARD_FILE` / `HOME` exactly like the board itself.
  init(environment: [String: String]) {
    self.init(boardDirectory: StoreLocation.fromEnvironment(environment).directory)
  }

  var sessionsDirectory: String { boardDirectory + "/sessions" }
  var configPath: String { sessionsDirectory + "/config.json" }
  var logPath: String { sessionsDirectory + "/hook.log" }
  var runsPath: String { sessionsDirectory + "/runs-v1.jsonl" }
  var sweepStampPath: String { sessionsDirectory + "/sweep.stamp" }
  var sweepLockPath: String { sessionsDirectory + "/sweep.lock" }
  var runsLockPath: String { sessionsDirectory + "/runs.lock" }
  var spoolDirectory: String { sessionsDirectory + "/spool" }
  var automationsDirectory: String { boardDirectory + "/automations" }
  var manifestPath: String { automationsDirectory + "/t3-sessions.json" }

  func recordPath(forKey key: String) -> String {
    sessionsDirectory + "/" + SessionFiles.fileName(forKey: key) + ".json"
  }
  func recordLockPath(forKey key: String) -> String {
    sessionsDirectory + "/" + SessionFiles.fileName(forKey: key) + ".lock"
  }
  func workerLockPath(forKey key: String) -> String {
    sessionsDirectory + "/" + SessionFiles.fileName(forKey: key) + ".worker.lock"
  }
}
