// AppKit seam #1 of 3: the ONE multi-line text editor (rule A9: no `TextEditor` anywhere).
//
// Why AppKit: SwiftUI's TextEditor has no placeholder, no intrinsic auto-grow, no Return/Escape hook, and rewriting
// its bound String during IME composition corrupts marked text (05 section 1.1). Every reference text surface needs
// those: Enter-blurs title, Cmd+Enter-sends composer, Enter-moves-focus new-issue title, auto-grow up to 240 pt,
// `isComposing` guards.
//
// What it deliberately does NOT do: submit. Cmd+Return belongs to the SwiftUI button of each surface
// (`.keyboardShortcut(activity.isComposing ? nil : .submit)`), so there is exactly one submit handler per surface
// and the editor only REPORTS focus/composition through `activity` (rule A10).
//
// Invariants (each is a unit/UI test that types Japanese through the input-method test hook):
//   I1 SwiftUI state is never written while `hasMarkedText()`: marked text never reaches a draft or the model.
//   I2 The text storage is never replaced while the view is first responder or composing (an agent's concurrent
//      edit cannot clobber typing; reference `setFieldValue` rule). A `.committed` value is refreshed on the next
//      blur. The one exception is a `.draft` binding that is cleared or replaced by its own surface (the composer
//      after sending) while the editor has focus: nobody else writes a draft, so that is applied at once, still
//      never while composing.
//   I3 Return / Escape are interpreted only after IME resolution: while composing they go to the input method.
//   I4 `.committed` calls `onCommit` at most once per editing session, only if the text changed.
//   I5 Window deactivation does not end editing (NSTextView keeps first responder; reference `hasFocus()` rule).
//
// MARK: Usage
//
//   // inspector title: value in, commit out; Return blurs
//   GrowingTextView(.committed(value: title) { gnome.rename(id, to: $0) }, placeholder: L10n.issueTitle,
//                   returnKey: .commit)
//     .textRole(.panelTitle)
//   // composer: two-way draft, grows to 240 then scrolls, reports composition to gate the send shortcut
//   GrowingTextView(.draft($comment), placeholder: L10n.commentPlaceholder, returnKey: .newline,
//                   escapeKey: .blurIfNotBlank, maxHeight: Metric.composerMaxTextHeight)
//     .activity($composer).textRole(.prose)
//   // description edit mode: focus with the caret on appear, Esc commits and leaves edit mode
//   GrowingTextView(.committed(value: text) { gnome.setDescription(id, $0) }, placeholder: L10n.addDescription,
//                   returnKey: .newline, escapeKey: .endEditing, minHeight: 88, textColor: .muted)
//     .focus(.init(token: 1, caret: caret)).onEndEditing { editing = false }.textRole(.description)

public import AppKit
public import SwiftUI

public struct GrowingTextView: NSViewRepresentable {
  public enum Content {
    /// Shows `value` unless focused (I2); on blur or `.commit` Return calls `onCommit(newText)` iff changed (I4).
    case committed(value: String, onCommit: (String) -> Void)
    /// Two-way bound draft (composer, sheet fields). Writes happen on every non-composing change (I1); external
    /// writes (e.g. clearing after send) are applied unless composing (I2).
    case draft(Binding<String>)
  }

  public enum ReturnKey: Sendable {
    /// Panel title: resign first responder (which commits).
    case commit
    /// Description, composer, run message, new-issue description.
    case newline
    /// New-issue title: move focus to the next field (`onFocusNext`).
    case focusNext
  }

  public enum EscapeKey: Sendable {
    /// Description edit mode: commit + `onEndEditing`, focus goes back to the read view.
    case endEditing
    /// Composer: non-blank: blur (draft kept); blank: pass through (closes the inspector).
    case blurIfNotBlank
    /// Up the responder chain (sheet cancel, KeyboardRouter).
    case passThrough
  }

  /// Reported to SwiftUI so a surface can gate its submit shortcut and draw focus chrome on its wrapper.
  public struct Activity: Equatable, Sendable {
    public var isFocused = false
    public var isComposing = false
    public init() {}
  }

  /// One-shot focus request; a new `token` re-triggers. `caret` is a UTF-16 offset, nil = end.
  public struct FocusRequest: Equatable, Sendable {
    public let token: Int
    public let caret: Int?
    public init(token: Int, caret: Int? = nil) {
      self.token = token
      self.caret = caret
    }
  }

  let content: Content
  let placeholder: String
  let returnKey: ReturnKey
  let escapeKey: EscapeKey
  let minHeight: CGFloat?
  let maxHeight: CGFloat?
  let textColor: GnomeColor
  let spellcheck: Bool
  var activityBinding: Binding<Activity>?
  var focusRequest: FocusRequest?
  var endEditing: (() -> Void)?
  var focusNext: (() -> Void)?

  public init(
    _ content: Content, placeholder: String, returnKey: ReturnKey, escapeKey: EscapeKey = .passThrough,
    minHeight: CGFloat? = nil, maxHeight: CGFloat? = nil, textColor: GnomeColor = .text, spellcheck: Bool = true
  ) {
    self.content = content
    self.placeholder = placeholder
    self.returnKey = returnKey
    self.escapeKey = escapeKey
    self.minHeight = minHeight
    self.maxHeight = maxHeight
    self.textColor = textColor
    self.spellcheck = spellcheck
  }

  public func activity(_ binding: Binding<Activity>) -> Self {
    var copy = self
    copy.activityBinding = binding
    return copy
  }

  public func focus(_ request: FocusRequest?) -> Self {
    var copy = self
    copy.focusRequest = request
    return copy
  }

  public func onEndEditing(_ action: @escaping () -> Void) -> Self {
    var copy = self
    copy.endEditing = action
    return copy
  }

  public func onFocusNext(_ action: @escaping () -> Void) -> Self {
    var copy = self
    copy.focusNext = action
    return copy
  }

  public func makeCoordinator() -> Coordinator { Coordinator() }

  public func makeNSView(context: Context) -> NSScrollView {
    let storage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    storage.addLayoutManager(layoutManager)
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    layoutManager.addTextContainer(container)

    // An explicit TextKit 1 stack: line boxes (exact min/max line height) and height measurement are predictable.
    let textView = GnomeTextView(frame: .zero, textContainer: container)
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isAutomaticLinkDetectionEnabled = false
    textView.isAutomaticDataDetectionEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.isContinuousSpellCheckingEnabled = spellcheck
    textView.usesFontPanel = false
    textView.drawsBackground = false
    textView.focusRingType = .none
    textView.textContainerInset = .zero
    textView.isHorizontallyResizable = false
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.minSize = .zero
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.placeholder = placeholder
    textView.setAccessibilityPlaceholderValue(placeholder)

    let scrollView = GrowingScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasHorizontalScroller = false
    scrollView.hasVerticalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = NSEdgeInsetsZero
    scrollView.documentView = textView

    let coordinator = context.coordinator
    coordinator.parent = self
    coordinator.textView = textView
    coordinator.scrollView = scrollView
    textView.delegate = coordinator
    textView.onFocusChange = { [weak coordinator] focused in coordinator?.focusChanged(focused) }
    textView.onMarkedTextChange = { [weak coordinator] composing in coordinator?.markedTextChanged(composing) }
    textView.onMovedToWindow = { [weak coordinator] in coordinator?.applyPendingFocus() }

    coordinator.applyStyle(role: context.environment.gnomeTextRole, color: textColor)
    coordinator.replaceText(with: currentValue)
    return scrollView
  }

  public func updateNSView(_ nsView: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self  // never a stale closure: every render refreshes the parent
    guard let textView = nsView.documentView as? GnomeTextView else { return }
    coordinator.textView = textView
    coordinator.scrollView = nsView

    textView.placeholder = placeholder
    textView.setAccessibilityPlaceholderValue(placeholder)
    if textView.isContinuousSpellCheckingEnabled != spellcheck {
      textView.isContinuousSpellCheckingEnabled = spellcheck
    }
    coordinator.applyStyle(role: context.environment.gnomeTextRole, color: textColor)
    coordinator.applyExternalValue()

    // The focus request is one-shot: a new token focuses once, and the focus happens after this update pass
    // (`becomeFirstResponder` reports activity: a state write must not happen while SwiftUI is updating).
    if let request = focusRequest, request.token != coordinator.lastFocusToken {
      coordinator.lastFocusToken = request.token
      coordinator.pendingFocus = request
      DispatchQueue.main.async { [weak coordinator] in coordinator?.applyPendingFocus() }
    }
    textView.needsDisplay = true
  }

  public static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
    coordinator.tearDown()
  }

  /// Auto-grow: height of the laid-out text at the proposed width, clamped to [minHeight ?? one line, maxHeight];
  /// beyond maxHeight the scroll view scrolls (composer 240, run message 120...260).
  public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let textView = nsView.documentView as? GnomeTextView else { return nil }
    let coordinator = context.coordinator
    coordinator.applyStyle(role: context.environment.gnomeTextRole, color: textColor)
    let role = context.environment.gnomeTextRole

    var width: CGFloat = 0
    if let proposed = proposal.width, proposed.isFinite { width = proposed }
    if width <= 0 { width = nsView.frame.width > 0 ? nsView.frame.width : Self.fallbackWidth }

    let lower = max(minHeight ?? 0, role.lineHeightPoints)
    var upper = maxHeight.map { max($0, lower) } ?? CGFloat.greatestFiniteMagnitude
    // When the parent fixes our height (e.g. a sheet whose window does not grow), enable scrolling once text exceeds
    // the available height instead of clipping without a scrollbar.
    if let proposedHeight = proposal.height, proposedHeight.isFinite, proposedHeight > 0 {
      upper = min(upper, max(proposedHeight, lower))
    }
    var content = textView.contentHeight(width: width)
    var scrolls = content > upper
    // Legacy (always visible) scrollers take width from the text: wrap again at the width that is left.
    if scrolls, nsView.scrollerStyle == .legacy {
      let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
      content = textView.contentHeight(width: max(width - scroller, 1))
      scrolls = content > upper
    }
    if nsView.hasVerticalScroller != scrolls { nsView.hasVerticalScroller = scrolls }
    return CGSize(width: width, height: min(max(content, lower), upper))
  }

  static let fallbackWidth: CGFloat = 240

  /// The text the view should show: the committed value, or the draft.
  var currentValue: String {
    switch content {
    case .committed(let value, _): value
    case .draft(let binding): binding.wrappedValue
    }
  }

  @MainActor public final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: GrowingTextView?
    weak var textView: GnomeTextView?
    weak var scrollView: NSScrollView?

    /// The text when the current editing session (first-responder period) began; `.committed` commits iff it changed.
    var textAtBeginEditing = ""
    private var inSession = false
    /// Set by `tearDown()` (from `dismantleNSView`): SwiftUI is invalidating the graph that owns our bindings.
    private var dismantling = false
    var lastFocusToken: Int?
    var pendingFocus: FocusRequest?
    private var appliedStyle: StyleKey?

    private struct StyleKey: Equatable {
      let role: TextRole
      let color: GnomeColor
    }

    // MARK: Session (focus period)

    /// `becomeFirstResponder`: a new editing session starts and the surface learns about focus.
    func focusChanged(_ focused: Bool) {
      if focused {
        beginSession()
      } else {
        endSession()
      }
    }

    private func beginSession() {
      guard !inSession, let textView else { return }
      inSession = true
      textAtBeginEditing = textView.string
      setActivity(focused: true, composing: textView.hasMarkedText())
    }

    /// Focus left (or the view goes away): finish composition, commit at most once, report, let the surface leave
    /// edit mode, and show an external value that arrived while we were focused (I2: it arrives on blur).
    private func endSession() {
      guard inSession, let textView, let parent else { return }
      inSession = false
      // Leaving mid-composition confirms the marked text; commit only once nothing is marked (I1).
      if textView.hasMarkedText() { textView.unmarkText() }
      let text = textView.string
      if dismantling {
        finishAfterTeardown(parent, text: text, changed: text != textAtBeginEditing)
        return
      }
      switch parent.content {
      case .committed(let value, let onCommit):
        if text != textAtBeginEditing {
          onCommit(text)  // I4: once per session, only if it changed
        } else if text != value {
          replaceText(with: value)
        }
      case .draft(let binding):
        if binding.wrappedValue != text { binding.wrappedValue = text }
      }
      setActivity(focused: false, composing: false)
      parent.endEditing?()
    }

    /// The representable is going away while still editing: do not lose the text.
    func tearDown() {
      dismantling = true
      endSession()
      textView?.onFocusChange = nil
      textView?.onMarkedTextChange = nil
      textView?.onMovedToWindow = nil
      textView?.delegate = nil
    }

    /// The end of a session whose view is being dismantled. SwiftUI is invalidating the graph that owns this view's
    /// state, and writing a binding or `@State` now is an exclusivity violation: it crashed with "Simultaneous
    /// accesses" when a window closed mid-edit (CI, `theFixtureWindowOpensEveryIssueWithoutHittingAStub`). So only
    /// what must not be lost happens: a committed value is committed (I4: at most once; `onCommit` is a model intent,
    /// not view state). The draft, the activity report and the end-of-editing callback all belong to view state that
    /// is going away with this view (a draft is also already synced on every resolved edit), so they are skipped.
    private func finishAfterTeardown(_ parent: GrowingTextView, text: String, changed: Bool) {
      if case .committed(_, let onCommit) = parent.content, changed { onCommit(text) }
    }

    // MARK: Activity

    private func setActivity(focused: Bool? = nil, composing: Bool? = nil) {
      guard let binding = parent?.activityBinding else { return }
      var next = binding.wrappedValue
      if let focused { next.isFocused = focused }
      if let composing { next.isComposing = composing }
      if next != binding.wrappedValue { binding.wrappedValue = next }
    }

    /// Marked text appeared or went away (`setMarkedText` / `unmarkText` / `insertText` overrides). The activity is the
    /// only thing reported WHILE composing; the draft is written once composition has resolved.
    func markedTextChanged(_ composing: Bool) {
      setActivity(composing: composing)
      if !composing { syncDraft() }
      textView?.needsDisplay = true
      invalidateSize()
    }

    // MARK: NSTextViewDelegate

    public func textDidBeginEditing(_ notification: Notification) {
      beginSession()
    }

    public func textDidChange(_ notification: Notification) {
      invalidateSize()
      textView?.needsDisplay = true
      syncDraft()
    }

    public func textDidEndEditing(_ notification: Notification) {
      endSession()
    }

    /// `.draft`: the binding follows the text on every change, except while marked text exists (I1).
    private func syncDraft() {
      guard let textView, !textView.hasMarkedText(), case .draft(let binding)? = parent?.content else { return }
      if binding.wrappedValue != textView.string { binding.wrappedValue = textView.string }
    }

    /// I3: Return and Escape are ours only after the input method has resolved: with marked text they belong to it.
    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard !textView.hasMarkedText(), let parent else { return false }
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
        switch parent.returnKey {
        case .commit:
          resign(textView)
          return true
        case .focusNext:
          parent.focusNext?()
          return true
        case .newline:
          return false
        }
      case #selector(NSResponder.cancelOperation(_:)):
        switch parent.escapeKey {
        case .endEditing:
          resign(textView)  // ends the session: commits and calls `onEndEditing`
          return true
        case .blurIfNotBlank:
          guard !textView.string.allSatisfy(\.isWhitespace) else { return false }
          resign(textView)
          return true
        case .passThrough:
          return false
        }
      default:
        return false
      }
    }

    private func resign(_ textView: NSTextView) {
      textView.window?.makeFirstResponder(nil)
      // A window-less text view (not hosted yet) has no first responder to resign; end the session by hand.
      if textView.window == nil { endSession() }
    }

    // MARK: Driving the NSTextView from SwiftUI

    /// Font, colour and exact line box from the role and the token (dynamic colour: follows the appearance).
    func applyStyle(role: TextRole, color: GnomeColor) {
      guard let textView else { return }
      let key = StyleKey(role: role, color: color)
      guard key != appliedStyle else { return }
      appliedStyle = key
      let attributes = Self.attributes(role: role, color: color)
      textView.defaultParagraphStyle = role.paragraphStyle
      textView.font = role.nsFont
      textView.textColor = color.nsColor
      textView.typingAttributes = attributes
      textView.placeholderAttributes = Self.attributes(role: role, color: .tertiary)
      if let storage = textView.textStorage, storage.length > 0, !textView.hasMarkedText() {
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
      }
      textView.needsDisplay = true
      invalidateSize()
    }

    static func attributes(role: TextRole, color: GnomeColor) -> [NSAttributedString.Key: Any] {
      [
        .font: role.nsFont, .foregroundColor: color.nsColor, .paragraphStyle: role.paragraphStyle,
        .baselineOffset: baselineShift(for: role),
      ]
    }

    /// AppKit adds the extra of an exact line box ABOVE the glyphs; SwiftUI's `Text` with the same exact line box
    /// keeps them at the top of the box. Raising the text by that extra makes the description read view (`Text`) and
    /// the editor (this view) show the same glyphs at the same place, so entering edit mode does not make text jump.
    static func baselineShift(for role: TextRole) -> CGFloat {
      max(0, role.lineHeightPoints - NSLayoutManager().defaultLineHeight(for: role.nsFont))
    }

    /// Replaces the text storage. Callers decide WHEN (never while focused or composing for `.committed`, I2).
    func replaceText(with value: String) {
      guard let textView, textView.string != value else { return }
      textView.string = value
      if let storage = textView.textStorage, storage.length > 0, let key = appliedStyle {
        storage.setAttributes(
          Self.attributes(role: key.role, color: key.color), range: NSRange(location: 0, length: storage.length))
      }
      textView.undoManager?.removeAllActions()
      textView.needsDisplay = true
      invalidateSize()
    }

    /// An external value (model change, cleared draft) from `updateNSView`.
    ///  - never while composing (I1/I2);
    ///  - `.committed`: never while this view is first responder (I2): it shows on the next blur;
    ///  - `.draft`: the binding is the only source (nobody edits a draft behind the user's back), so a cleared or
    ///    replaced draft is shown at once even while focused, with the caret at the end.
    func applyExternalValue() {
      guard let textView, let parent, !textView.hasMarkedText() else { return }
      let isFirstResponder = textView.window?.firstResponder === textView
      switch parent.content {
      case .committed(let value, _):
        guard !isFirstResponder else { return }
        replaceText(with: value)
      case .draft(let binding):
        let value = binding.wrappedValue
        guard value != textView.string else { return }
        replaceText(with: value)
        if isFirstResponder { textView.setSelectedRange(NSRange(location: (value as NSString).length, length: 0)) }
      }
    }

    func applyPendingFocus() {
      guard let request = pendingFocus, let textView, let window = textView.window else { return }
      pendingFocus = nil
      guard window.makeFirstResponder(textView) else { return }
      let length = (textView.string as NSString).length
      let caret = min(max(request.caret ?? length, 0), length)
      textView.setSelectedRange(NSRange(location: caret, length: 0))
    }

    private func invalidateSize() {
      scrollView?.invalidateIntrinsicContentSize()
    }
  }
}

/// The scroll view: tells SwiftUI to re-ask `sizeThatFits` when the text (and so the height) changes.
final class GrowingScrollView: NSScrollView {
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
  }
}

/// NSTextView subclass: placeholder drawing when empty, marked-text callbacks, `becomeFirstResponder` /
/// `resignFirstResponder` reporting (SwiftUI @FocusState does not see representable first responders).
final class GnomeTextView: NSTextView {
  var placeholder = ""
  var placeholderAttributes: [NSAttributedString.Key: Any] = [:]
  var onMarkedTextChange: ((Bool) -> Void)?
  var onFocusChange: ((Bool) -> Void)?
  var onMovedToWindow: (() -> Void)?
  private var reportedMarked = false

  // MARK: Focus (I5: window deactivation does not touch the first responder, so it does not reach these)

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { onFocusChange?(true) }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder()
    if accepted { onFocusChange?(false) }
    return accepted
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { onMovedToWindow?() }
  }

  // MARK: Composition

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    reportMarkedText()
  }

  override func unmarkText() {
    super.unmarkText()
    reportMarkedText()
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    super.insertText(string, replacementRange: replacementRange)
    reportMarkedText()
  }

  private func reportMarkedText() {
    let marked = hasMarkedText()
    guard marked != reportedMarked else { return }
    reportedMarked = marked
    onMarkedTextChange?(marked)
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }

  // MARK: Placeholder

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
    let origin = textContainerOrigin
    let rect = NSRect(x: origin.x, y: origin.y, width: max(bounds.width - origin.x * 2, 1), height: bounds.height)
    NSAttributedString(string: placeholder, attributes: placeholderAttributes)
      .draw(with: rect, options: [.usesLineFragmentOrigin])
  }

  // MARK: Measuring

  /// A second layout manager on the SAME text storage, with its own container: measuring at a probe width never
  /// touches the live layout (a width-tracking container cannot be resized behind AppKit's back).
  private lazy var measurer: TextMeasurer? = textStorage.map { TextMeasurer(storage: $0) }

  /// Height of the laid-out text at `width` (the caller floors it at one line: an empty view still has a caret line).
  func contentHeight(width: CGFloat) -> CGFloat { measurer?.height(width: width) ?? 0 }
}

/// Lays the shared text out at an arbitrary width.
private final class TextMeasurer {
  private let layoutManager = NSLayoutManager()
  private let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))

  init(storage: NSTextStorage) {
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
  }

  func height(width: CGFloat) -> CGFloat {
    container.size = NSSize(width: max(width, 1), height: CGFloat.greatestFiniteMagnitude)
    _ = layoutManager.glyphRange(for: container)  // forces layout of the whole container
    let used = layoutManager.usedRect(for: container)
    let extra = layoutManager.extraLineFragmentRect  // the empty last line after a trailing newline
    return ceil(max(used.maxY, extra.maxY))
  }
}
