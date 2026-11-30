// Settings > コンテキスト: the owner's context in three steps (copy the discovery prompt, paste the answer, copy the
// planning prompt) around the list of saved entries. Every verb goes through `gnome.context`; the view keeps only its
// drafts, and clears one when the intent's completion says the write happened (rules A2, A9).

import GnomeDesign
import GnomeModel
import SwiftUI

struct ContextPane: View {
  @Environment(Gnome.self) private var gnome
  @State private var pasted = ""
  @State private var newKey = ""
  @State private var newValue = ""

  var body: some View {
    let l10n = gnome.l10n
    let model = gnome.context
    let facts = model.facts
    Form {
      if case .corrupt(let path) = facts.load {
        Section {
          Text(verbatim: l10n.contextCorrupt(path)).textRole(.body).foregroundStyle(GnomeColor.warn.color)
            .textSelection(.enabled)
        }
      }
      Section(l10n.contextStep1) {
        Text(verbatim: l10n.contextStep1Hint).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
        CopyBox(text: model.discoveryPrompt, l10n: l10n, scrollHeight: Metric.contextPromptHeight)
      }
      Section(l10n.contextStep2) {
        GrowingTextView(
          .draft($pasted), placeholder: l10n.contextPastePlaceholder, returnKey: .newline, escapeKey: .blurIfNotBlank,
          minHeight: Metric.contextPasteHeight.min, maxHeight: Metric.contextPasteHeight.max, textColor: .muted,
          spellcheck: false
        )
        .textRole(.prose)
        HStack(spacing: 8) {
          if let result = facts.lastImport {
            Text(verbatim: result.message).textRole(.meta)
              .foregroundStyle((result.isError ? GnomeColor.danger : GnomeColor.muted).color)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 0)
          Button(l10n.contextImport) {
            let sent = pasted
            // Text typed while the write ran stays: clear the draft only if it is still what was sent.
            model.importPasted(sent) { ok in if ok && pasted == sent { pasted = "" } }
          }
          .disabled(pasted.allSatisfy(\.isWhitespace) || !facts.isWritable)
        }
      }
      Section(l10n.contextEntries) {
        if let message = loadMessage(facts.load, l10n) {
          Text(verbatim: message).textRole(.body).foregroundStyle(GnomeColor.secondary.color)
        }
        ForEach(facts.rows) { row in
          ContextRowView(row: row, l10n: l10n)
        }
        VStack(alignment: .leading, spacing: 8) {
          TextField(l10n.contextKeyPlaceholder, text: $newKey, prompt: Text(verbatim: l10n.contextKeyPlaceholder))
            .labelsHidden().textFieldStyle(.roundedBorder)
          GrowingTextView(
            .draft($newValue), placeholder: l10n.contextValuePlaceholder, returnKey: .newline,
            minHeight: nil, maxHeight: Metric.contextValueMaxHeight, textColor: .muted
          )
          .textRole(.prose)
          HStack {
            Spacer(minLength: 0)
            Button(l10n.contextAdd) {
              let sentKey = newKey
              let sentValue = newValue
              model.set(key: sentKey, value: sentValue) { ok in
                guard ok else { return }
                if newKey == sentKey { newKey = "" }
                if newValue == sentValue { newValue = "" }
              }
            }
            .disabled(newKey.allSatisfy(\.isWhitespace) || newValue.allSatisfy(\.isWhitespace) || !facts.isWritable)
          }
        }
      }
      Section(l10n.contextStep3) {
        Text(verbatim: l10n.contextStep3Hint).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
        CopyBox(text: model.planningPrompt, l10n: l10n, scrollHeight: Metric.contextPromptHeight)
      }
    }
    .formStyle(.grouped)
  }

  private func loadMessage(_ load: ContextFacts.Load, _ l10n: L10n) -> String? {
    switch load {
    case .empty: l10n.contextEmpty
    case .failed(let message): l10n.contextLoadFailed(message)
    case .loading, .loaded, .corrupt: nil
    }
  }
}

/// One saved entry: key, who wrote it and when, 削除, and the value edited in place (committed on blur).
private struct ContextRowView: View {
  @Environment(Gnome.self) private var gnome
  let row: ContextFacts.Row
  let l10n: L10n

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(verbatim: row.key).textRole(.mono).foregroundStyle(GnomeColor.text.color).textSelection(.enabled)
        Spacer(minLength: 0)
        Text(verbatim: row.authorLabel + " · " + row.updatedLabel).textRole(.meta)
          .foregroundStyle(GnomeColor.secondary.color)
        Button(l10n.contextRemove(row.key), systemImage: "xmark") { gnome.context.remove(key: row.key) }
          .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.contextRemove(row.key))
      }
      GrowingTextView(
        .committed(value: row.value) { gnome.context.set(key: row.key, value: $0) }, placeholder: "",
        returnKey: .newline, maxHeight: Metric.contextValueMaxHeight, textColor: .muted
      )
      .textRole(.prose)
    }
    .accessibilityElement(children: .contain)
  }
}
