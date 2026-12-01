// Sidebar (Linear: workspace, Issues). System Liquid Glass; the Issues row comes from `index.sidebarIssues` (a SidebarRow
// value). Labels are not listed here: the toolbar's Filter menu does that job.

import GnomeDesign
import GnomeModel
import SwiftUI

struct Sidebar: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    List(selection: selection) {
      Label {
        Text(verbatim: L10n.appName).fontWeight(.semibold)
      } icon: {
        GnomeGlyph.workspaceMark.image(size: Metric.glyphWorkspaceMark)
      }
      .selectionDisabled()
      let issues = gnome.index.sidebarIssues(in: gnome.language)
      Label {
        Text(verbatim: issues.title)
      } icon: {
        GnomeGlyph.navIssues.image(size: Metric.glyphNavIssues)
      }
      .badge(issues.count)
      .tag(issues.item)
      // List selection does not fire when the selected row is clicked again; the reference's "Issues" also clears the
      // search text, so the row reports every click. [spike: gesture vs List selection]
      .simultaneousGesture(TapGesture().onEnded { gnome.selectSidebar(.issues) })
    }
    .listStyle(.sidebar)
    // Kept for IA parity with the reference footer; Cmd , is the primary path (docs/adr/0002-ui-map.md row 7).
    .safeAreaInset(edge: .bottom) {
      VStack(alignment: .leading, spacing: 0) {
        // ADR 0003: only while a newer release is on offer. A click shows the release notes and the install button.
        if let offer = gnome.updateFacts.offer {
          Button {
            gnome.presentUpdatePrompt()
          } label: {
            Label(l10n.updateAvailable(offer.version), systemImage: "arrow.down.circle")
              .foregroundStyle(GnomeColor.accent.color)
          }
          .buttonStyle(.borderless)
          .padding(Metric.sidebarFooterInsets)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityHint(Text(verbatim: l10n.updateReleaseNotes))
        }
        SettingsLink { Label(l10n.settings, systemImage: "gearshape") }
          .buttonStyle(.borderless)
          .padding(Metric.sidebarFooterInsets)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var selection: Binding<SidebarItem?> {
    Binding(get: { .issues }, set: { if let item = $0 { gnome.selectSidebar(item) } })
  }
}
