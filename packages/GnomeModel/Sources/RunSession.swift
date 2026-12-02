// "エージェントに任せる" sheet. The reference enforced its phase graph at runtime (`runTo` throws "run dialog cannot go
// from X to Y"); here the graph is the type: a form exists iff a catalog does, and only `.ready` (or `.failed` WITH a
// form: a validation or start failure leaves the form editable) can start.
//
//   loading --catalog--> ready --start--> starting --success--> (sheet closes)
//      |                   ^  |               |
//      +--catalog failed-->failed(msg, nil)   +--start failed--> failed(msg, form) --edit/start again--> ready/starting
//             reload: failed(msg, nil) --> loading
//
// Lifetime: the session is owned by `Gnome.sheet`, NOT by the sheet view, and `start()` runs on a model-owned task.
// Closing the sheet while `.starting` lets the bridge call finish; the outcome is then reported by toast (reference
// rule). No `.task {}` in the view, so SwiftUI cannot cancel it.
//
// MARK: Usage
//
//   // sheet body
//   switch session.phase {
//   case .loading: ProgressView { Text(verbatim: L10n.connectingT3) }
//   case .ready(let form), .starting(let form): RunFormView(form: form, session: session)
//   case .failed(let message, let form): ...
//   }
//   Picker(L10n.provider, selection: Binding(get: { form.providerID }, set: { session.chooseProvider($0) })) { ... }
//   Button(L10n.run) { session.start() }.keyboardShortcut(composing ? nil : KeyboardShortcut(.return, modifiers: .command))

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
public import Observation
internal import TaskboardCore
internal import TaskboardStore

@MainActor @Observable
public final class RunSession {
  public enum Phase: Equatable {
    /// "T3 Code に接続しています…"
    case loading
    case ready(RunForm)
    /// Form disabled, button "開始中…".
    case starting(RunForm)
    /// A nil form: error box + 再読み込み.
    case failed(message: String, form: RunForm?)
  }

  public let taskID: IssueID
  /// Header "TB-12".
  public let taskIDText: String
  /// Derived from `storedPhase`, `catalog`/`selection` and `preferences.resolvedLanguage` so switching languages
  /// while the sheet is open updates validation errors and option labels immediately.
  public var phase: Phase {
    if let previewPhase { return previewPhase }
    let language = preferences.resolvedLanguage
    let l10n = L10n(language)
    let currentForm = catalog.flatMap { cat in
      selection.flatMap {
        RunSession.form(catalog: cat, selection: $0, language: language, requiredSkills: { skills(for: $0) })
      }
    }
    switch storedPhase {
    case .loading:
      return .loading
    case .ready:
      return currentForm.map(Phase.ready) ?? .loading
    case .starting:
      return currentForm.map(Phase.starting) ?? .loading
    case .failed(let failure, let hasForm):
      let message =
        switch failure {
        case .noRunTarget: l10n.noRunTarget
        case .instructionRequired: l10n.instructionRequired
        case .bridge(let error): l10n.bridgeError(error)
        }
      return .failed(message: message, form: hasForm ? currentForm : nil)
    }
  }
  /// Pre-filled with `ticketPrompt(task)`. The draft is owned here (not by the view) because `start()` reads it after
  /// the view may be gone.
  public var message: String

  private enum StoredFailure: Equatable {
    case noRunTarget
    case instructionRequired
    case bridge(BridgeError)
  }

  private enum StoredPhase: Equatable {
    case loading
    case ready
    case starting
    case failed(StoredFailure, hasForm: Bool)
  }

  private var storedPhase: StoredPhase = .loading
  private var previewPhase: Phase?
  /// Weak: the session is owned by `Gnome.sheet`, and a model-owned task may outlive the model (tests tear one down).
  @ObservationIgnored private weak var owner: Gnome?
  private let preferences: Preferences
  /// The catalog the form is built from, and the selection that is always valid for it (`reconcileRun`'s output, so
  /// its `optionOrder` is filled). Both nil exactly when there is no form.
  private var catalog: T3Catalog?
  private var selection: RunSelection?

  init(task: BoardTask, owner: Gnome) {
    taskID = IssueID(task.id)
    taskIDText = task.id.raw.string
    message = ticketPrompt(task).string
    self.owner = owner
    preferences = owner.preferences
    // The cached catalog shows the form at once; a refresh always follows (`refreshCatalog`).
    if let cached = owner.catalog { applyCatalog(cached) }
  }

  /// A fixture session in a given phase (Fixtures.swift, snapshot tests): no core task, no bridge. Its verbs are the
  /// real ones and are not meant to be called on it.
  init(previewTaskID text: String, message: String, phase: Phase, owner: Gnome) {
    taskID = IssueID(text: text)
    taskIDText = text
    self.message = message
    previewPhase = phase
    self.owner = owner
    preferences = owner.preferences
  }

  // MARK: Catalog

  /// Always refreshes in the background; a failure is shown only while still `.loading` (a stale cache stays).
  func refreshCatalog() {
    guard let owner else { return }
    owner.spawn { [self] in
      do throws(BridgeError) {
        let fresh = try await owner.requiredServices.bridge.catalog()
        owner.noteCatalog(fresh)  // the Activity feed's run labels and Settings > エージェント follow the cache
        guard owner.isPresenting(self), !isStarting else { return }
        applyCatalog(fresh)
      } catch {
        if owner.isPresenting(self), storedPhase == .loading {
          storedPhase = .failed(.bridge(error), hasForm: false)
        }
      }
    }
  }

  /// `.failed` with no form to `.loading`, then refresh.
  public func reload() {
    guard case .failed(_, false) = storedPhase else { return }
    storedPhase = .loading
    refreshCatalog()
  }

  private var l10n: L10n { L10n(preferences.resolvedLanguage) }

  /// `applyCatalog`: the current selection, else the preferred run, else the saved one goes through `reconcileRun`. Nothing usable: no run target.
  /// Otherwise the form is replaced in place (a phase that is already showing one keeps its phase and its message).
  private func applyCatalog(_ fresh: T3Catalog) {
    // Only a fresh dialog (no selection yet) starts on the preferred run; the saved selection still supplies the project.
    let saved = preferences.savedRunSelection
    let wanted = selection ?? preferredRun(fresh, project: saved?.projectId) ?? saved
    guard let next = reconcileRun(fresh, wanted: wanted),
      RunSession.form(catalog: fresh, selection: next, language: preferences.resolvedLanguage) != nil
    else {
      catalog = nil
      selection = nil
      storedPhase = .failed(.noRunTarget, hasForm: false)
      return
    }
    catalog = fresh
    selection = next
    switch storedPhase {
    case .loading, .ready, .failed(_, false): storedPhase = .ready
    case .failed(let failure, true): storedPhase = .failed(failure, hasForm: true)
    case .starting: break  // never reached: a catalog is not applied while starting
    }
  }

  // MARK: Choices

  /// Every change goes back through `reconcileRun` (a provider change resets the model, keeps valid options).
  public func chooseProject(_ id: String) { change { $0.projectId = id } }

  public func chooseProvider(_ id: String) { change { $0.providerId = id } }

  public func chooseModel(_ id: String) { change { $0.modelId = id } }

  /// A boolean control sends `.bool`; a menu sends its choice's id, which is mapped back to the typed value of the
  /// option (`option.values.find(v => String(v) === el.value)`).
  public func setOption(_ id: String, to value: RunOptionChoiceValue) {
    guard let option = currentModel?.options.first(where: { $0.id.string == id }) else { return }
    let typed: RunOptionChoice?
    switch value {
    case .bool(let flag): typed = .bool(flag)
    case .string(let text):
      typed =
        option.values.compactMap { candidate -> RunOptionChoice? in
          switch candidate {
          case .string(let known): known.string == text ? .string(text) : nil
          case .bool(let flag): String(flag) == text ? .bool(flag) : nil
          }
        }.first
    }
    guard let typed else { return }
    change { $0.options[id] = typed }
  }

  private func change(_ edit: (inout RunSelection) -> Void) {
    guard !isStarting, let catalog, var wanted = selection else { return }
    edit(&wanted)
    guard let next = reconcileRun(catalog, wanted: wanted),
      RunSession.form(catalog: catalog, selection: next, language: preferences.resolvedLanguage) != nil
    else { return }
    selection = next
    switch storedPhase {
    case .failed(let failure, true): storedPhase = .failed(failure, hasForm: true)
    default: storedPhase = .ready
    }
  }

  private var currentModel: T3Catalog.Model? {
    guard let catalog, let selection else { return nil }
    return catalog.providers.first { $0.id.string == selection.providerId }?.models
      .first { $0.id.string == selection.modelId }
  }

  private var isStarting: Bool { storedPhase == .starting }

  /// The skills `project` requires (the owner's choice in Settings, else the built-in default). Read from `preferences` each
  /// time `phase` is built, so a change made in Settings while the sheet is open shows at once.
  private func skills(for project: T3Catalog.Project) -> [String] {
    preferences.requiredSkills(projectID: project.id.string, title: project.title.string, root: project.root.string)
  }

  /// What the form shows for the selected project and what `start()` appends to the message: one list, so the directive is
  /// exactly the skills the owner saw under the message.
  private var currentSkills: [String] {
    guard let project = catalog?.projects.first(where: { $0.id.string == selection?.projectId }) else { return [] }
    return skills(for: project)
  }

  // MARK: Start

  /// `.ready`, or `.failed` with a form (an earlier validation or start failure). An empty (trimmed) message:
  /// `.failed(instructionRequired, form)`. The message sent is the trimmed one plus the required-skills directive of the
  /// selected project (`messageWithRequiredSkills`; nothing is added when it requires none); the title is unchanged. Then on a
  /// model task: bridge.start, save the selection ("gnome-agent-run"),
  /// `.recordRun` (addRun + backlog/todo to in_progress, one write), close the sheet if it is still this session, toast
  /// `runStarted`. A record failure: close + toast `runNotRecorded`. A start failure: `.failed(msg, form)` if still
  /// open, else a toast.
  public func start() {
    switch storedPhase {
    case .ready, .failed(_, true): break
    case .loading, .starting, .failed(_, false): return
    }
    guard let selection else { return }
    guard let owner else { return }
    guard let task = owner.index.task(taskID) else {  // the task vanished meanwhile
      owner.dismissSheet(ifCurrent: ObjectIdentifier(self))
      return
    }
    let text = JSString(message).trim()
    guard !text.isEmpty else {
      storedPhase = .failed(.instructionRequired, hasForm: true)
      return
    }
    storedPhase = .starting
    let request = StartRequest(
      selection: selection, title: task.id.raw.string + " " + task.title.value.string,
      message: "[Gnome " + task.id.raw.string + "]\n" + messageWithRequiredSkills(text.string, skills: currentSkills))
    owner.spawn { [self] in await run(request) }
  }

  private func run(_ request: StartRequest) async {
    guard let owner else { return }
    let services = owner.requiredServices
    let sheetID = ObjectIdentifier(self)
    let started: StartedThread
    do throws(BridgeError) {
      started = try await services.bridge.start(request)
    } catch {
      if owner.isPresenting(self), storedPhase == .starting {
        storedPhase = .failed(.bridge(error), hasForm: true)
      } else {
        owner.attention.show(l10n.bridgeError(error))
      }
      return
    }
    preferences.saveRunSelection(request.selection)
    let record = started.runRecord(
      selection: request.selection, at: Timestamp(epochMilliseconds: Date().timeIntervalSince1970 * 1000))
    do throws(TaskboardError) {
      _ = try await services.store.apply(.recordRun(taskID.raw, record))
      owner.dismissSheet(ifCurrent: sheetID)
      owner.attention.show(l10n.runStarted)
    } catch {
      owner.dismissSheet(ifCurrent: sheetID)
      owner.attention.show(l10n.runNotRecorded(l10n.taskboardError(error)))
    }
  }

  // MARK: Form projection

  /// The display projection of (catalog, selection): project, provider, model and option controls. Nil only when the
  /// selection does not name a project, provider and model of the catalog (`reconcileRun` never produces that).
  /// `requiredSkills` resolves the skills the selected project requires (the session passes `Preferences.requiredSkills`).
  static func form(
    catalog: T3Catalog, selection: RunSelection, language: AppLanguage = .ja,
    requiredSkills: (T3Catalog.Project) -> [String] = { _ in [] }
  ) -> RunForm? {
    let l10n = L10n(language)
    guard let project = catalog.projects.first(where: { $0.id.string == selection.projectId }),
      let provider = catalog.providers.first(where: { $0.id.string == selection.providerId }),
      let model = provider.models.first(where: { $0.id.string == selection.modelId })
    else { return nil }
    return RunForm(
      projects: catalog.projects.map { RunForm.Choice(id: $0.id.string, label: $0.title.string) },
      providers: catalog.providers.map {
        RunForm.ProviderChoice(
          id: $0.id.string, name: $0.name.string, logoKey: T3CatalogNames.logoKey(id: $0.id, driver: $0.driver))
      },
      models: provider.models.map { RunForm.Choice(id: $0.id.string, label: $0.label.string) },
      options: model.options.compactMap { control(for: $0, chosen: selection.options[$0.id.string], l10n: l10n) },
      projectID: project.id.string, providerID: provider.id.string, modelID: model.id.string,
      projectRoot: project.root.string, skills: requiredSkills(project))
  }

  /// One control per option with MORE THAN ONE value (a single-value option is hidden but still sent: it is in
  /// `selection.options`); an all-boolean option is a Toggle, anything else a menu.
  private static func control(
    for option: T3Catalog.Option, chosen: RunOptionChoice?, l10n: L10n
  ) -> RunForm.OptionControl? {
    guard option.values.count > 1 else { return nil }
    let id = option.id.string
    let label = optionLabel(id, l10n: l10n)
    let current = chosen.map(RunSession.value) ?? option.default
    if option.values.allSatisfy({ if case .bool = $0 { true } else { false } }) {
      if case .bool(let on) = current { return .toggle(id: id, label: label, isOn: on) }
      return .toggle(id: id, label: label, isOn: false)
    }
    return .menu(
      id: id, label: label,
      values: option.values.map { RunForm.Choice(id: valueText($0), label: valueLabel($0, l10n: l10n)) },
      selected: valueText(current))
  }

  private static func value(_ choice: RunOptionChoice) -> RunOptionValue {
    switch choice {
    case .string(let text): .string(JSString(text))
    case .bool(let flag): .bool(flag)
    }
  }

  /// `OPTION_LABELS[id] ?? id`: `effort`, `reasoningEffort` and `thought_level` are all "Effort".
  private static func optionLabel(_ id: String, l10n: L10n) -> String {
    ["effort", "reasoningEffort", "thought_level"].contains(id) ? l10n.effort : id
  }

  /// `String(value)`: what a menu choice carries and `setOption` maps back.
  private static func valueText(_ value: RunOptionValue) -> String {
    switch value {
    case .string(let text): text.string
    case .bool(let flag): String(flag)
    }
  }

  /// `true -> オン`/`On`, `false -> オフ`/`Off`, else `String(value)`.
  private static func valueLabel(_ value: RunOptionValue, l10n: L10n) -> String {
    switch value {
    case .string(let text): text.string
    case .bool(let flag): flag ? l10n.on : l10n.off
    }
  }
}

/// Display-ready projection of (catalog, selection): the run form's UI rules live here, not in views: option labels
/// (`effort` / `reasoningEffort` / `thought_level` become "Effort"), boolean values as a Toggle, single-value options
/// hidden but still sent.
public struct RunForm: Equatable, Sendable {
  public struct Choice: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
  }

  public struct ProviderChoice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let logoKey: String
  }

  public enum OptionControl: Identifiable, Hashable, Sendable {
    case toggle(id: String, label: String, isOn: Bool)
    case menu(id: String, label: String, values: [Choice], selected: String)

    public var id: String {
      switch self {
      case .toggle(let id, _, _), .menu(let id, _, _, _): id
      }
    }
  }

  public let projects: [Choice]
  public let providers: [ProviderChoice]
  public let models: [Choice]
  public let options: [OptionControl]
  public let projectID: String
  public let providerID: String
  public let modelID: String
  /// Mono hint under the project picker.
  public let projectRoot: String
  /// The skills the selected project requires: shown under the message ("適用されるスキル") and appended to it, as a
  /// directive, when the run starts. Follows the project choice.
  public let skills: [String]
}

public enum RunOptionChoiceValue: Hashable, Sendable { case bool(Bool), string(String) }
