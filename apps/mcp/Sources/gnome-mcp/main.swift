import Foundation
import MCPCommand

// One line on purpose. The Xcode tool target "gnome-mcp" (ADR 0002) compiles this same file.
exit(await gnomeMCPMain(CommandLine.arguments))
