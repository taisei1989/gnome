// The gnome-mcp process. Two build definitions compile this one library into the same binary:
// SwiftPM's `gnome-mcp` executableTarget (CI, conformance, `make install`) and, once ADR 0002
// defines the app, the Xcode tool target embedded at Gnome.app/Contents/Helpers/gnome-mcp. Both
// `main.swift` files are one line, so the two definitions cannot diverge in behaviour.
//
// MARK: Usage
//
//   $ gnome-mcp                       # no arguments: stdio MCP server "taskboard" (what agents spawn)
//   $ gnome-mcp --version
//   $ gnome-mcp install [--if-newer]  # copy self to ~/.taskboard/bin/versions/<sha>/, flip symlink
//   $ gnome-mcp register [--agent claude|claude:<dir>|codex|all] [--dry-run]
//   $ gnome-mcp unregister --restore [--agent ...]   # put the previous (node) entry back
//   $ gnome-mcp doctor [--json] [--shadow]           # --shadow: diff read-only answers vs the node oracle on a COPY of the live dir
//   $ gnome-mcp agents                # the discovered agent keys, one per line (the migration script iterates them)
//   $ gnome-mcp rollback [--to <sha12>]
//   $ gnome-mcp app-update check|fetch|apply ...    # in-app updates (ADR 0003): AppUpdateVerbs.swift

internal import Foundation
internal import GnomeInstall
internal import JSCompat
internal import TaskboardMCP
internal import TaskboardStore

/// Exit code. With no arguments this never parses flags (agents pass none), so no admin code runs
/// on the hot path an agent depends on.
public func gnomeMCPMain(_ arguments: [String]) async -> Int32 {
  if arguments.count <= 1 { return await runServer() }
  // --version | install | register | unregister | doctor | agents | rollback | app-update: AdminVerbs.swift (hand-rolled parsing).
  return await AdminVerbs.run(
    Array(arguments.dropFirst()),
    context: .process(executable: arguments[0], environment: ProcessInfo.processInfo.environment))
}

/// The stdio MCP server `taskboard`: stdin until EOF, one JSON-RPC line per reply on stdout.
private func runServer() async -> Int32 {
  let env = ProcessInfo.processInfo.environment
  let store = TaskboardStore(location: .fromEnvironment(env))
  let server = MCPServer(store: store, environment: .fromProcess(env, location: store.location))
  do {
    try await server.run(chunks: StdioTransport.standardInput(), output: StdioTransport.standardOutput())
    return 0
  } catch {
    FileHandle.standardError.write(Data("taskboard: \(error)\n".utf8))
    return 1
  }
}
