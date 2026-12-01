/// Self-test cases for the app layer (ADR 0002): the module boundaries as `imports`/`layers` findings, the
/// banned-API groups of `RuleBannedAppLayer.swift`, the app-only `BoardCommand` case and the xcconfig version.
/// Every group has a planted case (all of its patterns) and a clean case (the allowed spelling and the one file
/// where the banned thing may live).
enum AppLayerCases {
  static func all() -> [SelfTestCase] {
    boundaries() + versions() + uiBans() + designBans() + modelBans() + secretBans()
  }

  private static let design = AppLayerBans.design
  private static let model = AppLayerBans.model
  private static let ui = AppLayerBans.ui
  private static let integrations = AppLayerBans.integrations

  // MARK: module boundaries (A1, A16, A20, I3)

  private static func boundaries() -> [SelfTestCase] {
    [
      Check.fails(
        "imports", "GnomeUI cannot import the core, the store, the integrations or the installer (A1, A20)",
        expect: [
          Expect("`TaskboardCore` is not a direct dependency of target GnomeUI", line: 1),
          Expect("`JSCompat` is not a direct dependency of target GnomeUI", line: 2),
          Expect("`TaskboardStore` is not a direct dependency of target GnomeUI", line: 3),
          Expect("`GnomeIntegrations` is not a direct dependency of target GnomeUI", line: 4),
          Expect("`GnomeInstall` is not a direct dependency of target GnomeUI", line: 5),
        ]
      ) {
        $0.write(
          "\(ui)/Planted.swift",
          "internal import TaskboardCore\ninternal import JSCompat\ninternal import TaskboardStore\n"
            + "internal import GnomeIntegrations\ninternal import GnomeInstall\n")
      },
      Check.fails(
        "imports", "GnomeModel cannot import a UI framework (A16)",
        expect: [
          Expect("`SwiftUI` is not a direct dependency of target GnomeModel", line: 1),
          Expect("`AppKit` is not a direct dependency of target GnomeModel", line: 2),
        ]
      ) { $0.write("\(model)/Planted.swift", "import SwiftUI\nimport AppKit\n") },
      Check.fails(
        "imports", "GnomeIntegrations cannot import a UI framework (I5)",
        expect: [
          Expect("`AuthenticationServices` is not a direct dependency of target GnomeIntegrations", line: 1),
          Expect("`AppKit` is not a direct dependency of target GnomeIntegrations", line: 2),
          Expect("`SwiftUI` is not a direct dependency of target GnomeIntegrations", line: 3),
        ]
      ) {
        $0.write(
          "\(integrations)/Planted.swift", "import AuthenticationServices\nimport AppKit\nimport SwiftUI\n")
      },
      Check.fails(
        "imports", "GnomeDesign is domain-free: no GnomeModel, no core",
        expect: [
          Expect("`GnomeModel` is not a direct dependency of target GnomeDesign", line: 1),
          Expect("`TaskboardCore` is not a direct dependency of target GnomeDesign", line: 2),
        ]
      ) { $0.write("\(design)/Planted.swift", "import GnomeModel\nimport TaskboardCore\n") },
      Check.fails(
        "imports", "a GnomeModel test cannot import a UI framework",
        expect: [Expect("`SwiftUI` is not a direct dependency of target GnomeModelTests", line: 1)]
      ) { $0.write("packages/GnomeModel/Tests/Planted.swift", "import SwiftUI\n") },
      Check.clean("imports", "each app-layer module imports what its layer allows") {
        $0.write(
          "\(ui)/Extra.swift",
          "import SwiftUI\nimport AppKit\nimport AuthenticationServices\nimport UniformTypeIdentifiers\n"
            + "public import GnomeModel\ninternal import GnomeDesign\n")
        $0.write(
          "\(model)/Extra.swift",
          "public import Observation\nimport UserNotifications\ninternal import TaskboardStore\n"
            + "internal import GnomeIntegrations\ninternal import GnomeInstall\ninternal import JSCompat\n")
        $0.write("\(design)/Extra.swift", "public import SwiftUI\npublic import AppKit\n")
        $0.write("\(integrations)/Extra.swift", "import Security\nimport CryptoKit\n")
        $0.write("packages/GnomeDesign/Tests/Extra.swift", "import AppKit\nimport SwiftUI\n")
        $0.write("packages/GnomeUI/Tests/Extra.swift", "import SwiftUI\n")
        $0.write("packages/GnomeModel/Tests/Extra.swift", "import Observation\n")
      },
      Check.fails(
        "layers", "GnomeUI may depend on GnomeModel and GnomeDesign only (A1)",
        expect: [
          Expect("target GnomeUI depends on TaskboardStore, which its layer does not allow"),
          Expect("target GnomeUI depends on TaskboardCore, which its layer does not allow"),
        ]
      ) {
        $0.addDependency(.target("TaskboardStore"), to: "GnomeUI")
        $0.addDependency(.target("TaskboardCore"), to: "GnomeUI")
      },
      Check.fails(
        "layers", "GnomeDesign depends on nothing of ours",
        expect: [Expect("target GnomeDesign depends on GnomeModel, which its layer does not allow")]
      ) { $0.addDependency(.target("GnomeModel"), to: "GnomeDesign") },
      Check.fails(
        "mcp-commands", "TaskboardMCP cannot build the app-only toggleChecklistItem command",
        expect: [
          Expect(
            "the reference exposes no `toggleChecklistItem` over MCP",
            path: "packages/TaskboardMCP/Sources/Planted.swift",
            line: 1)
        ]
      ) {
        $0.write(
          "packages/TaskboardMCP/Sources/Planted.swift",
          "let c = BoardCommand.toggleChecklistItem(id: 1, line: 0, expectedText: \"x\")\n")
      },
      Check.clean("mcp-commands", "the app may build toggleChecklistItem (it lives outside TaskboardMCP)") {
        $0.write(
          "\(model)/Extra.swift", "let c = BoardCommand.toggleChecklistItem(id: 1, line: 0, expectedText: \"x\")\n")
      },
    ]
  }

  // MARK: version-sync (Base.xcconfig)

  private static func versions() -> [SelfTestCase] {
    [
      Check.fails(
        "version-sync", "an xcconfig MARKETING_VERSION that differs from MCPVersion.current is rejected",
        expect: [
          Expect(
            "MARKETING_VERSION 0.3.0 differs from MCPVersion.current 0.2.0", path: Fixture.xcconfigPath, line: 3)
        ]
      ) {
        $0.write(Fixture.xcconfigPath, "// build settings\n// MARKETING_VERSION = 9.9.9\nMARKETING_VERSION = 0.3.0\n")
      },
      Check.fails(
        "version-sync", "an xcconfig without a MARKETING_VERSION line is rejected when nothing else declares one",
        expect: [Expect("no `MARKETING_VERSION = <v>` found", path: Fixture.xcconfigPath)]
      ) {
        $0.write(Fixture.xcconfigPath, "// MARKETING_VERSION = 0.2.0\nCURRENT_PROJECT_VERSION = 1\n")
        $0.write(Fixture.pbxprojPath, "{\n}\n")
      },
      Check.fails(
        "version-sync", "a literal pbxproj override that differs from the xcconfig is rejected",
        expect: [Expect("MARKETING_VERSION 0.1.0 differs", path: Fixture.pbxprojPath, line: 3)]
      ) { $0.write(Fixture.pbxprojPath, "{\n  buildSettings = {\n    MARKETING_VERSION = 0.1.0;\n  };\n}\n") },
      Check.clean("version-sync", "an xcconfig alone is the declaration; a pbxproj reference to it is not one") {
        $0.write(Fixture.pbxprojPath, "{\n  MARKETING_VERSION = \"$(MARKETING_VERSION)\";\n}\n")
      },
      Check.clean("version-sync", "the xcconfig alone, without a project file, is checked") {
        $0.remove(Fixture.pbxprojPath)
      },
      Check.clean("version-sync", "a pbxproj alone is still checked when there is no xcconfig") {
        $0.remove(Fixture.xcconfigPath)
      },
      Check.fails(
        "version-sync", "a pbxproj alone with a stale version is rejected",
        expect: [Expect("MARKETING_VERSION 0.1.0 differs", path: Fixture.pbxprojPath, line: 2)]
      ) {
        $0.remove(Fixture.xcconfigPath)
        $0.write(Fixture.pbxprojPath, "{\n  MARKETING_VERSION = 0.1.0;\n}\n")
      },
    ]
  }

  // MARK: GnomeUI

  private static func uiBans() -> [SelfTestCase] {
    let board = AppLayerBans.boardFile
    let sheets = "\(ui)/Sheets.swift"
    return [
      Check.fails(
        "banned", "A2: views never create tasks or touch dispatch",
        expect: [
          Expect("`Task {` is banned here: A2", path: board, line: 1),
          Expect("`Task.detached` is banned here", line: 2),
          Expect("`.task {` is banned here", line: 3),
          Expect("`DispatchQueue` is banned here", line: 4),
        ]
      ) {
        $0.write(
          board,
          "let a = Task { run() }\nlet b = Task.detached { run() }\nview.task { load() }\n"
            + "DispatchQueue.main.async { run() }\n")
      },
      Check.fails(
        "banned", "A2: views never await, except the BrowserAuthorizer closure in IntegrationsPane.swift",
        expect: [Expect("`await` is banned here: A2: views never await", path: board, line: 1)]
      ) { $0.write(board, "let r = try await authorize(url)\n") },
      Check.clean("banned", "A2: await in IntegrationsPane.swift and task words in comments, strings and tests") {
        $0.write(AppLayerBans.integrationsPaneFile, "let r = try await webAuth.authenticate(using: url)\n")
        $0.write(board, "// Task { } and await belong to the model\nlet s = \"Task { await }\"\n")
        $0.write("packages/GnomeUI/Tests/Free.swift", "let a = Task { await run() }\n")
      },
      Check.fails(
        "banned", "A4: chrome is system-drawn",
        expect: [
          Expect("`.presentationBackground` is banned here: A4", path: sheets, line: 1),
          Expect("`.toolbarBackground` is banned here", line: 2),
          Expect("`.scrollContentBackground` is banned here", line: 3),
          Expect("`NSVisualEffectView` is banned here", line: 4),
        ]
      ) {
        $0.write(
          sheets,
          "v.presentationBackground(.clear)\nv.toolbarBackground(.hidden)\nv.scrollContentBackground(.hidden)\n"
            + "let e = NSVisualEffectView()\n")
      },
      Check.fails(
        "banned", "A5: no literal colours, fonts or radii in views",
        expect: [
          Expect("`Color(red:` is banned here: A5", path: board, line: 1),
          Expect("`Color(.sRGB` is banned here", line: 2),
          Expect("`Color(\"` is banned here", line: 3),
          Expect("`#colorLiteral` is banned here", line: 4),
          Expect("`NSColor(` is banned here", line: 5),
          Expect("`.font(.system(size:` is banned here", line: 6),
          Expect("`Font.custom(` is banned here", line: 7),
          Expect("`.font(.custom(` is banned here", line: 8),
          Expect("`cornerRadius: 6` is banned here", line: 9),
        ]
      ) {
        $0.write(
          board,
          "Color(red: 1, green: 0, blue: 0)\nColor(.sRGB, red: 1, green: 0, blue: 0)\nColor(\"brand\")\n"
            + "let c = #colorLiteral(red: 1, green: 0, blue: 0, alpha: 1)\nNSColor(white: 1, alpha: 1)\n"
            + "v.font(.system(size: 13))\nlet f = Font.custom(name, size: 13)\nv.font(.custom(name, size: 13))\n"
            + "RoundedRectangle(cornerRadius: 6)\n")
      },
      Check.clean("banned", "A5: tokens in views, literals in GnomeDesign and tests") {
        $0.write(
          AppLayerBans.boardFile,
          "RoundedRectangle(cornerRadius: Radius.card).fill(GnomeColor.card.color)\nv.textRole(.cardTitle)\n"
            + "// Color(red: 1, green: 0, blue: 0)\n")
        $0.write(
          AppLayerBans.tokensFile,
          "let c = NSColor(red: 1, green: 0, blue: 0, alpha: 1)\nlet f = Font.system(size: 13)\n")
        $0.write("packages/GnomeUI/Tests/Free.swift", "let c = Color(red: 1, green: 0, blue: 0)\n")
      },
      Check.fails(
        "banned", "A6: a string literal as the first argument of a text view or modifier is rejected",
        expect: (1...14).map { Expect("A6: user-visible text comes from L10n", path: board, line: $0) }
      ) {
        $0.write(
          board,
          [
            "Text(\"Hello\")", "Button(\"Go\") { run() }", "Label(\"Name\", systemImage: \"plus\")",
            "Toggle(\"x\", isOn: $on)", "Picker(\"p\", selection: $s) { }", "TextField(\"t\", text: $t)",
            "SecureField(\"s\", text: $t)", "Section(\"h\") { }", "LabeledContent(\"l\") { }",
            "Tab(\"t\", systemImage: \"gear\") { }", "v.help(\"tip\")", "v.accessibilityLabel(\"a\")",
            "v.navigationTitle(\"n\")", "Text(\n  \"spans a line\")",
          ].joined(separator: "\n") + "\n")
      },
      Check.clean("banned", "A6: verbatim text, L10n, SF Symbol names and literals in comments are fine") {
        $0.write(
          AppLayerBans.boardFile,
          "Text(verbatim: \"x\")\nText(L10n.issues)\nLabel(L10n.newIssue, systemImage: \"plus\")\n"
            + "Button(L10n.cancel) { run() }\nImage(systemName: \"calendar\")\nv.help(L10n.close)\n"
            + "v.accessibilityLabel(Text(verbatim: label))\nText(\n  verbatim: \"on the next line\")\n"
            + "// Text(\"x\")\nlet s = \"Text(\\\"x\\\")\"\n")
        $0.write("packages/GnomeUI/Tests/Free.swift", "Text(\"x\")\n")
      },
      Check.fails(
        "banned", "A8: no bare-key menu shortcut and no command-delete binding",
        expect: [
          Expect("`modifiers: []` is banned here: A8", path: board, line: 1),
          Expect("`.keyboardShortcut(.delete` is banned here", line: 2),
          Expect("`KeyboardShortcut(.deleteForward` is banned here", line: 3),
        ]
      ) {
        $0.write(
          board,
          "v.keyboardShortcut(KeyEquivalent(key), modifiers: [])\nv.keyboardShortcut(.delete, modifiers: .command)\n"
            + "let s = KeyboardShortcut(.deleteForward, modifiers: .command)\n")
      },
      Check.clean("banned", "A8: default and cancel actions and command-modified shortcuts are fine") {
        $0.write(
          sheets,
          "v.keyboardShortcut(.defaultAction)\nv.keyboardShortcut(.cancelAction)\n"
            + "v.keyboardShortcut(.return, modifiers: .command)\n"
            + "v.keyboardShortcut(composing ? nil : KeyboardShortcut(.return, modifiers: .command))\n")
      },
      Check.fails(
        "banned", "A19: a literal shortcut key is a second command table",
        expect: [
          Expect("`.keyboardShortcut(\"` is banned here: A19", path: board, line: 1),
          Expect("`.keyboardShortcut(\"` is banned here", line: 2),
        ]
      ) { $0.write(board, "v.keyboardShortcut(\"n\")\nv.keyboardShortcut(\"f\", modifiers: [.command, .shift])\n") },
      Check.fails(
        "banned", "A8: .onKeyPress only in the description read view (Inspector.swift) and the palette (Pickers.swift)",
        expect: [Expect("`.onKeyPress` is banned here: A8", path: board, line: 1)]
      ) { $0.write(board, "v.onKeyPress(.return) { .handled }\n") },
      Check.clean("banned", "A8: .onKeyPress in Inspector.swift and Pickers.swift, monitors in KeyboardRouter.swift") {
        $0.write(AppLayerBans.inspectorFile, "v.onKeyPress(.return) { .handled }\n")
        $0.write(AppLayerBans.pickersFile, "v.onKeyPress(.downArrow) { .handled }\n")
        $0.write(
          AppLayerBans.keyboardRouterFile, "let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 }\n")
      },
      Check.fails(
        "banned", "A15: one Window scene, no window per issue",
        expect: [
          Expect("`WindowGroup` is banned here: A15", path: board, line: 1),
          Expect("`DocumentGroup` is banned here", line: 2),
          Expect("`openWindow(value:` is banned here", line: 3),
        ]
      ) { $0.write(board, "WindowGroup(id: x) { }\nDocumentGroup(newDocument: d) { }\nopenWindow(value: id)\n") },
      Check.clean("banned", "A15: openWindow by id and a Window scene are fine") {
        $0.write(board, "Window(L10n.appName, id: \"main\") { }\nopenWindow(id: \"main\")\n")
      },
      Check.fails(
        "banned", "A18: motion goes through Motion.*",
        expect: [
          Expect("`matchedGeometryEffect` is banned here: A18", path: board, line: 1),
          Expect("`.animation(.easeOut` is banned here", line: 2),
          Expect("`withAnimation(.spring` is banned here", line: 3),
          Expect("`Animation.snappy` is banned here", line: 4),
        ]
      ) {
        $0.write(
          board,
          "v.matchedGeometryEffect(id: x, in: ns)\nv.animation(.easeOut(duration: 0.1), value: v)\n"
            + "withAnimation(.spring) { run() }\nlet a = Animation.snappy\n")
      },
      Check.clean("banned", "A18: Motion.* and a nil animation are fine; GnomeDesign defines the animations") {
        $0.write(
          AppLayerBans.boardFile,
          "v.animation(Motion.hover, value: v)\nwithAnimation(Motion.dropTarget) { run() }\n"
            + "v.animation(nil, value: v)\n")
        $0.write("\(design)/Motion.swift", "static let hover = Animation.easeOut(duration: 0.1)\n")
      },
      Check.fails(
        "banned", "U3: one confirmation dialog, at the window root",
        expect: [Expect("`.confirmationDialog(` is banned here: U3", path: sheets, line: 1)]
      ) { $0.write(sheets, "v.confirmationDialog(L10n.deleteConfirm, isPresented: $p) { }\n") },
      Check.clean("banned", "U3: the dialog in MainWindow.swift") {
        $0.write(
          AppLayerBans.mainWindowFile,
          "v.confirmationDialog(L10n.deleteConfirm, isPresented: $p) { }\nv.toolbar(removing: .title)\n")
      },
      Check.fails(
        "banned", "U2: toolbar and search attach to the board",
        expect: [
          Expect("`.searchable(` is banned here: U2", path: AppLayerBans.mainWindowFile, line: 1),
          Expect("`.toolbar {` is banned here", line: 2),
          Expect("`ToolbarItem` is banned here", line: 3),
          Expect("`DefaultToolbarItem` is banned here", line: 4),
          Expect("`ToolbarSpacer` is banned here", line: 5),
        ]
      ) {
        $0.write(
          AppLayerBans.mainWindowFile,
          "v.searchable(text: $q)\nv.toolbar { }\nToolbarItem(placement: .primaryAction) { }\n"
            + "DefaultToolbarItem(kind: .search, placement: .primaryAction)\nToolbarSpacer(.flexible)\n")
      },
      Check.clean("banned", "U2: the toolbar in Board.swift") {
        $0.write(
          AppLayerBans.boardFile,
          "v.searchable(text: $q)\nv.toolbar { ToolbarItem(placement: .primaryAction) { } }\n")
      },
      Check.fails(
        "banned", "A21: window and column sizes come from Metric",
        expect: [
          Expect("`minWidth: 9` is banned here: A21", path: board, line: 1),
          Expect("`inspectorColumnWidth(min: 380, ideal: 520, max: 7` is banned here", line: 2),
          Expect("`.defaultSize(width: 1` is banned here", line: 3),
          Expect("`minHeight: 4` is banned here", line: 4),
        ]
      ) {
        $0.write(
          board,
          "v.frame(minWidth: 900)\nv.inspectorColumnWidth(min: 380, ideal: 520, max: 720)\n"
            + "v.defaultSize(width: 1280, height: 800)\nv.frame(minHeight: 420)\n")
      },
      Check.clean("banned", "A21: Metric values") {
        $0.write(
          AppLayerBans.boardFile,
          "v.frame(minWidth: Metric.windowMinimum.width, minHeight: Metric.windowMinimum.height)\n"
            + "v.inspectorColumnWidth(min: Metric.inspectorWidth.min, ideal: Metric.inspectorWidth.ideal, max: Metric.inspectorWidth.max)\n"
            + "v.defaultSize(Metric.windowDefault)\nv.frame(width: 560)\n")
      },
    ]
  }

  // MARK: GnomeDesign (and GnomeUI)

  private static func designBans() -> [SelfTestCase] {
    let board = AppLayerBans.boardFile
    let styles = "\(design)/Styles.swift"
    return [
      Check.fails(
        "banned", "A9: GrowingTextView is the only multi-line editor",
        expect: [
          Expect("`TextEditor(` is banned here: A9", path: board, line: 1),
          Expect("`axis: .vertical` is banned here", path: styles, line: 1),
        ]
      ) {
        $0.write(board, "TextEditor(text: $t)\n")
        $0.write(styles, "TextField(L10n.x, text: $t, axis: .vertical)\n")
      },
      Check.fails(
        "banned", "A14: no method reference where SwiftUI expects a closure",
        expect: [
          Expect("`set: setX)` is banned here: A14", path: board, line: 1),
          Expect("`isTargeted: setTarget)` is banned here", line: 2),
        ]
      ) {
        $0.write(
          board,
          "let b = Binding(get: { x }, set: setX)\nv.dropDestination(for: T.self, action: f, isTargeted: setTarget)\n")
      },
      Check.clean("banned", "A14: closures, bindings and nil are fine") {
        $0.write(
          AppLayerBans.boardFile,
          "let b = Binding(get: { x }, set: { setX($0) })\nlet c = Binding<Bool?>(get: { nil }, set: nil)\n"
            + "v.dropDestination(for: T.self, action: { f($0) }, isTargeted: $target)\n"
            + "v.dropDestination(for: T.self, action: { f($0) }, isTargeted: { target = $0 })\n")
      },
      Check.fails(
        "banned", "D4: no resolved colours outside Tokens.swift",
        expect: [
          Expect("`.cgColor` is banned here: D4", path: board, line: 1),
          Expect("`usingColorSpace` is banned here", path: styles, line: 1),
        ]
      ) {
        $0.write(board, "let c = color.nsColor.cgColor\n")
        $0.write(styles, "let c = color.usingColorSpace(.sRGB)\n")
      },
      Check.clean("banned", "D4: resolving inside Tokens.swift") {
        $0.write(AppLayerBans.tokensFile, "let a = c.cgColor\nlet b = c.usingColorSpace(.sRGB)\n")
      },
      Check.fails(
        "banned", "D5: line boxes are exact points",
        expect: [
          Expect("`.lineHeight(.multiple` is banned here: D5", path: styles, line: 1),
          Expect("`lineHeightMultiple` is banned here", line: 2),
        ]
      ) { $0.write(styles, "v.lineHeight(.multiple(factor: 1.2))\nstyle.lineHeightMultiple = 1.4\n") },
      Check.clean("banned", "D5: exact line heights") {
        $0.write(styles, "v.lineHeight(.exact(points: 18))\nstyle.minimumLineHeight = 18\n")
      },
      Check.fails(
        "banned", "D3: GnomeDesign restyles no system toggle, picker, menu or date control",
        expect: [
          Expect("`ToggleStyle` is banned here: D3", path: styles, line: 1),
          Expect("`PickerStyle` is banned here", line: 2),
        ]
      ) { $0.write(styles, "struct Switch: ToggleStyle { }\nextension PickerStyle where Self == X { }\n") },
      Check.clean("banned", "D3: using a system style is fine") {
        $0.write(board, "Toggle(isOn: $on) { }.toggleStyle(.checkbox)\nv.pickerStyle(.menu)\n")
      },
      Check.fails(
        "banned", "A4/A11: glass only on the toast",
        expect: [
          Expect("`.glassEffect` is banned here: A4/A11", path: board, line: 1),
          Expect("`GlassEffectContainer` is banned here", path: styles, line: 1),
          Expect("`.glassEffect` is banned here", path: styles, line: 2),
        ]
      ) {
        $0.write(board, "v.glassEffect(.regular, in: .capsule)\n")
        $0.write(styles, "GlassEffectContainer { }\nv.glassEffect()\n")
      },
      Check.clean("banned", "A4/A11: glass in Toast_AppIcon.swift, system glass button styles elsewhere") {
        $0.write(AppLayerBans.toastFile, "v.glassEffect(.regular, in: .capsule)\n")
        $0.write(board, "Button(L10n.newIssue) { }.buttonStyle(.glassProminent)\n")
      },
      Check.fails(
        "banned", "A8: event monitors only in KeyboardRouter.swift",
        expect: [Expect("`addLocalMonitorForEvents` is banned here: A8", path: styles, line: 1)]
      ) { $0.write(styles, "let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 }\n") },
      Check.fails(
        "banned", "file mutation is still banned in the app layer (Darwin.rename, unlink)",
        expect: [
          Expect("`Darwin.rename(` is banned here", path: "\(model)/Planted.swift", line: 1),
          Expect("`unlink(` is banned here", path: "\(ui)/Planted.swift", line: 1),
        ]
      ) {
        $0.write("\(model)/Planted.swift", "let r = Darwin.rename(a, b)\n")
        $0.write("\(ui)/Planted.swift", "let r = unlink(path)\n")
      },
      Check.fails(
        "banned", "a bare rename( is the POSIX call outside the app layer",
        expect: [Expect("`rename(` is banned here", path: "\(integrations)/Planted.swift", line: 1)]
      ) { $0.write("\(integrations)/Planted.swift", "let r = rename(a, b)\n") },
      Check.clean("banned", "the title intent gnome.rename(_:to:) is not a file operation") {
        $0.write("\(model)/Gnome+Intents.swift", "public func rename(_ id: IssueID, to title: String) { }\n")
        $0.write("\(ui)/Inspector.swift", "gnome.rename(id, to: $0)\n")
      },
      Check.fails(
        "banned", "the app layer spawns no processes and names no shell",
        expect: [
          Expect("`Process()` is banned here", path: "\(model)/Planted.swift", line: 1),
          Expect("`\"/bin/sh\"` is banned here", path: "\(ui)/Planted.swift", line: 1),
        ]
      ) {
        $0.write("\(model)/Planted.swift", "let p = Process()\n")
        $0.write("\(ui)/Planted.swift", "let s = \"/bin/sh\"\n")
      },
    ]
  }

  // MARK: GnomeModel

  private static func modelBans() -> [SelfTestCase] {
    let planted = "\(model)/RunSession.swift"
    return [
      Check.fails(
        "banned", "A2: unstructured tasks only in Gnome.swift (spawn)",
        expect: [
          Expect("`Task {` is banned here: A2", path: planted, line: 1),
          Expect("`Task {` is banned here", line: 2),
          Expect("`Task.detached` is banned here", line: 3),
        ]
      ) {
        $0.write(
          planted, "let a = Task { await run() }\nlet b = _Concurrency.Task { await run() }\nTask.detached { }\n")
      },
      Check.clean("banned", "A2: spawn in Gnome.swift; Task types, Task.sleep and BoardTask elsewhere") {
        $0.write(AppLayerBans.gnomeFile, "func spawn() { _Concurrency.Task { await work() } }\n")
        $0.write(
          "\(AppLayerBans.model)/RunSession.swift",
          "var watchdog: _Concurrency.Task<Void, Never>?\ntry await Task.sleep(for: .seconds(10))\n"
            + "let t = BoardTask(id: id)\nlet d = ConnectTask { }\n")
      },
      Check.fails(
        "banned", "M4: a toast never shows a literal composed at the call site",
        expect: [
          Expect("`attention.show(\"` is banned here: M4", path: planted, line: 1),
          Expect("`attention.show( \"` is banned here", line: 2),
          Expect("`attention.show(\"` is banned here", path: "\(ui)/Planted.swift", line: 1),
        ]
      ) {
        $0.write(planted, "attention.show(\"failed\")\nattention.show(\n  \"failed\")\n")
        $0.write("\(ui)/Planted.swift", "gnome.attention.show(\"failed\")\n")
      },
      Check.clean("banned", "M4: L10n strings and error messages") {
        $0.write(
          "\(AppLayerBans.model)/Extra.swift",
          "attention.show(L10n.refetchingLinks)\nattention.show(error.message.string)\n")
      },
      Check.fails(
        "banned", "A3: an intent never adopts CommandResult.board",
        expect: [Expect("`result.board` is banned here: A3", path: planted, line: 1)]
      ) { $0.write(planted, "index = BoardIndex(board: result.board)\n") },
      Check.clean("banned", "A3: the task of a result is fine") {
        $0.write("\(AppLayerBans.model)/Extra.swift", "open(result.task.id)\n")
      },
      Check.fails(
        "banned", "A20: GnomeModel never re-exports the core, the store or the integrations",
        expect: [
          Expect("`public import TaskboardCore` is banned here: A20", path: planted, line: 1),
          Expect("`public import JSCompat` is banned here", line: 2),
          Expect("`@_exported import` is banned here", line: 3),
          Expect("`public import GnomeIntegrations` is banned here", path: "\(ui)/Planted.swift", line: 1),
        ]
      ) {
        $0.write(planted, "public import TaskboardCore\npublic import JSCompat\n@_exported import Observation\n")
        $0.write("\(ui)/Planted.swift", "public import GnomeIntegrations\n")
      },
      Check.clean("banned", "A20: internal core imports and public framework imports") {
        $0.write(
          "\(AppLayerBans.model)/Extra.swift",
          "internal import TaskboardCore\ninternal import JSCompat\npublic import Observation\npublic import Foundation\n"
        )
        $0.write("\(AppLayerBans.ui)/Extra.swift", "public import GnomeModel\n")
      },
    ]
  }

  // MARK: secrets

  private static func secretBans() -> [SelfTestCase] {
    let planted = "\(model)/Preferences.swift"
    return [
      Check.fails(
        "banned", "A12: secrets never go to UserDefaults",
        expect: [
          Expect("A12: secrets", path: planted, line: 1),
          Expect("A12: secrets", path: planted, line: 2),
          Expect("A12: secrets", path: planted, line: 3),
          Expect("A12: secrets", path: planted, line: 4),
          Expect("A12: secrets", path: "\(integrations)/Planted.swift", line: 1),
        ]
      ) {
        $0.write(
          planted,
          "let tokenStore = UserDefaults.standard\nlet v = UserDefaults.standard.string(forKey: \"k\"); let credential = v\n"
            + "store.set(v, forKey: \"notion-client-secret\")\n@AppStorage(\"slack-token\") private var t = \"\"\n")
        $0.write("\(integrations)/Planted.swift", "UserDefaults.standard.set(accessToken, forKey: \"k\")\n")
      },
      Check.clean("banned", "A12: preferences keys and comments about tokens are fine") {
        $0.write(
          "\(AppLayerBans.model)/Preferences.swift",
          "defaults.set(theme, forKey: \"gnome-theme\")\n// never UserDefaults for a token\nlet saved = defaults.string(forKey: \"gnome-agent-run\")\n"
        )
      },
      Check.fails(
        "banned", "A12: the Keychain API only in Keychain.swift",
        expect: [
          Expect("`SecItemAdd` is banned here: A12", path: "\(integrations)/Connectors.swift", line: 1),
          Expect("`SecItemCopyMatching` is banned here", path: "\(model)/Planted.swift", line: 1),
        ]
      ) {
        $0.write("\(integrations)/Connectors.swift", "let s = SecItemAdd(query, nil)\n")
        $0.write("\(model)/Planted.swift", "let s = SecItemCopyMatching(query, &out)\n")
      },
      Check.clean("banned", "A12: SecItem* in Keychain.swift") {
        $0.write(AppLayerBans.keychainFile, "SecItemAdd(q, nil)\nSecItemUpdate(q, a)\nSecItemDelete(q)\n")
      },
    ]
  }
}
