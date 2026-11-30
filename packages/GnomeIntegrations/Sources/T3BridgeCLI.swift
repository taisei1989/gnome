// `node t3-bridge.mjs <catalog|start>` as a function: the CLI contract the reference bridge had (and that
// `conformance/harness/bridge-probe.mjs` checks), on top of `T3Bridge`. NOT used by the app, which calls the typed
// `T3Bridging` API; `taskboard-testhost t3-bridge ...` calls it so the probe can drive the Swift port unchanged.
//
// Contract: no or an unknown command prints `使い方: t3-bridge.mjs catalog|start` on stderr, exit 1. Success: one JSON
// line on stdout, exit 0. Failure: the FIRST line of the error on stderr, exit 1, stdout empty. `start` reads a JSON
// request from stdin; `t3Home` is `$T3CODE_HOME` or `~/.t3`, `t3` is `$T3_BIN` or found on the PATH.
//
// MARK: Usage
//
//   // conformance/testhost/main.swift
//   let result = await T3BridgeCLI.run(arguments: ["catalog"], standardInput: { readAllStdin() }, environment: env)
//   FileHandle.standardOutput.write(Data(result.stdout.utf8)); exit(result.exitCode)

public import Foundation
internal import JSCompat

public enum T3BridgeCLI {
  public struct Result: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
  }

  static let usage = "使い方: t3-bridge.mjs catalog|start"

  /// `arguments` are the words after `t3-bridge` (`["catalog"]`, `["start"]`); `standardInput` is read only by `start`.
  public static func run(
    arguments: [String], standardInput: @Sendable () -> Data, environment: [String: String],
    opener: (any URLOpening)? = nil
  ) async -> Result {
    let processes = ProcessRunner(environment: environment)
    let t3Home: String
    if let configured = environment["T3CODE_HOME"], !configured.isEmpty {
      t3Home = configured
    } else {
      t3Home = "\(processes.homeDirectory)/.t3"
    }
    let engine = T3Engine(
      t3Home: t3Home, processes: processes, opener: opener ?? CommandURLOpener(processes: processes),
      session: T3Engine.makeSession())
    do {
      let json: JSONValue
      switch arguments.first {
      case "catalog":
        json = try await engine.catalog().jsonValue
      case "start":
        let text = JSString(utf8Decoding: standardInput())
        let raw: JSONValue
        do { raw = try JSON.parse(text) } catch { throw BridgeError("start: 標準入力が JSON ではありません") }
        let started = try await engine.start(try StartPlan.parse(raw))
        json = [
          "threadId": .string(JSString(started.threadId)), "projectId": .string(JSString(started.projectId)),
          "url": started.url.map { .string(JSString($0)) } ?? .null,
        ]
      default:
        throw BridgeError(usage)
      }
      return Result(exitCode: 0, stdout: JSON.stringify(json).string + "\n", stderr: "")
    } catch {
      let first = JS.firstLine(JSString((error as? BridgeError)?.message ?? "\(error)"))
      return Result(exitCode: 1, stdout: "", stderr: (first.isEmpty ? "unknown error" : first.string) + "\n")
    }
  }
}

/// Opens a URL with `open <url>` through `ProcessRunner` (the reference bridge's behaviour); failures are ignored.
/// The conformance testhost uses it so the probe's fake `open` on the PATH records the call. The app opens URLs with
/// NSWorkspace instead.
public struct CommandURLOpener: URLOpening {
  private let processes: ProcessRunner

  public init(processes: ProcessRunner) { self.processes = processes }

  public func open(_ url: String) async {
    _ = await processes.run("open", [url], timeout: .seconds(10))
  }
}
