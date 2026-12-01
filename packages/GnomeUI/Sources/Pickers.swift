// The status and priority palette (docs/adr/0002-ui-map.md row 28a), Linear's command palette: a search field over rows of
// glyph, name, checkmark on the current value and a trailing digit. It is a native `.sheet` bound to the model
// (`Gnome.picker`, rule U3): opened by `AppCommand.changeStatus` / `.changePriority` (bare `s` / `p`, the Issue menu, the
// context menu), closed by a pick, Escape (the sheet's own cancel) or a click outside. Every row is a `Gnome.pick`, which
// calls the same `setStatus` / `setPriority` as every other surface (rule A7).
//
// WHY `.onKeyPress` LIVES HERE (the A8 exception, besides the inspector's description view): the palette's keys are
// ARROWS, a digit that picks and Return, which only make sense while the search field is focused inside this sheet, and
// `KeyboardRouter` is the wrong owner for them twice over: it ignores a window with an attached sheet (rule K1, so `s`
// cannot reopen the palette over itself), and it never acts while a text view is first responder (K2), which the search
// field is. The handlers sit on that one field, so they cannot fire anywhere else.
//
// The pointer moves the highlight (the palette has ONE highlight, never a hover look beside it), Return picks the
// highlighted row (`onSubmit`, so it waits for an IME to finish composing), a digit picks its row whatever the search says.
//
// MARK: Usage
//
//   NavigationSplitView { ... }.modifier(PaletteSheet())      // MainWindow
//   PaletteView()                                              // the sheet's content (snapshot tests host it directly)

import GnomeDesign
import GnomeModel
import SwiftUI

/// Presents the palette as a sheet while `gnome.picker` is set. The open state is read in `body` (a presentation binding's
/// getter runs later, which would not re-run this body when the palette opens).
struct PaletteSheet: ViewModifier {
  @Environment(Gnome.self) private var gnome

  func body(content: Content) -> some View {
    let isOpen = gnome.picker != nil
    content.sheet(isPresented: Binding(get: { isOpen }, set: { if !$0 { gnome.dismissPicker() } })) {
      PaletteView()
    }
  }
}

struct PaletteView: View {
  @Environment(Gnome.self) private var gnome
  @FocusState private var searchFocused: Bool

  var body: some View {
    if let facts = gnome.pickerFacts {
      VStack(spacing: 0) {
        searchField(facts)
        Divider()
        VStack(spacing: 0) {
          if facts.rows.isEmpty {
            Text(verbatim: facts.emptyText).textRole(.body).foregroundStyle(GnomeColor.tertiary.color)
              .frame(maxWidth: .infinity, minHeight: Metric.paletteRowHeight)
          } else {
            let highlighted = facts.rows.firstIndex(where: \.isHighlighted) ?? 0
            ForEach(Array(facts.rows.enumerated()), id: \.element.id) { position, row in
              PaletteRow(row: row) {
                // The pointer moves the highlight by the distance between the rows, through the keyboard's own intent.
                if !row.isHighlighted { gnome.movePickerHighlight(by: position - highlighted) }
              }
            }
          }
        }
        .padding(Metric.palettePadding)
      }
      .frame(width: Metric.paletteWidth)
      .presentationSizing(.fitted)
      .onAppear { searchFocused = true }
    } else {
      // The model closed it: the sheet is on its way out.
      Color.clear.frame(width: Metric.paletteWidth, height: Metric.paletteSearchHeight)
    }
  }

  private func searchField(_ facts: PickerFacts) -> some View {
    TextField(facts.placeholder, text: Binding(get: { facts.search }, set: { gnome.setPickerSearch($0) }))
      .textFieldStyle(.plain).textRole(.body)
      .focused($searchFocused)
      .padding(.horizontal, 12)
      .frame(height: Metric.paletteSearchHeight)
      .onSubmit { gnome.pickHighlighted() }
      .onKeyPress(.upArrow) {
        gnome.movePickerHighlight(by: -1)
        return .handled
      }
      .onKeyPress(.downArrow) {
        gnome.movePickerHighlight(by: 1)
        return .handled
      }
      // A digit is a pick, not text: the row that shows it (statuses 1-7, priorities 0-4). A digit no row has falls
      // through to the field.
      .onKeyPress(characters: .decimalDigits, phases: .down) { press in
        guard press.modifiers.subtracting(.shift).isEmpty, let digit = press.characters.first?.wholeNumberValue,
          gnome.pickByDigit(digit)
        else { return .ignored }
        return .handled
      }
  }
}

/// One row: glyph, name, a checkmark on the current value, the digit.
struct PaletteRow: View {
  @Environment(Gnome.self) private var gnome
  let row: PickerRow
  /// The pointer entered the row.
  let hovered: () -> Void

  var body: some View {
    Button {
      gnome.pick(row.value)
    } label: {
      HStack(spacing: 8) {
        glyph.accessibilityHidden(true)
        Text(verbatim: row.label).textRole(.body).foregroundStyle(GnomeColor.text.color).lineLimit(1)
        Spacer(minLength: 0)
        if row.isCurrent {
          SymbolGlyph("checkmark", size: Metric.iconGlyph).foregroundStyle(GnomeColor.text.color)
        }
        Text(verbatim: String(row.digit)).textRole(.mono).foregroundStyle(GnomeColor.tertiary.color)
          .frame(width: Metric.paletteDigitWidth, alignment: .trailing)
      }
    }
    .buttonStyle(.paletteRow(highlighted: row.isHighlighted))
    .onHover { if $0 { hovered() } }
    .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
  }

  @ViewBuilder private var glyph: some View {
    switch row.value {
    case .status(let status): status.glyphView
    case .priority(let priority): PriorityID.glyph(of: priority).image(size: Metric.glyphPriority)
    }
  }
}
