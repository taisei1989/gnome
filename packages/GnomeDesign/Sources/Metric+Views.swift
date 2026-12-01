// Metrics the GnomeUI views need and `Tokens.swift` does not name (docs/spec/02 sections A.3, A.4, A.12). Added by the
// GnomeUI work as a separate file so the design package's own files stay untouched; a value that proves to be a design
// decision moves into `Metric` proper when design review adopts it. Every number cites the reference rule it comes
// from, so a view never states a size (rule A5).

public import SwiftUI

nonisolated extension Metric {
  // MARK: Glyph boxes (A.12: the SVGs are drawn in these boxes)

  /// `.si` status icon: 14 x 14 (column header, sub-issue row, status menu).
  public static let glyphStatus: CGFloat = 14
  /// `.ws` workspace mark: 18 wide (A.7: icon x 16-34).
  public static let glyphWorkspaceMark: CGFloat = 18
  /// `.nav-item` Issues glyph: 16.
  public static let glyphNavIssues: CGFloat = 16
  /// NEW (Gnome only): a priority glyph, drawn in the same 14 pt box as a status glyph.
  public static let glyphPriority: CGFloat = 14
  /// `.card-meta` svg is forced to 12 x 12 (A.5).
  public static let glyphCardMeta: CGFloat = 12
  /// The card's agent sparkle: 14 (A.5).
  public static let glyphAgent: CGFloat = 14
  /// `.pi` provider logo: 16 (A.5).
  public static let logoProvider: CGFloat = 16
  /// `.fav` favicon on a board chip: 14; `.fav.lg` in a panel link row: 16 (A.5).
  public static let faviconChip: CGFloat = 14
  public static let faviconRow: CGFloat = 16

  // MARK: Rows and dots

  /// `.tl-icon` cell: 16 x 20 (A.5).
  public static let timelineIconCell = CGSize(width: 16, height: 20)
  /// `.tl-dot` (created row): 6 (A.3).
  public static let timelineDot: CGFloat = 6
  /// `.dot` tone dot of an integration status: 8 (A.5).
  public static let statusDot: CGFloat = 8
  /// The icon column of a property row (tag, link, calendar glyph): 16.
  public static let propertyIconColumn: CGFloat = 16
  /// The inspector header bar: leading 24 (the body gutter), trailing 12 (the close button's own 28 pt plate).
  public static let inspectorHeaderInsets = EdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 12)
  /// The inspector footer bar: padding 10 / 24 (A.4).
  public static let inspectorFooterInsets = EdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24)
  /// `.tl-card`, `.desc-view` text padding inside a card: 10 / 12 (A.5).
  public static let timelineCardPadding = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
  /// `.composer` padding: 6 / 6 / 6 / 12 (A.5).
  public static let composerPadding = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 6)
  /// Sheet footer and header insets (modal padding; the sheet itself is system-drawn).
  public static let sheetHeaderInsets = EdgeInsets(top: 16, leading: 20, bottom: 8, trailing: 20)
  public static let sheetFooterInsets = EdgeInsets(top: 12, leading: 20, bottom: 14, trailing: 16)
  public static let sheetBodyInsets = EdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20)
  public static let sheetFieldInsets = EdgeInsets(top: 16, leading: 20, bottom: 0, trailing: 20)
  /// Run sheet height: holds the form, options and error box from the initial `.loading` presentation so `.sheet`
  /// never locks at the small spinner height when the catalog arrives.
  public static let runSheetIdealHeight: CGFloat = 540
  /// New-issue sheet height and field max heights so long text scrolls inside the editor instead of clipping.
  public static let newIssueSheetIdealHeight: CGFloat = 240
  public static let newIssueTitleMaxHeight: CGFloat = 88
  public static let newIssueDescriptionMaxHeight: CGFloat = 240

  // MARK: App updates (NEW, ADR 0003: no reference rule; the release-notes sheet and the Settings notes box)

  /// The release-notes sheet: a confirmation, narrower than the 640 pt new-issue form.
  public static let updateSheetWidth: CGFloat = 480
  /// The scrollable release notes (sheet and Settings): about ten lines of body text.
  public static let updateNotesHeight: CGFloat = 180

  // MARK: Settings

  /// `.tile` image: 40 x 40 (A.5).
  public static let appIconTile: CGFloat = 40
  /// `.cmd-box .btn` min width: 104 (A.3); the system bordered button adds 12 pt of padding on each side, so the label
  /// itself is 80.
  public static let copyButtonMinWidth: CGFloat = 104
  public static let copyButtonLabelMinWidth: CGFloat = copyButtonMinWidth - 24
  /// NEW (Gnome only, no reference rule), Settings > コンテキスト: the scrolling copy box that holds a prompt (about nine
  /// lines of monospaced text), the paste box and a saved value.
  public static let contextPromptHeight: CGFloat = 150
  public static let contextPasteHeight: (min: CGFloat, max: CGFloat) = (96, 220)
  public static let contextValueMaxHeight: CGFloat = 160

  // MARK: 定期実行 (NEW, Gnome only, no reference rule: Settings > 定期実行, one column at `settingsWidth`)

  /// This tab's minimum height: the window resizes per tab. Room for the selector, the header, the segmented control and
  /// about a screen of runs, or the file list above a prompt's text.
  public static let settingsAutomationsMinHeight: CGFloat = 640
  /// The prompt or log text box under the file list: about sixteen lines of monospaced text.
  public static let automationsTextHeight: CGFloat = 260
  /// The time column of a run row (`10:31`, tabular digits).
  public static let automationsTimeColumn: CGFloat = 44
  /// A scheduler's own status dot is `statusDot`; this is the run-row highlight's ring width.
  public static let automationsHighlightRing: CGFloat = 1.5

  /// Sidebar footer (設定): 16 / 8 (A.4, `.side-foot`).
  public static let sidebarFooterInsets = EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
}
