// taskboard-testhost: NOT shipped. The production server and bridge, with the two nondeterminism
// sources replaced exactly like conformance/harness/freeze.cjs does for the oracle:
//   new Date()   -> FREEZE_BASE (default 2026-01-01T00:00:00.000Z) + FREEZE_STEP_MS (default 1000) per call
//   Math.random  -> LCG seed FREEZE_SEED (default 12345): s = (s*1664525 + 1013904223) mod 2^32; s / 2^32
// The time zone is the process TZ (the harness sets it per scenario), like V8's.
// Usage (from conformance/harness/drive.mjs when the server under test is Swift):
//   taskboard-testhost mcp                 # stdio MCP server, TASKBOARD_FILE from env
//   taskboard-testhost t3-bridge catalog   # same CLI contract as t3-bridge.mjs (bridge-probe.mjs runs against it)
import ConformanceKit
import Foundation
import GnomeIntegrations
import TaskboardMCP
import TaskboardStore

let env = ProcessInfo.processInfo.environment
let clock = FrozenClock(
  baseEpochMilliseconds: env["FREEZE_BASE"].flatMap(isoMilliseconds) ?? FrozenClock.defaultBaseMilliseconds,
  stepMilliseconds: env["FREEZE_STEP_MS"].flatMap(Double.init) ?? FrozenClock.defaultStepMilliseconds)
let random = FreezeLCG(seed: env["FREEZE_SEED"].flatMap(UInt64.init) ?? 12345)

/// FREEZE_BASE is an ISO instant (`RealDate.parse` in freeze.cjs).
func isoMilliseconds(_ text: String) -> Double? {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  return formatter.date(from: text).map { $0.timeIntervalSince1970 * 1000 }
}

switch CommandLine.arguments.dropFirst().first {
case "mcp":
  let store = TaskboardStore(location: .fromEnvironment(env), clock: clock, zone: SystemTimeZone(), random: random)
  let server = MCPServer(store: store, environment: .fromProcess(env, location: store.location))
  do {
    try await server.run(chunks: StdioTransport.standardInput(), output: StdioTransport.standardOutput())
  } catch {
    FileHandle.standardError.write(Data("taskboard: \(error)\n".utf8))
    exit(1)
  }
  exit(0)
case "t3-bridge":
  // The T3 bridge CLI contract (docs/spec/01-domain-mcp.md section 6.2) on top of GnomeIntegrations.T3Bridge, so
  // conformance/harness/bridge-probe.mjs can drive the Swift port with BRIDGE_SERVER=swift.
  let result = await T3BridgeCLI.run(
    arguments: Array(CommandLine.arguments.dropFirst(2)),
    standardInput: { FileHandle.standardInput.readDataToEndOfFile() },
    environment: env)
  FileHandle.standardOutput.write(Data(result.stdout.utf8))
  FileHandle.standardError.write(Data(result.stderr.utf8))
  exit(result.exitCode)
default:
  FileHandle.standardError.write(Data("taskboard-testhost: usage: mcp | t3-bridge catalog|start\n".utf8))
  exit(64)
}
