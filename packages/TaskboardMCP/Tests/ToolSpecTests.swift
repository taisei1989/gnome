import JSCompat
import Testing

@testable import TaskboardMCP

@Suite("Tool specs")
struct ToolSpecTests {
  @Test func sevenToolsTheSixReferenceOnesFirst() {
    #expect(
      ToolName.allCases.map(\.rawValue) == [
        "list_tasks", "get_task", "add_task", "update_task", "complete_task", "notify", "set_context",
      ])
  }

  @Test func wireVersionIsTheReferences() {
    #expect(ServerText.wireVersion == "0.2.0")
    #expect(ServerText.serverName == "taskboard")
    #expect(ServerText.supportedProtocols == ["2025-06-18", "2025-03-26", "2024-11-05"])
  }

  @Test func onlyReadToolsAreAnnotatedReadOnly() {
    #expect(ToolName.allCases.filter(\.isReadOnly) == [.listTasks, .getTask])
  }

  @Test
  func toolsListBytesMatchTheOracle() {
    // Byte-for-byte verification lives in the golden replay (01-initialize-and-protocol and every
    // transcript that lists tools); this is the fast local mirror for one property.
    let listing = JSON.stringify(.array(ToolName.allCases.map(\.listing)))
    #expect(listing.string.contains("\"name\":\"complete_task\""))
  }

  @Test func everyToolHasASchemaObjectWithAdditionalPropertiesFalse() {
    for tool in ToolName.allCases {
      #expect(JSON.stringify(tool.inputSchema).string.hasSuffix(#""additionalProperties":false}"#), "\(tool.rawValue)")
    }
  }
}
