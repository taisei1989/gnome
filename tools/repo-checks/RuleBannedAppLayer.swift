// The `banned` groups of the app layer (ADR docs/adr/0002-native-app-layer.md; rules A1-A21 of AGENTS.md).
// Module boundaries (A1, A16, A20, I3) are NOT here: they fall out of the `imports` and `layers` rules, because
// the layer table gives GnomeUI no module but GnomeModel and GnomeDesign, GnomeModel no UI framework, and
// GnomeIntegrations no UI framework. What is here is what a grep can still say inside an allowed module.
//
// Every pattern is matched against the CODE view (comments and string contents blanked, the quotes of a string
// literal stay), so `Text("x")` is visible and "// Text("x")" is not, except the key-name patterns of the
// secrets group, which need the string contents.

enum AppLayerBans {
  static let design = "packages/GnomeDesign/Sources"
  static let model = "packages/GnomeModel/Sources"
  static let ui = "packages/GnomeUI/Sources"
  static let integrations = "packages/GnomeIntegrations/Sources"

  /// The single places where an otherwise banned thing may live.
  static let gnomeFile = "\(model)/Gnome.swift"
  static let keyboardRouterFile = "\(ui)/KeyboardRouter.swift"
  static let inspectorFile = "\(ui)/Inspector.swift"
  static let pickersFile = "\(ui)/Pickers.swift"
  static let boardFile = "\(ui)/Board.swift"
  static let mainWindowFile = "\(ui)/MainWindow.swift"
  static let integrationsPaneFile = "\(ui)/IntegrationsPane.swift"
  static let tokensFile = "\(design)/Tokens.swift"
  static let toastFile = "\(design)/Toast_AppIcon.swift"
  static let keychainFile = "\(integrations)/Keychain.swift"

  /// Views whose first argument is the visible text (rule A6).
  private static let textViews =
    "Text|Button|Label|Toggle|Picker|TextField|SecureField|Section|LabeledContent|Tab|Menu|DatePicker|Link|"
    + "ProgressView|ContentUnavailableView|Stepper|GroupBox|DisclosureGroup"
  /// Modifiers whose first argument is visible or spoken text (rule A6).
  private static let textModifiers =
    "help|accessibilityLabel|accessibilityHint|accessibilityValue|navigationTitle|navigationSubtitle|badge|"
    + "confirmationDialog|alert"
  /// Literal animations; every custom animation goes through `Motion.*` (rule A18).
  private static let literalAnimations =
    "easeIn|easeOut|easeInOut|linear|spring|snappy|smooth|bouncy|interpolatingSpring|interactiveSpring|default"
  private static let secretWords = "token|secret|credential|password"

  static let groups: [BannedGroup] = [
    // MARK: GnomeUI: views render and forward

    BannedGroup(
      name: "ui-no-unstructured-tasks",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bTask\s*[{(]"#),
        BannedPattern(#"\bTask\.detached\b"#),
        BannedPattern(#"\.task\s*[{(]"#),
        BannedPattern(#"\bDispatchQueue\b"#),
      ],
      message:
        "A2: async work is model-owned; call an intent on Gnome (a draft that depends on the outcome uses the "
        + "intent's `then:` completion). Views never create tasks"
    ),
    BannedGroup(
      name: "ui-no-await",
      scope: .targets(["GnomeUI"]),
      patterns: [BannedPattern(#"\bawait\b"#)],
      message:
        "A2: views never await; the one exception is the BrowserAuthorizer closure in IntegrationsPane.swift that "
        + "the model awaits",
      exceptFiles: [integrationsPaneFile]
    ),
    BannedGroup(
      name: "ui-system-chrome",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\.presentationBackground\b"#),
        BannedPattern(#"\.toolbarBackground\b"#),
        BannedPattern(#"\.scrollContentBackground\b"#),
        BannedPattern(#"\bNSVisualEffectView\b"#),
      ],
      message: "A4: chrome (sidebar, toolbar, sheets, Settings, menus) is system-drawn; no custom chrome backgrounds"
    ),
    BannedGroup(
      name: "ui-literal-tokens",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bColor\(\s*red:"#),
        BannedPattern(#"\bColor\(\s*\.sRGB"#),
        BannedPattern(#"\bColor\(\s*""#),
        BannedPattern(#"#colorLiteral"#),
        BannedPattern(#"\bNSColor\("#),
        BannedPattern(#"\.font\(\s*\.system\(\s*size:"#),
        BannedPattern(#"\bFont\.system\(\s*size:"#),
        BannedPattern(#"\bFont\.custom\("#),
        BannedPattern(#"\.font\(\s*\.custom\("#),
        BannedPattern(#"\bcornerRadius:\s*[0-9]"#),
      ],
      message:
        "A5: colours, fonts and radii come from GnomeDesign tokens (GnomeColor, TextRole, Radius), never literals; "
        + "a new value is a new named token that cites its style.css rule"
    ),
    BannedGroup(
      name: "ui-literal-strings",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\b(?:"# + textViews + #")\(\s*""#, spansLines: true),
        BannedPattern(#"\.(?:"# + textModifiers + #")\(\s*""#, spansLines: true),
      ],
      message:
        "A6: user-visible text comes from L10n (GnomeModel); user content is `Text(verbatim:)` or a String "
        + "variable, never a literal (a literal is a LocalizedStringKey and is parsed as Markdown)"
    ),
    BannedGroup(
      name: "ui-bare-key-shortcuts",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bmodifiers:\s*\[\s*\]"#),
        BannedPattern(#"\.keyboardShortcut\(\s*\.(?:delete|deleteForward)\b"#),
        BannedPattern(#"\bKeyboardShortcut\(\s*\.(?:delete|deleteForward)\b"#),
      ],
      message:
        "A8: a menu shortcut needs a command or control modifier (a bare key would steal typing; bare keys live in "
        + "KeyboardRouter.swift) and nothing is bound to command-delete (it deletes to the line start in text)"
    ),
    BannedGroup(
      name: "ui-table-shortcuts",
      scope: .targets(["GnomeUI"]),
      patterns: [BannedPattern(#"\.keyboardShortcut\(\s*""#)],
      message:
        "A19: a command's shortcut is spelled once, in CommandSpec (GnomeModel), and applied by CommandButton "
        + "(Commands.swift); a literal key here is a second table"
    ),
    BannedGroup(
      name: "ui-onkeypress",
      scope: .targets(["GnomeUI"]),
      patterns: [BannedPattern(#"\.onKeyPress\b"#)],
      message:
        "A8: .onKeyPress only on a focused non-text view for that view's own activation (the description read "
        + "view in Inspector.swift) or on the palette's search field (Pickers.swift: arrows and digits inside its "
        + "sheet, which the router ignores); window-wide keys live in KeyboardRouter",
      exceptFiles: [inspectorFile, pickersFile]
    ),
    BannedGroup(
      name: "ui-single-window",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bWindowGroup\b"#),
        BannedPattern(#"\bDocumentGroup\b"#),
        BannedPattern(#"\bopenWindow\(\s*value:"#),
      ],
      message: "A15: single instance: one `Window` scene; no window per issue (05 pitfall 17)"
    ),
    BannedGroup(
      name: "ui-motion",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bmatchedGeometryEffect\b"#),
        BannedPattern(#"\.animation\(\s*\.(?:"# + literalAnimations + #")\b"#),
        BannedPattern(#"\bwithAnimation\(\s*\.(?:"# + literalAnimations + #")\b"#),
        BannedPattern(#"\bAnimation\.(?:"# + literalAnimations + #")\b"#),
      ],
      message:
        "A18: motion goes through `Motion.*` (GnomeDesign), which honours Reduce Motion; no matchedGeometryEffect "
        + "across lazy board columns"
    ),
    BannedGroup(
      name: "ui-one-confirmation-dialog",
      scope: .targets(["GnomeUI"]),
      patterns: [BannedPattern(#"\.confirmationDialog\("#)],
      message:
        "U3: the delete confirmation is ONE root .confirmationDialog driven by gnome.deleteRequest (MainWindow.swift)",
      exceptFiles: [mainWindowFile]
    ),
    BannedGroup(
      name: "ui-toolbar-on-board",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\.searchable\("#),
        BannedPattern(#"\.toolbar\s*\{"#),
        BannedPattern(#"\bToolbarItem(?:Group)?\b"#),
        BannedPattern(#"\bDefaultToolbarItem\b"#),
        BannedPattern(#"\bToolbarSpacer\b"#),
      ],
      message:
        "U2: the toolbar and search attach to the board (detail) content in Board.swift, never to the split view or "
        + "the inspector, so they stay above the board under Liquid Glass",
      exceptFiles: [boardFile]
    ),
    BannedGroup(
      name: "ui-window-metrics",
      scope: .targets(["GnomeUI"]),
      patterns: [
        BannedPattern(#"\bmin(?:Width|Height)\s*:\s*[0-9]"#),
        BannedPattern(#"\b(?:inspectorColumnWidth|navigationSplitViewColumnWidth)\([^)]*\b[0-9]"#),
        BannedPattern(#"\.defaultSize\(\s*(?:width:\s*)?[0-9]"#),
      ],
      message:
        "A21: window and column sizes come from GnomeDesign `Metric` (the minimum window size is derived from the "
        + "sidebar, board and inspector minimums), never a number in a view"
    ),

    // MARK: GnomeDesign and GnomeUI

    BannedGroup(
      name: "text-input",
      scope: .targets(["GnomeDesign", "GnomeUI"]),
      patterns: [
        BannedPattern(#"\bTextEditor\s*\("#),
        BannedPattern(#"\baxis:\s*\.vertical"#),
      ],
      message:
        "A9: multi-line text input is GrowingTextView and only GrowingTextView (IME-safe Return/Escape, marked "
        + "text); no TextEditor and no TextField(axis: .vertical)"
    ),
    BannedGroup(
      name: "binding-closure",
      scope: .targets(["GnomeDesign", "GnomeUI"]),
      patterns: [
        BannedPattern(#"\bset:\s*(?!nil\b|true\b|false\b)[A-Za-z_][A-Za-z0-9_.]*\s*\)"#),
        BannedPattern(#"\bisTargeted:\s*[A-Za-z_][A-Za-z0-9_.]*\s*\)"#),
      ],
      message:
        "A14: never pass a method reference where SwiftUI expects a closure (Binding set:, isTargeted:); write "
        + "`{ f($0) }`: Swift 6.3.3 crashes in IRGen on the @isolated(any) reabstraction thunk"
    ),
    BannedGroup(
      name: "resolved-colors",
      scope: .targets(["GnomeDesign", "GnomeUI"]),
      patterns: [BannedPattern(#"\.cgColor\b"#), BannedPattern(#"\busingColorSpace\b"#)],
      message:
        "D4: colour tokens are dynamic NSColors; a resolved copy (cgColor, usingColorSpace) goes stale on an "
        + "appearance change. Resolve only inside Tokens.swift",
      exceptFiles: [tokensFile]
    ),
    BannedGroup(
      name: "exact-line-box",
      scope: .targets(["GnomeDesign", "GnomeUI"]),
      patterns: [
        BannedPattern(#"\.lineHeight\(\s*\.multiple\b"#),
        BannedPattern(#"\blineHeightMultiple\b"#),
      ],
      message: "D5: text roles render CSS line boxes as exact points (TextRole.lineHeight), never a multiple"
    ),
    BannedGroup(
      name: "design-native-controls",
      scope: .targets(["GnomeDesign"]),
      patterns: [BannedPattern(#"\b(?:ToggleStyle|PickerStyle|MenuStyle|DatePickerStyle)\b"#)],
      message:
        "D3: a style exists only where no system control renders the reference element; this package has no "
        + "toggle, switch, segmented, select or date style"
    ),
    BannedGroup(
      name: "glass-only-on-floating-controls",
      scope: .pathPrefixes([design, model, ui]),
      patterns: [
        BannedPattern(#"\.glassEffect\b"#),
        BannedPattern(#"\bGlassEffectContainer\b"#),
      ],
      message:
        "A4/A11: glass is for floating controls only: the toast (GnomeDesign/Toast_AppIcon.swift) and system "
        + "controls; never on cards, columns, the inspector or the timeline",
      exceptFiles: [toastFile]
    ),
    BannedGroup(
      name: "event-monitors",
      scope: .targets(["GnomeDesign", "GnomeUI"]),
      patterns: [BannedPattern(#"\badd(?:Local|Global)MonitorForEvents\b"#)],
      message: "A8: window-wide bare keys live only in KeyboardRouter.swift",
      exceptFiles: [keyboardRouterFile]
    ),

    // MARK: GnomeModel and the secrets

    BannedGroup(
      name: "model-owned-tasks",
      scope: .targets(["GnomeModel"]),
      patterns: [
        BannedPattern(#"\bTask\s*[{(]"#),
        BannedPattern(#"\bTask\.detached\b"#),
      ],
      message:
        "A2: unstructured tasks are created only by `Gnome.spawn` (Gnome.swift), the one place that owns async work; "
        + "everything else calls spawn (`Task.sleep` and Task types are fine)",
      exceptFiles: [gnomeFile]
    ),
    BannedGroup(
      name: "toast-text",
      scope: .targets(["GnomeModel", "GnomeUI"]),
      patterns: [BannedPattern(#"\battention\.show\(\s*""#, spansLines: true)],
      message:
        "M4: a toast shows `TaskboardError.message`, `BridgeError.message`, `ConnectError.message` or an L10n "
        + "string verbatim; never text composed at the call site"
    ),
    BannedGroup(
      name: "index-writer",
      scope: .targets(["GnomeModel"]),
      patterns: [BannedPattern(#"\b(?:result|commandResult)\.board\b"#)],
      message:
        "A3: an intent never adopts `CommandResult.board`; the new snapshot arrives through store.events() and "
        + "`Gnome.receive(_:)`, the only writer of `index`"
    ),
    BannedGroup(
      name: "presentation-boundary",
      scope: .targets(["GnomeModel", "GnomeUI", "GnomeDesign"]),
      patterns: [
        BannedPattern(
          #"\b(?:public|package)\s+import\s+(?:TaskboardCore|JSCompat|TaskboardStore|TaskboardMCP|GnomeIntegrations|GnomeInstall)\b"#
        ),
        BannedPattern(#"@_exported\s+import\b"#),
      ],
      message:
        "A20: core, store and integration modules are `internal import` in GnomeModel, so no JSString, BoardTask, "
        + "TaskID or store type can appear in its public API (the build then enforces the presentation boundary)"
    ),
    BannedGroup(
      name: "secrets-in-keychain-only",
      scope: .targets(["GnomeIntegrations", "GnomeModel", "GnomeUI"]),
      patterns: [
        BannedPattern(#"(?i)UserDefaults[^\n]*(?:"# + secretWords + #")"#, view: .text),
        BannedPattern(#"(?i)(?:"# + secretWords + #")[^\n]*UserDefaults"#, view: .text),
        BannedPattern(#"(?i)forKey:\s*"[^"]*(?:"# + secretWords + #")"#, view: .text),
        BannedPattern(#"(?i)@AppStorage\(\s*"[^"]*(?:"# + secretWords + #")"#, view: .text),
      ],
      message:
        "A12: secrets (tokens, client secrets, credentials) live only in the Keychain (SecretStore), never in UserDefaults"
    ),
    BannedGroup(
      name: "secitem-only-in-keychain",
      scope: .allNonTestTargetsExcept([]),
      patterns: [BannedPattern(#"\bSecItem(?:Add|Update|CopyMatching|Delete)\b"#)],
      message: "A12: the Keychain API is called only by KeychainSecretStore (GnomeIntegrations/Keychain.swift)",
      exceptFiles: [keychainFile]
    ),
  ]
}
