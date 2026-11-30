// The T3 Code catalog (projects and provider models) and the run selection that is always valid for it.
//
// MARK: Usage
//
//   let catalog = try await bridge.catalog()
//   let selection = reconcileRun(catalog, wanted: prefs.savedRunSelection)     // never an invalid combination, or nil
//   // the user changes the provider: the same function repairs model and options
//   let next = reconcileRun(catalog, wanted: { var s = selection!; s.providerId = "codex"; return s }())

public import JSCompat
public import TaskboardCore

public struct T3Catalog: Sendable, Hashable {
  public struct Project: Sendable, Hashable {
    public let id, title, root: JSString
    public init(id: JSString, title: JSString, root: JSString) {
      self.id = id
      self.title = title
      self.root = root
    }
  }

  public struct Option: Sendable, Hashable {
    public let id: JSString
    public let values: [RunOptionValue]
    public let `default`: RunOptionValue
    public init(id: JSString, values: [RunOptionValue], default: RunOptionValue) {
      self.id = id
      self.values = values
      self.default = `default`
    }
  }

  public struct Model: Sendable, Hashable {
    public let id, label: JSString
    public let options: [Option]
    public init(id: JSString, label: JSString, options: [Option]) {
      self.id = id
      self.label = label
      self.options = options
    }
  }

  public struct Provider: Sendable, Hashable {
    public let id, name, driver: JSString
    public let models: [Model]
    public init(id: JSString, name: JSString, driver: JSString, models: [Model]) {
      self.id = id
      self.name = name
      self.driver = driver
      self.models = models
    }
  }

  public let environmentID: JSString?
  public let projects: [Project]
  /// Already filtered: instance id, no constraints, at least one model.
  public let providers: [Provider]

  public init(environmentID: JSString?, projects: [Project], providers: [Provider]) {
    self.environmentID = environmentID
    self.projects = projects
    self.providers = providers
  }
}

public struct RunSelection: Sendable, Hashable, Codable {
  public var projectId, providerId, modelId: String
  /// Persisted in UserDefaults "gnome-agent-run".
  public var options: [String: RunOptionChoice]
  /// The model's option ids in catalog order (JS object order of the reference's `options`). Not persisted:
  /// `reconcileRun` fills it from the catalog, and the run record and the bridge arguments follow it, so the stored
  /// `options` object reads `{"effort": ..., "ultracode": ...}` like the reference's. Unlisted keys follow, sorted.
  public var optionOrder: [String] = []

  public init(
    projectId: String, providerId: String, modelId: String, options: [String: RunOptionChoice] = [:],
    optionOrder: [String] = []
  ) {
    self.projectId = projectId
    self.providerId = providerId
    self.modelId = modelId
    self.options = options
    self.optionOrder = optionOrder
  }

  private enum CodingKeys: String, CodingKey { case projectId, providerId, modelId, options }

  /// `options` in `optionOrder`, then the remaining keys sorted.
  var orderedOptions: [(id: String, value: RunOptionChoice)] {
    var seen = Set<String>()
    var out: [(id: String, value: RunOptionChoice)] = []
    for id in optionOrder {
      if let value = options[id], seen.insert(id).inserted { out.append((id, value)) }
    }
    for id in options.keys.sorted() where !seen.contains(id) { out.append((id, options[id] ?? .bool(false))) }
    return out
  }
}

/// A run option value as the reference stores it: a plain JSON string or boolean (`"high"`, `false`).
public enum RunOptionChoice: Sendable, Hashable, Codable {
  case string(String), bool(Bool)

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let flag = try? container.decode(Bool.self) {
      self = .bool(flag)
    } else {
      self = .string(try container.decode(String.self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let text): try container.encode(text)
    case .bool(let flag): try container.encode(flag)
    }
  }

  var runValue: RunOptionValue {
    switch self {
    case .string(let text): .string(JSString(text))
    case .bool(let flag): .bool(flag)
    }
  }

  init(_ value: RunOptionValue) {
    switch value {
    case .string(let text): self = .string(text.string)
    case .bool(let flag): self = .bool(flag)
    }
  }
}

/// `reconcileRun(catalog, wanted)`: every selection change goes back through here. Project, provider and model are the
/// wanted ones when the catalog has them, else the first; `options` has an entry for EVERY option of that model (in
/// model order): the wanted value when it is one of the option's values (a string never equals a boolean), else the
/// option's default. `nil` when the catalog has no project or no provider.
public func reconcileRun(_ catalog: T3Catalog, wanted: RunSelection?) -> RunSelection? {
  let project = catalog.projects.first { $0.id.string == wanted?.projectId } ?? catalog.projects.first
  let provider = catalog.providers.first { $0.id.string == wanted?.providerId } ?? catalog.providers.first
  guard let project, let provider else { return nil }
  // The bridge filters out providers without models, so this is unreachable for a real catalog.
  guard let model = provider.models.first(where: { $0.id.string == wanted?.modelId }) ?? provider.models.first else {
    return nil
  }
  var options: [String: RunOptionChoice] = [:]
  for option in model.options {
    let key = option.id.string
    if let given = wanted?.options[key], option.values.contains(given.runValue) {
      options[key] = given
    } else {
      options[key] = RunOptionChoice(option.default)
    }
  }
  return RunSelection(
    projectId: project.id.string, providerId: provider.id.string, modelId: model.id.string, options: options,
    optionOrder: model.options.map { $0.id.string })
}

// MARK: - Normalization (t3-bridge.mjs `normalize*`)

extension T3Catalog {
  /// `isString(v)`: a string with at least one UTF-16 unit.
  private static func nonEmpty(_ value: JSONValue?) -> JSString? {
    guard let text = value?.stringValue, !text.isEmpty else { return nil }
    return text
  }

  private static func optionValue(_ value: JSONValue) -> RunOptionValue? {
    switch value {
    case .string(let text): .string(text)
    case .bool(let flag): .bool(flag)
    default: nil
    }
  }

  /// `normalizeOption`: an id, a non-empty `values` array of strings and booleans, and a default that is one of
  /// them (else the first value).
  private static func option(_ raw: JSONValue) -> Option? {
    guard let id = nonEmpty(raw["id"]), let items = raw["values"]?.arrayValue, !items.isEmpty else { return nil }
    let values = items.compactMap(optionValue)
    guard values.count == items.count else { return nil }
    let fallback = raw["default"].flatMap(optionValue)
    let chosen = fallback.flatMap { values.contains($0) ? $0 : nil } ?? values[0]
    return Option(id: id, values: values, default: chosen)
  }

  /// `normalizeModel` (the caller already kept only entries with a string id).
  private static func model(_ raw: JSONValue, id: JSString) -> Model {
    let options = (raw["options"]?.arrayValue ?? []).compactMap(option)
    return Model(id: id, label: nonEmpty(raw["label"]) ?? id, options: options)
  }

  /// `normalizeProvider`: a string `providerInstanceId`, no `constraints` (`!raw.constraints?.length`), and at least
  /// one model with a string id.
  private static func provider(_ raw: JSONValue) -> Provider? {
    let models = (raw["models"]?.arrayValue ?? []).compactMap { entry -> Model? in
      guard let id = nonEmpty(entry["id"]) else { return nil }
      return model(entry, id: id)
    }
    guard let id = nonEmpty(raw["providerInstanceId"]), !models.isEmpty else { return nil }
    switch raw["constraints"] {
    case .array(let items)? where !items.isEmpty: return nil
    case .string(let text)? where !text.isEmpty: return nil
    default: break
    }
    return Provider(
      id: id, name: nonEmpty(raw["displayName"]) ?? id, driver: nonEmpty(raw["driverKind"]) ?? "", models: models)
  }

  /// `normalizeProject`: a string id, not archived and not deleted.
  private static func project(_ raw: JSONValue) -> Project? {
    guard let id = nonEmpty(raw["id"]) else { return nil }
    if raw["archivedAt"]?.jsTruthy == true || raw["deletedAt"]?.jsTruthy == true { return nil }
    return Project(id: id, title: nonEmpty(raw["title"]) ?? id, root: nonEmpty(raw["workspaceRoot"]) ?? "")
  }

  /// The catalog from the raw `t3_project_list` project entries and the `providers` of `orchestrator_capabilities`.
  static func normalized(environmentID: JSString?, projects: [JSONValue], providers: [JSONValue]) -> T3Catalog {
    T3Catalog(
      environmentID: environmentID, projects: projects.compactMap(project), providers: providers.compactMap(provider))
  }

  /// What `catalog` prints: `{"environmentId", "projects": [{id, title, root}], "providers": [{id, name, driver,
  /// models: [{id, label, options: [{id, values, default}]}]}]}` in exactly the reference's key order.
  var jsonValue: JSONValue {
    func value(_ v: RunOptionValue) -> JSONValue {
      switch v {
      case .string(let text): .string(text)
      case .bool(let flag): .bool(flag)
      }
    }
    return [
      "environmentId": environmentID.map { .string($0) } ?? .null,
      "projects": .array(
        projects.map { ["id": .string($0.id), "title": .string($0.title), "root": .string($0.root)] }),
      "providers": .array(
        providers.map { provider in
          [
            "id": .string(provider.id), "name": .string(provider.name), "driver": .string(provider.driver),
            "models": .array(
              provider.models.map { model in
                [
                  "id": .string(model.id), "label": .string(model.label),
                  "options": .array(
                    model.options.map { option in
                      [
                        "id": .string(option.id), "values": .array(option.values.map(value)),
                        "default": value(option.default),
                      ]
                    }),
                ]
              }),
          ]
        }),
    ]
  }
}
