import Foundation
import Testing

@testable import GnomeInstall

extension Tag {
  /// Tests whose outcome depends on real elapsed time or scheduling latency. `make test` runs them alone, serially, after
  /// the parallel pass (scripts/test.sh), so nothing starves them.
  @Tag static var timing: Self
}

@Suite("Large agent configs", .tags(.timing))
struct LargeConfigTests {
  /// Claude Code's own config grows to megabytes (every project it ever opened, history, caches). `status` parses it
  /// on every Settings refresh and every `doctor`, so it has to stay cheap.
  @Test func aMultiMegabyteClaudeConfigIsParsedQuickly() throws {
    let t = TempHome()
    var projects: [String] = []
    for index in 0..<15000 {
      projects.append(
        #""/Users/someone/work/project-\#(index)":{"allowedTools":[],"history":[{"display":"日本語の履歴 \#(index)","pastedContents":{}}],"mcpServers":{},"lastCost":1.25,"lastSessionId":"4d6c0c52-\#(index)"}"#
      )
    }
    let config =
      #"{"numStartups":3,"mcpServers":{"other":{"type":"stdio","command":"/bin/other","args":[],"env":{}},"taskboard":{"type":"stdio","command":"/h/.local/bin/node","args":["/h/.taskboard/mcp-server.mjs"],"env":{}}},"projects":{\#(projects.joined(separator: ","))}}"#
    t.write(".claude.json", config)
    #expect(config.utf8.count > 2_000_000)

    let registry = AgentRegistry(home: t.home, targets: [], tools: AgentTools())
    let started = Date()
    let status = try registry.status(.claudeCode(configDir: nil))
    let seconds = Date().timeIntervalSince(started)
    #expect(status == .legacyNode(ServerEntry(command: "/h/.local/bin/node", args: ["/h/.taskboard/mcp-server.mjs"])))
    #expect(seconds < 5, "parsing \(config.utf8.count) bytes took \(seconds) s")
  }
}
