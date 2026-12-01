// The main window: Linear IA (sidebar | board, issue detail as a trailing inspector) in native containers.
//
// Hard parts owned here (ADR 0002 "Hard parts"):
//   - The detail column contains the board and, while the selected issue exists, its resizable inspector.
//   - The window minimum and the inspector's width range come from Metric. BoardScreen owns the toolbar and search.
//   - Keyboard: menu shortcuts in `.commands` (derived from AppCommand); bare `c` / `/` / `s` / `p` and not-editing Esc
//     in KeyboardRouter; text-editing keys inside GrowingTextView; the palette's arrows, digits and Return inside its
//     own sheet (Pickers.swift). No overlap.

import GnomeDesign
import GnomeModel
import SwiftUI

struct MainWindow: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.appearsActive) private var appearsActive
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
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
    // The status / priority palette: a sheet bound to `gnome.picker` (Pickers.swift).
    .modifier(PaletteSheet())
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
    // 定期実行 (View menu, a card's timeline row): the model bumps the request, the window opens Settings.
    .onChange(of: gnome.settingsRequest) { openSettings() }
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

/// Size the panes inside the space already assigned to the detail column. Presenting a system
/// `.inspector` here can invalidate window constraints repeatedly while it opens at narrow widths.
private struct InspectorColumn: ViewModifier {
  let isOpen: Bool

  func body(content: Content) -> some View {
    GeometryReader { space in
      let available = max(Metric.inspectorWidth.min, space.size.width - Metric.boardMinWidth)
      HSplitView {
        content.frame(minWidth: Metric.columnMinWidth, maxWidth: .infinity)
        if isOpen {
          InspectorHost()
            .frame(
              minWidth: Metric.inspectorWidth.min, idealWidth: min(Metric.inspectorWidth.ideal, available),
              maxWidth: min(Metric.inspectorWidth.max, available))
        }
      }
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
