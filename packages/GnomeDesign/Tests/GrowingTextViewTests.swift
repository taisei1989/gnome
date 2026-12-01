import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

// The invariants of GrowingTextView (D8, A9): each one drives the REAL NSTextView through the representable (hosted
// in an offscreen window via NSHostingView, so makeNSView / updateNSView / Coordinator run) and simulates Japanese
// IME composition with the NSTextInputClient calls the input method makes: setMarkedText, insertText, unmarkText and
// doCommand(by:).

private let noRange = NSRange(location: NSNotFound, length: 0)

/// An offscreen window that can be key (I5 needs a key window to lose).
private final class KeyableWindow: NSWindow {
  override var canBecomeKey: Bool { true }
}

@MainActor
final class EditorHarness {
  enum Mode {
    case committed(String)
    case draft(String)
  }

  // What the surface owns.
  var value: String
  var draft: String
  let isDraft: Bool
  var activity = GrowingTextView.Activity()
  var focusRequest: GrowingTextView.FocusRequest?
  var width: CGFloat = 300

  // What the editor reported.
  var draftWrites: [String] = []
  var commits: [String] = []
  var generationOfCommits: [Int] = []
  var endEditingCalls = 0
  var focusNextCalls = 0
  var activityLog: [GrowingTextView.Activity] = []
  var generation = 0

  // Configuration.
  var returnKey: GrowingTextView.ReturnKey
  var escapeKey: GrowingTextView.EscapeKey
  var minHeight: CGFloat?
  var maxHeight: CGFloat?
  var role: TextRole = .prose

  let hosting: NSHostingView<AnyView>
  let window: NSWindow

  init(
    _ mode: Mode, returnKey: GrowingTextView.ReturnKey = .newline,
    escapeKey: GrowingTextView.EscapeKey = .passThrough, minHeight: CGFloat? = nil, maxHeight: CGFloat? = nil
  ) {
    switch mode {
    case .committed(let text):
      value = text
      draft = ""
      isDraft = false
    case .draft(let text):
      value = ""
      draft = text
      isDraft = true
    }
    self.returnKey = returnKey
    self.escapeKey = escapeKey
    self.minHeight = minHeight
    self.maxHeight = maxHeight
    hosting = NSHostingView(rootView: AnyView(EmptyView()))
    hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 400)
    _ = NSApplication.shared
    window = KeyableWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 420, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = Appearances.aqua
    window.contentView = hosting
    window.orderFrontRegardless()
    render()
  }

  /// Re-renders the SwiftUI root from the current state (what a state change would do).
  func render() {
    let generation = generation
    let content: GrowingTextView.Content =
      isDraft
      ? .draft(
        Binding(
          get: { self.draft },
          set: {
            self.draft = $0
            self.draftWrites.append($0)
          }))
      : .committed(
        value: value,
        onCommit: {
          self.commits.append($0)
          self.generationOfCommits.append(generation)
        })
    let activityBinding = Binding(
      get: { self.activity },
      set: {
        self.activity = $0
        self.activityLog.append($0)
      })
    var editor = GrowingTextView(
      content, placeholder: "Placeholder", returnKey: returnKey, escapeKey: escapeKey, minHeight: minHeight,
      maxHeight: maxHeight
    )
    .activity(activityBinding)
    .focus(focusRequest)
    .onEndEditing { self.endEditingCalls += 1 }
    .onFocusNext { self.focusNextCalls += 1 }
    _ = editor  // (modifiers return copies; `editor` is the configured one)
    editor = editor.activity(activityBinding)
    hosting.rootView = AnyView(
      VStack(alignment: .leading) {
        editor.textRole(role).frame(width: width)
        Spacer(minLength: 0)
      }
      .frame(width: 420, height: 400, alignment: .topLeading))
    settle()
  }

  /// Lets work queued with `DispatchQueue.main.async` run: tests execute ON the main queue, so a spun run loop alone
  /// never drains it; yielding the main actor does.
  func flush() async {
    for _ in 0..<4 {
      await Task.yield()
      settle(0.02)
    }
  }

  func settle(_ seconds: TimeInterval = 0.06) {
    hosting.layoutSubtreeIfNeeded()
    pump(seconds)
    hosting.layoutSubtreeIfNeeded()
  }

  var textView: GnomeTextView? { hosting.firstSubview(ofType: GnomeTextView.self) }
  var scrollView: NSScrollView? { textView?.enclosingScrollView }
  var coordinator: GrowingTextView.Coordinator? { textView?.delegate as? GrowingTextView.Coordinator }
  var isFocused: Bool { window.firstResponder === textView }

  func focus() {
    if let textView { _ = window.makeFirstResponder(textView) }
  }

  func blur() { _ = window.makeFirstResponder(nil) }

  func type(_ text: String) { textView?.insertText(text, replacementRange: noRange) }

  func compose(_ text: String) {
    textView?.setMarkedText(
      text, selectedRange: NSRange(location: (text as NSString).length, length: 0), replacementRange: noRange)
  }

  func command(_ selector: Selector) { textView?.doCommand(by: selector) }

  /// The delegate's answer to a command (nil = no editor).
  func handles(_ selector: Selector) -> Bool? {
    guard let textView, let coordinator else { return nil }
    return coordinator.textView(textView, doCommandBy: selector)
  }

  var string: String { textView?.string ?? "<no text view>" }
}

@MainActor
struct GrowingTextViewTests {
  private let newline = #selector(NSResponder.insertNewline(_:))
  private let escape = #selector(NSResponder.cancelOperation(_:))

  // MARK: Configuration

  @Test func isPlainTextWithTheSpecSettings() throws {
    let harness = EditorHarness(.draft("hello"))
    let textView = try #require(harness.textView)
    #expect(!textView.isRichText)
    #expect(textView.allowsUndo)
    #expect(!textView.isAutomaticQuoteSubstitutionEnabled)
    #expect(!textView.isAutomaticDashSubstitutionEnabled)
    #expect(!textView.isAutomaticTextReplacementEnabled)
    #expect(textView.isContinuousSpellCheckingEnabled)
    #expect(textView.textContainerInset == .zero)
    #expect(textView.textContainer?.lineFragmentPadding == 0)
    #expect(textView.delegate != nil)
    #expect(textView.string == "hello")
    #expect(textView.placeholder == "Placeholder")
    #expect(textView.focusRingType == .none)
  }

  @Test func fontColourAndLineBoxComeFromTheRoleAndTheToken() throws {
    let harness = EditorHarness(.draft("hello"))
    let textView = try #require(harness.textView)
    #expect(textView.font == TextRole.prose.nsFont)
    // The SAME NSColor object as the token (D4): SwiftUI and the text engine cannot drift.
    #expect(textView.textColor === GnomeColor.text.nsColor)
    let style = try #require(
      textView.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
    #expect(style.minimumLineHeight == TextRole.prose.lineHeightPoints)
    #expect(style.maximumLineHeight == TextRole.prose.lineHeightPoints)
    let typing = textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle
    #expect(typing?.minimumLineHeight == TextRole.prose.lineHeightPoints)

    harness.role = .panelTitle
    harness.render()
    #expect(textView.font == TextRole.panelTitle.nsFont)
    #expect(
      (textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) == TextRole.panelTitle.nsFont)
  }

  @Test func textColourTokenFollowsTheAppearance() throws {
    let harness = EditorHarness(.draft("hello"))
    let textView = try #require(harness.textView)
    let colour = try #require(textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    #expect(resolve(colour, in: Appearances.aqua) == RGBA(hex: GnomeColor.text.values.light))
    #expect(resolve(colour, in: Appearances.darkAqua) == RGBA(hex: GnomeColor.text.values.dark))
  }

  /// Increase Contrast: the text engine draws with the SAME dynamic tokens, so under a high-contrast appearance the
  /// text colour and the placeholder are the high-contrast variants (SwiftUI cannot show this: it ignores the HC
  /// appearance names, so this is checked on what AppKit actually draws with).
  @Test func textAndPlaceholderResolveHighContrast() throws {
    let harness = EditorHarness(.draft("hello"))
    let textView = try #require(harness.textView)
    let text = try #require(textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    let placeholder = try #require(textView.placeholderAttributes[.foregroundColor] as? NSColor)
    #expect(placeholder === GnomeColor.tertiary.nsColor)
    let hcDark = try #require(Appearances.highContrastDarkAqua)
    let hcLight = try #require(Appearances.highContrastAqua)
    #expect(resolve(placeholder, in: hcDark) == RGBA(hex: try #require(GnomeColor.tertiary.values.highContrastDark)))
    #expect(resolve(placeholder, in: hcLight) == RGBA(hex: try #require(GnomeColor.tertiary.values.highContrastLight)))
    #expect(resolve(placeholder, in: hcDark) != resolve(placeholder, in: Appearances.darkAqua))
    #expect(resolve(text, in: hcDark) == RGBA(hex: GnomeColor.text.values.dark), "text has no HC variant")
  }

  // MARK: Activity

  @Test func reportsFocusAndComposition() throws {
    let harness = EditorHarness(.draft(""))
    #expect(harness.activity == .init())
    harness.focus()
    #expect(harness.isFocused)
    #expect(harness.activity.isFocused && !harness.activity.isComposing)
    harness.compose("にほ")
    #expect(harness.activity.isComposing)
    harness.type("日本")  // the input method resolves the composition
    #expect(!harness.activity.isComposing && harness.activity.isFocused)
    harness.compose("ご")
    #expect(harness.activity.isComposing)
    harness.textView?.unmarkText()
    #expect(!harness.activity.isComposing)
    harness.blur()
    #expect(!harness.activity.isFocused && !harness.activity.isComposing)
  }

  // MARK: I1: no write while marked text exists

  @Test func i1DraftIsNotWrittenWhileComposing() throws {
    let harness = EditorHarness(.draft(""))
    harness.focus()
    harness.type("a")
    #expect(harness.draftWrites == ["a"])
    harness.compose("に")
    harness.compose("にほ")
    harness.compose("にほん")
    #expect(harness.textView?.hasMarkedText() == true)
    #expect(harness.draftWrites == ["a"], "marked text never reaches the draft")
    #expect(harness.draft == "a")
    harness.type("日本")  // composition resolves (replaces the marked range)
    #expect(harness.textView?.hasMarkedText() == false)
    #expect(harness.string == "a日本")
    #expect(harness.draftWrites == ["a", "a日本"], "exactly one write once composition resolved")
  }

  @Test func i1UnmarkTextCommitsTheDraftOnce() throws {
    let harness = EditorHarness(.draft(""))
    harness.focus()
    harness.compose("かな")
    #expect(harness.draftWrites.isEmpty)
    harness.textView?.unmarkText()  // the input method confirms the marked text as typed
    #expect(harness.draft == "かな")
    #expect(harness.draftWrites == ["かな"])
  }

  @Test func i1CancelledCompositionWritesNothingStale() throws {
    let harness = EditorHarness(.draft("x"))
    harness.focus()
    harness.textView?.setSelectedRange(NSRange(location: 1, length: 0))
    harness.compose("に")
    harness.compose("")  // composition cancelled: the marked range is removed
    #expect(harness.textView?.hasMarkedText() == false)
    #expect(harness.string == "x")
    #expect(!harness.draftWrites.contains("xに"))
    #expect(harness.draft == "x")
  }

  @Test func i1CommittedValueIsNotCommittedWhileComposing() throws {
    let harness = EditorHarness(.committed("A"))
    harness.focus()
    harness.compose("にほん")
    #expect(harness.commits.isEmpty)
    #expect(harness.activity.isComposing)
    harness.type("日本")
    #expect(harness.commits.isEmpty, "a commit is the end of the editing session, not a keystroke")
    harness.blur()
    #expect(harness.commits == ["A日本"])
  }

  @Test func i1LeavingMidCompositionConfirmsThenCommitsOnce() throws {
    let harness = EditorHarness(.committed("A"))
    harness.focus()
    harness.compose("にほ")
    harness.blur()  // focus moves away while the IME still has marked text
    #expect(harness.textView?.hasMarkedText() == false, "marked text is resolved, never committed as marked")
    #expect(harness.commits.count == 1)
    #expect(harness.commits.first == harness.string, "the commit is the resolved text")
    #expect(harness.commits.first?.hasPrefix("A") == true)
  }

  // MARK: I2: no clobbering

  @Test func i2CommittedValueWaitsForBlur() throws {
    let harness = EditorHarness(.committed("A"))
    #expect(harness.string == "A")
    harness.focus()
    harness.value = "B"  // an agent changed the title meanwhile
    harness.render()
    #expect(harness.string == "A", "never replaced while first responder")
    harness.blur()
    #expect(harness.commits.isEmpty, "nothing was edited: nothing to commit")
    #expect(harness.string == "B", "the external value arrives on blur")
  }

  @Test func i2UserEditSurvivesAnExternalChangeAndIsCommitted() throws {
    let harness = EditorHarness(.committed("A"))
    harness.focus()
    harness.type("x")
    harness.value = "B"
    harness.render()
    #expect(harness.string == "Ax")
    harness.blur()
    #expect(harness.commits == ["Ax"])
    #expect(harness.string == "Ax")
    harness.value = "C"  // the model's next snapshot, view no longer focused
    harness.render()
    #expect(harness.string == "C")
  }

  @Test func i2ExternalValueIsAppliedWhenNotFocused() throws {
    let harness = EditorHarness(.committed("A"))
    harness.value = "Z"
    harness.render()
    #expect(harness.string == "Z")
    #expect(harness.commits.isEmpty)
  }

  @Test func i2NeverReplacesWhileComposing() throws {
    let harness = EditorHarness(.draft(""))
    harness.focus()
    harness.compose("にほ")
    harness.draft = "external"  // e.g. a draft reset while the user is mid-composition
    harness.render()
    #expect(harness.string == "にほ", "the marked text is untouched")
    #expect(harness.textView?.hasMarkedText() == true)
    harness.type("日本")
    #expect(harness.string == "日本")
  }

  @Test func i2DraftClearedAfterSendIsShownEvenWhileFocused() throws {
    // The composer: the surface clears the draft after sending while the editor still has focus. A draft has no
    // other writer, so this is the one external write that is applied to a focused (not composing) editor.
    let harness = EditorHarness(.draft(""))
    harness.focus()
    harness.type("hello")
    #expect(harness.draft == "hello")
    harness.draft = ""
    harness.render()
    #expect(harness.string == "")
    #expect(harness.isFocused)
  }

  // MARK: I3: Return / Escape only after IME resolution

  @Test func i3WithMarkedTextNothingIsHandledByUs() throws {
    for returnKey in [GrowingTextView.ReturnKey.commit, .focusNext, .newline] {
      for escapeKey in [GrowingTextView.EscapeKey.endEditing, .blurIfNotBlank, .passThrough] {
        let harness = EditorHarness(.committed("A"), returnKey: returnKey, escapeKey: escapeKey)
        harness.focus()
        harness.compose("にほん")
        #expect(harness.handles(newline) == false, "\(returnKey): Return belongs to the input method")
        #expect(harness.handles(escape) == false, "\(escapeKey): Escape belongs to the input method")
        #expect(harness.isFocused)
        #expect(harness.focusNextCalls == 0 && harness.commits.isEmpty && harness.endEditingCalls == 0)
        #expect(harness.textView?.hasMarkedText() == true)
      }
    }
  }

  @Test func i3ReturnCommitResignsWhichCommits() throws {
    let harness = EditorHarness(.committed("Title"), returnKey: .commit)
    harness.focus()
    harness.type("!")
    #expect(harness.handles(newline) == true)
    #expect(!harness.isFocused)
    #expect(harness.commits == ["Title!"])
    #expect(!harness.string.contains("\n"))
  }

  @Test func i3ReturnCommitViaDoCommandBy() throws {
    let harness = EditorHarness(.committed("Title"), returnKey: .commit)
    harness.focus()
    harness.type("!")
    harness.command(newline)
    #expect(!harness.isFocused)
    #expect(harness.commits == ["Title!"])
    #expect(!harness.string.contains("\n"))
  }

  @Test func i3ReturnFocusNextCallsTheCallback() throws {
    let harness = EditorHarness(.draft("Title"), returnKey: .focusNext)
    harness.focus()
    #expect(harness.handles(newline) == true)
    #expect(harness.focusNextCalls == 1)
    #expect(harness.isFocused, "the surface moves focus, not the editor")
    #expect(!harness.string.contains("\n"))
  }

  @Test func i3ReturnNewlineFallsThroughToTheDefault() throws {
    let harness = EditorHarness(.draft("one"), returnKey: .newline)
    harness.focus()
    harness.textView?.setSelectedRange(NSRange(location: 3, length: 0))
    #expect(harness.handles(newline) == false)
    harness.command(newline)
    #expect(harness.string == "one\n")
    #expect(harness.isFocused)
  }

  @Test func i3EscapeEndEditingCommitsAndLeavesEditMode() throws {
    let harness = EditorHarness(.committed("desc"), returnKey: .newline, escapeKey: .endEditing)
    harness.focus()
    harness.type(" more")
    #expect(harness.handles(escape) == true)
    #expect(harness.commits == ["desc more"])
    #expect(harness.endEditingCalls == 1)
    #expect(!harness.isFocused)
  }

  @Test func i3EscapeBlurIfNotBlank() throws {
    let harness = EditorHarness(.draft(""), escapeKey: .blurIfNotBlank)
    harness.focus()
    // blank (empty, or only whitespace / newlines): passes through (closes the inspector)
    #expect(harness.handles(escape) == false)
    harness.type("  \n ")
    #expect(harness.handles(escape) == false)
    #expect(harness.isFocused)
    // non-blank: blur, draft kept
    harness.type("hi")
    #expect(harness.handles(escape) == true)
    #expect(!harness.isFocused)
    #expect(harness.draft.contains("hi"))
  }

  @Test func i3EscapePassThrough() throws {
    let harness = EditorHarness(.draft("text"), escapeKey: .passThrough)
    harness.focus()
    #expect(harness.handles(escape) == false)
    #expect(harness.isFocused)
  }

  @Test func i3OtherCommandsAreNotOurs() throws {
    let harness = EditorHarness(.draft("text"), returnKey: .commit, escapeKey: .endEditing)
    harness.focus()
    #expect(harness.handles(#selector(NSResponder.moveLeft(_:))) == false)
    #expect(harness.handles(#selector(NSResponder.deleteBackward(_:))) == false)
  }

  /// Japanese typing end to end: the Return that confirms a conversion does not commit; the next one does.
  @Test func i3ReturnAfterCompositionResolves() throws {
    let harness = EditorHarness(.committed(""), returnKey: .commit)
    harness.focus()
    harness.compose("にほんご")
    harness.command(newline)  // goes to the input method while marked: not ours
    #expect(harness.isFocused && harness.commits.isEmpty)
    harness.type("日本語")  // ... which confirms the conversion
    harness.command(newline)  // the NEXT Return is ours
    #expect(!harness.isFocused)
    #expect(harness.commits.last?.hasSuffix("日本語") == true)
  }

  // MARK: I4: one commit per session, only if changed

  @Test func i4CommitsOncePerSessionOnlyIfChanged() throws {
    let harness = EditorHarness(.committed("A"), returnKey: .commit)
    // session 1: edited, left by Return (resign) -> one commit, and the later resign path adds nothing
    harness.focus()
    harness.type("b")
    harness.type("c")
    #expect(harness.commits.isEmpty, "no commit while typing")
    harness.command(newline)
    #expect(harness.commits == ["Abc"])
    harness.blur()
    #expect(harness.commits == ["Abc"], "at most once per session")
    harness.value = "Abc"
    harness.render()
    // session 2: nothing changed
    harness.focus()
    harness.blur()
    #expect(harness.commits == ["Abc"], "unchanged: no commit")
    // session 3: typed and reverted
    harness.focus()
    harness.type("z")
    harness.textView?.deleteBackward(nil)
    #expect(harness.string == "Abc")
    harness.blur()
    #expect(harness.commits == ["Abc"], "reverted to the starting text: no commit")
    // session 4: a real change commits again
    harness.focus()
    harness.type("!")
    harness.blur()
    #expect(harness.commits == ["Abc", "Abc!"])
    #expect(harness.endEditingCalls == 4, "every session ends once")
  }

  @Test func i4SessionsAreIndependentAcrossRepeatedFocus() throws {
    let harness = EditorHarness(.committed(""))
    for index in 1...3 {
      harness.focus()
      harness.type("\(index)")
      harness.blur()
      harness.value = harness.string
      harness.render()
    }
    #expect(harness.commits == ["1", "12", "123"])
  }

  // MARK: I5: window deactivation does not end editing

  @Test func i5WindowDeactivationKeepsEditing() throws {
    let harness = EditorHarness(.committed("A"), returnKey: .commit, escapeKey: .endEditing)
    harness.window.makeKey()
    harness.focus()
    harness.type("b")
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: harness.window)
    harness.window.resignKey()
    harness.settle()
    #expect(harness.isFocused, "first responder survives the window losing key")
    #expect(harness.activity.isFocused)
    #expect(harness.commits.isEmpty && harness.endEditingCalls == 0)
    #expect(harness.string == "Ab")
    harness.window.makeKey()
    harness.settle()
    #expect(harness.isFocused && harness.commits.isEmpty)
    harness.blur()
    #expect(harness.commits == ["Ab"])
  }

  // MARK: Re-created representable

  @Test func staleClosuresAreNeverKept() throws {
    let harness = EditorHarness(.committed("A"))
    harness.generation = 1
    harness.render()
    harness.focus()
    harness.type("x")
    harness.generation = 2  // SwiftUI re-renders with new closures while editing
    harness.render()
    harness.generation = 3
    harness.render()
    harness.blur()
    #expect(harness.commits == ["Ax"])
    #expect(harness.generationOfCommits == [3], "the commit goes to the LATEST closure")
  }

  @Test func removingTheEditorWhileEditingKeepsTheText() throws {
    let harness = EditorHarness(.committed("A"))
    harness.focus()
    harness.type("b")
    harness.hosting.rootView = AnyView(EmptyView())  // the surface goes away mid-edit
    harness.settle()
    #expect(harness.commits == ["Ab"])
    // The surface is gone, so there is no edit mode to leave: a teardown writes no view state (writing it while
    // SwiftUI invalidates the graph is an exclusivity violation), only the commit, which is a model intent.
    #expect(harness.endEditingCalls == 0)
  }

  @Test func aRecreatedViewStartsClean() throws {
    let harness = EditorHarness(.committed("A"))
    harness.focus()
    harness.type("b")
    harness.hosting.rootView = AnyView(EmptyView())
    harness.settle()
    harness.value = "Ab"
    harness.render()
    #expect(harness.string == "Ab")
    #expect(!harness.isFocused)
    harness.focus()
    harness.type("c")
    harness.blur()
    #expect(harness.commits == ["Ab", "Abc"])
  }

  // MARK: Focus request

  @Test func focusRequestIsOneShotPerToken() async throws {
    let harness = EditorHarness(.committed("hello"))
    #expect(!harness.isFocused)
    harness.focusRequest = .init(token: 1, caret: 2)
    harness.render()
    await harness.flush()
    #expect(harness.isFocused)
    #expect(harness.textView?.selectedRange() == NSRange(location: 2, length: 0))
    // the same token again does not pull focus back
    harness.blur()
    harness.render()
    await harness.flush()
    #expect(!harness.isFocused)
    // a new token does; no caret means the end
    harness.focusRequest = .init(token: 2)
    harness.render()
    await harness.flush()
    #expect(harness.isFocused)
    #expect(harness.textView?.selectedRange() == NSRange(location: 5, length: 0))
  }

  @Test func focusRequestCaretIsClampedAndUTF16() async throws {
    let harness = EditorHarness(.committed("日本語😀"))  // 3 + 2 UTF-16 units
    harness.focusRequest = .init(token: 1, caret: 99)
    harness.render()
    await harness.flush()
    #expect(harness.textView?.selectedRange() == NSRange(location: 5, length: 0))
  }

  // MARK: Auto-grow

  @Test func growsWithTheTextAndScrollsOnlyAtMaxHeight() throws {
    let harness = EditorHarness(.draft(""), maxHeight: 100)
    let line = TextRole.prose.lineHeightPoints
    let empty = try #require(harness.scrollView).frame.height
    #expect(abs(empty - line) <= 1, "one line when empty: \(empty)")
    #expect(try #require(harness.scrollView).hasVerticalScroller == false)

    harness.focus()
    harness.type("a\nb\nc")
    harness.settle()
    let three = try #require(harness.scrollView).frame.height
    #expect(abs(three - 3 * line) <= 2, "three lines: \(three) vs \(3 * line)")
    #expect(try #require(harness.scrollView).hasVerticalScroller == false)

    harness.type("\nd\ne\nf\ng\nh\ni\nj")
    harness.settle()
    let many = try #require(harness.scrollView)
    #expect(many.frame.height == 100, "clamped to maxHeight: \(many.frame.height)")
    #expect(many.hasVerticalScroller, "the scroller appears only at maxHeight")

    harness.draft = ""
    harness.render()
    #expect(abs(try #require(harness.scrollView).frame.height - line) <= 1, "shrinks back")
    #expect(try #require(harness.scrollView).hasVerticalScroller == false)
  }

  @Test func descriptionRoleGrowsByLineBoxesPlusTheParagraphGap() throws {
    let role = TextRole.description
    let harness = EditorHarness(.draft(""))
    harness.role = role
    harness.render()
    harness.focus()
    harness.type("a\nb")
    harness.settle()
    let expected = 2 * role.lineHeightPoints + role.paragraphSpacing
    let height = try #require(harness.scrollView).frame.height
    #expect(abs(height - expected) <= 2, "two paragraphs: \(height) vs \(expected)")
  }

  @Test func minHeightIsTheFloor() throws {
    let harness = EditorHarness(.draft(""), minHeight: 88)
    #expect(try #require(harness.scrollView).frame.height == 88)
    harness.focus()
    harness.type("one line")
    harness.settle()
    #expect(try #require(harness.scrollView).frame.height == 88)
  }

  @Test func wrapsAtTheProposedWidth() throws {
    let text = String(repeating: "word ", count: 40)
    let harness = EditorHarness(.draft(text))
    harness.width = 400
    harness.render()
    let wide = try #require(harness.scrollView).frame.height
    harness.width = 150
    harness.render()
    let narrow = try #require(harness.scrollView).frame.height
    #expect(narrow > wide * 1.8, "narrower width wraps into more lines: \(narrow) vs \(wide)")
    harness.width = 400
    harness.render()
    #expect(abs(try #require(harness.scrollView).frame.height - wide) <= 1, "and back")
  }

  @Test func composingTextAlsoGrowsTheView() throws {
    let harness = EditorHarness(.draft(""), maxHeight: 200)
    let before = try #require(harness.scrollView).frame.height
    harness.focus()
    harness.compose(String(repeating: "あいうえお", count: 60))
    harness.settle()
    #expect(try #require(harness.scrollView).frame.height > before * 2)
    #expect(harness.draftWrites.isEmpty)
  }

  // MARK: Line box placement

  /// First and last rows (at 2x) with dark ink: where the glyphs of "HEHE" sit.
  private func inkRows(_ rep: NSBitmapImageRep) -> (first: Int, last: Int)? {
    var first: Int?
    var last: Int?
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide {
        if let c = rep.rgba(x: x, y: y), c.alpha > 128, c.red < 128 {
          if first == nil { first = y }
          last = y
          break
        }
      }
    }
    guard let first, let last else { return nil }
    return (first, last)
  }

  /// The description read view is SwiftUI `Text` and its edit mode is this view: with the same role they put the
  /// glyphs at the same place (the exact line box adds its extra above the glyphs in AppKit, at the bottom in
  /// SwiftUI; `baselineOffset` reconciles them), so entering edit mode does not make the text jump.
  @Test(arguments: [TextRole.body, .prose, .description, .sheetTitle, .newIssueTitle, .panelTitle, .cardTitle])
  func editorGlyphsSitWhereSwiftUITextGlyphsDo(role: TextRole) throws {
    let text = "HEHE"
    let swiftUI = Text(verbatim: text).textRole(role).foregroundStyle(Color.black).frame(
      width: 120, alignment: .leading
    )
    .background(Color.white)
    let renderer = ImageRenderer(content: swiftUI)
    renderer.scale = 2
    let cgImage = try #require(renderer.cgImage)
    let expected = try #require(inkRows(srgb(NSBitmapImageRep(cgImage: cgImage))))

    let harness = EditorHarness(.draft(text))
    harness.role = role
    harness.render()
    let textView = try #require(harness.textView)
    textView.textColor = .black
    textView.textStorage?.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: 4))
    let height = Int(role.lineHeightPoints.rounded(.up)) * 2 + 4
    let rep = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = NSSize(width: 120, height: CGFloat(height) / 2)
    textView.cacheDisplay(in: NSRect(x: 0, y: 0, width: 120, height: rep.size.height), to: rep)
    let actual = try #require(inkRows(srgb(rep)))
    let delta = actual.first - expected.first
    #expect(abs(delta) <= 2, "\(role): editor glyphs start \(delta) px (2x) from the SwiftUI Text glyphs")
    if role == .body || role == .prose { #expect(delta == 0, "\(role) lines up exactly") }
    #expect(actual.last - actual.first == expected.last - expected.first, "same glyph height")
  }

  // MARK: Placeholder

  @Test func placeholderIsDrawnInTertiaryOnlyWhenEmpty() throws {
    let harness = EditorHarness(.draft(""))
    let textView = try #require(harness.textView)
    func capture() throws -> NSBitmapImageRep {
      let rep = try #require(textView.bitmapImageRepForCachingDisplay(in: textView.bounds))
      textView.cacheDisplay(in: textView.bounds, to: rep)
      return srgb(rep)
    }
    /// The darkest visibly drawn pixel (text pixels are darker than anything around them).
    func darkest(_ rep: NSBitmapImageRep) -> RGBA? {
      var best: RGBA?
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let c = rep.rgba(x: x, y: y), c.alpha > 120 else { continue }
          if best == nil || c.red + c.green + c.blue < best!.red + best!.green + best!.blue { best = c }
        }
      }
      return best
    }
    let tertiary = RGBA(hex: GnomeColor.tertiary.values.light)
    let text = RGBA(hex: GnomeColor.text.values.light)

    let empty = try capture()
    #expect(empty.inkedPixelCount > 20, "placeholder pixels")
    let placeholder = try #require(darkest(empty))
    // Anti-aliasing only lightens the token: the darkest pixel is at or just above tertiary, far from the text colour.
    #expect(placeholder.isClose(to: tertiary, tolerance: 30), "placeholder is tertiary: \(placeholder)")
    #expect(placeholder.red > text.red + 60, "and not the text colour")

    harness.focus()
    harness.type("x")
    harness.settle()
    harness.textView?.deleteBackward(nil)
    harness.settle()
    #expect(harness.string == "")
    #expect(try capture().inkedPixelCount > 20, "placeholder again after the text is deleted")

    harness.type("Hello")
    harness.settle()
    let filled = try #require(darkest(try capture()))
    #expect(filled.isClose(to: text, tolerance: 40), "typed text is the text token: \(filled)")
    #expect(filled.red < placeholder.red - 40, "no placeholder once there is text")
  }

  @Test func spellcheckFlagIsApplied() throws {
    let harness = EditorHarness(.draft(""))
    #expect(harness.textView?.isContinuousSpellCheckingEnabled == true)
  }

  @Test func scrollingTurnsOnWhenTextExceedsProposedParentHeight() throws {
    let long = (1...12).map { "Line \($0)" }.joined(separator: "\n")
    let hosting = NSHostingView(
      rootView: GrowingTextView(.draft(.constant(long)), placeholder: "", returnKey: .newline, minHeight: 72)
        .textRole(.prose)
        .frame(width: 300, height: 80)
    )
    hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 100)
    let window = KeyableWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.orderFrontRegardless()
    defer { window.close() }
    hosting.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    hosting.layoutSubtreeIfNeeded()
    let scrollView = try #require(hosting.firstSubview(ofType: NSScrollView.self))
    #expect(scrollView.hasVerticalScroller, "fixed parent height smaller than text enables vertical scrolling")
  }
}
