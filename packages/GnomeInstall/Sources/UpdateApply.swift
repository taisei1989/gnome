// The apply half of the updater, run by the NEW bundle's own helper after the old app has exited (a running app cannot
// safely overwrite its own bundle, and a swap that fails halfway must be undoable):
//
//   1. preconditions, nothing touched: the staged bundle is a Gnome bundle, the target is a Gnome bundle (or absent),
//      its folder is writable
//   2. wait for the app's pid to disappear (nothing touched if it does not)
//   3. move the target aside (`Gnome.app.old-<stamp>`, same folder, same volume), copy the staged bundle next to the
//      target first when staging is on another volume, move the staged bundle in, `/usr/bin/open` the target
//   4. any failure after the wait: the new bundle is moved away, the old one is moved back, and (with --relaunch) the old
//      app is opened again; the old bundle is removed only when the new one is in and launched
//
// Every step is a line in `update.log`: this process outlives the app and the log is its only voice.

internal import Darwin
internal import Foundation

/// The system calls `apply` makes, so a test can make one of them fail, or a pid linger, without touching anything real.
struct ApplyHooks {
  var rename: (_ from: String, _ to: String) throws(InstallError) -> Void
  var open: (_ path: String) -> Bool
  var isAlive: (_ pid: Int32) -> Bool
  var sleep: (_ seconds: Double) -> Void
  var now: () -> Date
  var sameVolume: (_ a: String, _ b: String) -> Bool

  static var system: ApplyHooks {
    ApplyHooks(
      rename: { from, to throws(InstallError) in
        if Darwin.rename(from, to) != 0 {
          throw .io("cannot move \(from) to \(to): \(String(cString: strerror(errno)))")
        }
      },
      open: { path in
        guard
          let result = try? Spawner.run("/usr/bin/open", [path], environment: ["PATH": "/usr/bin:/bin"], timeout: 30)
        else { return false }
        return result.status == 0 && !result.timedOut
      },
      isAlive: { pid in kill(pid, 0) == 0 || errno == EPERM },
      sleep: { Thread.sleep(forTimeInterval: $0) }, now: { Date() },
      sameVolume: { a, b in
        var first = stat()
        var second = stat()
        guard stat(a, &first) == 0, stat(b, &second) == 0 else { return false }
        return first.st_dev == second.st_dev
      })
  }
}

extension AppUpdater {
  /// Replace `request.target` with `request.staged` (see the file header). On failure the old bundle is back at the target.
  public func apply(_ request: ApplyRequest) throws(UpdateError) -> ApplyOutcome {
    try apply(request, hooks: .system)
  }

  func apply(_ request: ApplyRequest, hooks: ApplyHooks) throws(UpdateError) -> ApplyOutcome {
    // `URL(fileURLWithPath:)` would quietly make a relative path absolute against the cwd of a detached process.
    guard request.staged.hasPrefix("/"), request.target.hasPrefix("/") else {
      throw UpdateError(.applyFailed, "the staged bundle and the target must be absolute paths")
    }
    let staged = URL(fileURLWithPath: request.staged).standardizedFileURL.path
    let target = URL(fileURLWithPath: request.target).standardizedFileURL.path
    let folder = Files.parent(target)
    log.write(
      "apply",
      "staged \(staged) -> \(target), waiting for pid \(request.waitPID.map(String.init) ?? "none"), relaunch \(request.relaunch)"
    )

    // 1. preconditions: nothing is touched
    try preflight(staged: staged, target: target, folder: folder)

    // 2. the app must be gone (a pid that stays is a failure that changes nothing)
    if let pid = request.waitPID, pid > 0 { try waitForExit(pid, hooks: hooks) }

    // From here on the old app is not running: a failure puts the old bundle back and reopens it.
    let stamp = UpdateLog.compactStamp(hooks.now())
    let replaced = Files.exists(target) ? AppBundle.version(of: target) : nil
    let aside = target + ".old-" + stamp
    let failed = target + ".failed-" + stamp
    var incoming: String?
    var movedAside = false
    var placed = false
    do throws(UpdateError) {
      var source = staged
      if !hooks.sameVolume(staged, folder) {
        let copy = Files.join(folder, ".\(AppBundle.name).incoming-\(stamp)")
        log.write("apply", "staging is on another volume: copying to \(copy)")
        let result = try tool(
          "/usr/bin/ditto", [staged, copy], timeout: configuration.timeouts.download, failure: .applyFailed)
        incoming = copy
        guard result.status == 0 else {
          throw UpdateError(.applyFailed, "`ditto` failed (exit \(result.status)): \(result.stderr)")
        }
        source = copy
      }
      if Files.exists(target) {
        try io { () throws(InstallError) in try hooks.rename(target, aside) }
        movedAside = true
        log.write("apply", "moved \(target) aside to \(aside)")
      }
      try io { () throws(InstallError) in try hooks.rename(source, target) }
      placed = true
      log.write("apply", "moved \(source) to \(target)")
      if request.relaunch {
        guard hooks.open(target) else { throw UpdateError(.applyFailed, "`open \(target)` failed") }
        log.write("apply", "opened \(target)")
      }
    } catch {
      log.write("apply", "FAILED: \(error.message); rolling back")
      if placed { try? hooks.rename(target, failed) }
      if movedAside {
        do throws(InstallError) {
          try hooks.rename(aside, target)
          log.write("apply", "restored \(aside) to \(target)")
        } catch {
          log.write("apply", "CRITICAL: could not put the old bundle back: \(error.message)")
          throw UpdateError(
            .applyFailed, "\(error.message): the previous version is at \(aside) and could not be moved back")
        }
      }
      try? Files.remove(failed)
      if let incoming { try? Files.remove(incoming) }
      if request.relaunch, Files.exists(target), hooks.open(target) {
        log.write("apply", "reopened the previous version")
      }
      throw error
    }

    // 3. the new bundle is in and (when asked) launched: the old one and the staging directory can go
    if movedAside {
      do throws(InstallError) {
        try Files.remove(aside)
      } catch {
        log.write("apply", "warning: \(error.message)")
      }
    }
    removeStagingDirectory(of: staged)
    let installed = AppBundle.version(of: target)
    log.write("apply", "done: \(replaced ?? "none") -> \(installed ?? "unknown")")
    return ApplyOutcome(installedVersion: installed, replacedVersion: replaced, relaunched: request.relaunch)
  }

  private func preflight(staged: String, target: String, folder: String) throws(UpdateError) {
    guard target.hasSuffix(".app"), target.count > ".app".count + 1 else {
      throw UpdateError(.applyFailed, "the target must be a bundle path ending in .app: \(target)")
    }
    guard staged != target, !staged.hasPrefix(target + "/"), !target.hasPrefix(staged + "/") else {
      throw UpdateError(.applyFailed, "the staged bundle and the target overlap: \(staged), \(target)")
    }
    try validate(bundle: staged, version: nil)
    if Files.exists(target) {
      // Never replace something that is not Gnome: `--target ~/Applications/Safari.app` stops here.
      let identifier = AppBundle.info(target, "CFBundleIdentifier")
      guard identifier == AppBundle.identifier else {
        throw UpdateError(
          .applyFailed,
          "\(target) is not a Gnome bundle (CFBundleIdentifier \(identifier ?? "missing")); refusing to replace it")
      }
    }
    try io { () throws(InstallError) in try Files.makeDirectory(folder) }
    guard Darwin.access(folder, W_OK) == 0 else {
      throw UpdateError(.applyFailed, "\(folder) is not writable by this user")
    }
  }

  private func waitForExit(_ pid: Int32, hooks: ApplyHooks) throws(UpdateError) {
    let timeout = configuration.timeouts.quit
    let deadline = hooks.now().addingTimeInterval(timeout)
    var announced = false
    while hooks.isAlive(pid) {
      if !announced {
        log.write("apply", "waiting for pid \(pid) to exit")
        announced = true
      }
      guard hooks.now() < deadline else {
        throw UpdateError(.applyFailed, "pid \(pid) was still running after \(Int(timeout)) s; nothing was changed")
      }
      hooks.sleep(0.2)
    }
    if announced { log.write("apply", "pid \(pid) exited") }
  }

  /// `<root>/<x>/Gnome.app` was moved into place: its `<x>` directory is empty and goes. Only a directory directly inside
  /// the staging root is ever removed (an `--staged` somewhere else is the caller's).
  private func removeStagingDirectory(of staged: String) {
    let directory = Files.parent(staged)
    let root = URL(fileURLWithPath: configuration.stagingRoot).standardizedFileURL.path
    if Files.parent(directory) == root { try? Files.remove(directory) }
  }

  // MARK: launch

  /// Start `<staged>/Contents/Helpers/gnome-mcp app-update apply ...` detached (its own session, stdin from /dev/null,
  /// output to `update.log`) and return at once; the caller then quits so the helper's wait for `pid` ends. The helper
  /// is the NEW bundle's, so the swap runs the new code.
  public func launchApply(_ staged: StagedUpdate, target: String, waitingFor pid: Int32) throws(UpdateError) {
    let helper = Files.join(staged.bundlePath, AppBundle.helperRelativePath)
    guard FileManager.default.isExecutableFile(atPath: helper) else {
      throw UpdateError(.applyFailed, "the staged bundle has no executable \(AppBundle.helperRelativePath)")
    }
    let arguments = [
      "app-update", "apply", "--staged", staged.bundlePath, "--target", target, "--wait-pid", String(pid), "--relaunch",
    ]
    log.write("apply", "launching \(helper) \(arguments.joined(separator: " "))")
    try io { () throws(InstallError) in try Files.makeDirectory(Files.parent(configuration.logFile)) }
    let launched = Self.spawnDetached(
      helper, arguments, environment: ["HOME": configuration.home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
      output: configuration.logFile)
    guard launched == 0 else {
      let reason = String(cString: strerror(launched))
      log.write("apply", "could not launch the helper: \(reason)")
      throw UpdateError(.applyFailed, "could not start \(helper): \(reason)")
    }
  }

  /// `posix_spawn` with a new session (`POSIX_SPAWN_SETSID`), so the child is no part of the caller's process group and
  /// survives its exit. The status is the errno of the spawn (0: started).
  private static func spawnDetached(
    _ executable: String, _ arguments: [String], environment: [String: String], output: String
  ) -> Int32 {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, output, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

    let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in argv { free(pointer) }
      for pointer in envp { free(pointer) }
    }
    var pid: pid_t = 0
    return posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
  }
}
