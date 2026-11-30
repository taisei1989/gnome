// Fixture helpers: the fixture model (`Gnome.preview`, GnomeModel/Fixtures.swift) and the views' standard wrapper.

import Foundation
import GnomeDesign
import GnomeModel
import SwiftUI

@testable import GnomeUI

@MainActor
enum Fixture {
  /// The seed board at 2026-11-30 09:00, optionally with an issue open.
  static func gnome(open id: String? = nil, board: PreviewBoard? = nil, language: AppLanguage = .ja) -> Gnome {
    let suite = "gnome-ui-tests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let prefs = Preferences(defaults: defaults, preferredLanguages: { [language == .ja ? "ja-JP" : "en-US"] })
    let gnome = Gnome.preview(board ?? .seed(language: language), preferences: prefs)
    if let id { gnome.open(IssueID(text: id)) }
    return gnome
  }

  static func issue(_ number: Int) -> IssueID { IssueID(text: "TB-\(number)") }

  static func facts(_ number: Int, in gnome: Gnome) -> InspectorFacts {
    gnome.open(issue(number))
    guard let facts = gnome.inspector else { preconditionFailure("TB-\(number) has no inspector") }
    return facts
  }

  static func card(_ number: Int, in gnome: Gnome) -> CardFacts {
    guard let card = gnome.index.card(issue(number)) else { preconditionFailure("TB-\(number) is not on the board") }
    return card
  }
}

/// A content component on the board background with a 16 pt gutter: how a snapshot frames a component.
struct OnBoard<Content: View>: View {
  let gnome: Gnome
  let content: Content
  var padding: CGFloat = 16

  init(_ gnome: Gnome, padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
    self.gnome = gnome
    self.padding = padding
    self.content = content()
  }

  var body: some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(GnomeColor.bg.color)
      .tint(GnomeColor.accent.color)
      .environment(gnome)
  }
}
