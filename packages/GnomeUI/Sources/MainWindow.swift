// The main window: Linear IA (sidebar | board, issue detail as a trailing inspector) in native containers.
//
// Hard parts owned here (ADR 0002 "Hard parts"):
//   - The inspector is a real column (`.inspector`), bound to a DERIVED Bool: presented iff the selected id resolves in
//     the board. Closing it (x, Esc, drag-resize to zero, blank-board click) is one command (`.closeInspector`).
//   - Window metrics are DERIVED (Metric.windowMinimum = sidebar min + board min + inspector min, 928 x 560) and the
//     inspector's ideal width (520) is applied explicitly, otherwise it opens at its minimum (graft 3).
//   - Search + toolbar live on the DETAIL column (Board.swift), not the split view, so under Liquid Glass they stay above
//     the board and are never covered by (or moved over) the inspector.
//   - Keyboard: menu shortcuts in `.commands` (derived from AppCommand); bare `c` / `/` and not-editing Esc in
//     KeyboardRouter; text-editing keys inside GrowingTextView. Three owners, no overlap.

import GnomeDesign
import GnomeModel
import SwiftUI

struct MainWindow: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.appearsActive) private var appearsActive
  @Environment(\.openWindow) private var openWindow
  @State private var columns: NavigationSplitViewVisibility = .all

  var body: some View {
    // Read in `body`, so Observation tracks them: a presentation binding's getter is evaluated later by the
    // presenting modifier, which would not re-run this body when the sheet or the request changes. Nothing read here
    // changes when the selection moves from one issue to another: `InspectorGate` reads that.
    let sheet = gnome.sheet
    let deleting = gnome.deleteRequest != nil
    let l10n = gnome.l10n
    NavigationSplitView(columnVisibility: $columns) {
      Sidebar()
        .navigationSplitViewColumnWidth(
          min: Metric.sidebarWidth.min, ideal: Metric.sidebarWidth.ideal, max: Metric.sidebarWidth.max)
    } detail: {
      BoardScreen().modifier(InspectorGate())
    }
    .sheet(item: sheetBinding(sheet)) { SheetHost(sheet: $0) }
    .confirmationDialog(
      l10n.deleteConfirm, isPresented: deleteConfirmationPresented(deleting), titleVisibility: .visible
    ) {
      Button(l10n.deleteConfirmAction, role: .destructive) { gnome.confirmDelete() }
      Button(l10n.cancel, role: .cancel) { gnome.cancelDelete() }
    }
    // Sheet-scoped errors show inside the sheet (each sheet hosts its own ToastHost: the window's is dimmed behind
    // it). One `attention.toast`, two hosts, derived visibility.
    .overlay(alignment: .bottom) { if sheet == nil { ToastHost() } }
    .background(
      KeyboardRouter { key in
        guard let command = AppCommand.command(for: key), gnome.isEnabled(command) else { return false }
        gnome.perform(command)
        return true
      }
    )
    .focusedSceneValue(\.boardWindow, true)
    // The Dock-reopen path of the app shell needs `openWindow(id:)` after the window was closed (Cmd W).
    .onAppear { GnomeScenes.reopenMain = { openWindow(id: WindowID.main) } }
    .onChange(of: appearsActive, initial: true) { _, active in gnome.windowActivityChanged(active) }
    .onDisappear { gnome.windowActivityChanged(false) }  // closing the window: badge mode while the app keeps running
    .frame(minWidth: Metric.windowMinimum.width, minHeight: Metric.windowMinimum.height)
    .tint(GnomeColor.accent.color)
    .environment(\.locale, gnome.locale)
  }

  private func sheetBinding(_ current: Sheet?) -> Binding<Sheet?> {
    Binding(get: { current }, set: { if $0 == nil { gnome.dismissSheet() } })
  }

  private func deleteConfirmationPresented(_ isOpen: Bool) -> Binding<Bool> {
    Binding(get: { isOpen }, set: { if !$0 { gnome.cancelDelete() } })
  }
}

/// Reads whether an issue is open and hands only that Bool to `InspectorColumn`. Switching from one issue to another
/// re-runs this tiny body and nothing else: `InspectorColumn` is skipped because its one input is equal, so the split
/// view, the sheet, the dialog and the toolbar are not re-evaluated on a switch.
private struct InspectorGate: ViewModifier {
  @Environment(Gnome.self) private var gnome

  func body(content: Content) -> some View {
    content.modifier(InspectorColumn(isOpen: gnome.isInspectorOpen))
  }
}

/// The inspector as a real column, bound to a DERIVED Bool: never stored. `set(false)` is the only write (x / Esc / the
/// inspector collapsing).
private struct InspectorColumn: ViewModifier {
  @Environment(Gnome.self) private var gnome
  let isOpen: Bool

  func body(content: Content) -> some View {
    content.inspector(isPresented: Binding(get: { isOpen }, set: { if !$0 { gnome.perform(.closeInspector) } })) {
      InspectorHost()
        .inspectorColumnWidth(
          min: Metric.inspectorWidth.min, ideal: Metric.inspectorWidth.ideal, max: Metric.inspectorWidth.max)
    }
  }
}

/// Single-instance toast (glass capsule), announced to VoiceOver by the model.
struct ToastHost: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if let toast = gnome.attention.toast {
        ToastCapsule(text: toast.text)
          .id(toast.id)
          .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      }
    }
    .gnomeAnimation(Motion.toastIn, value: gnome.attention.toast)
    .padding(.bottom, Metric.toastBottomInset)
    .allowsHitTesting(false)
  }
}
