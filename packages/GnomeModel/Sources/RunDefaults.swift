// The run dialog's own starting point. `reconcileRun` (GnomeIntegrations) is the oracle's port and stays untouched;
// which provider, model and effort the hand-off opens on is product policy, so it lives here with the session.

internal import GnomeIntegrations
internal import JSCompat

/// What "エージェントに任せる" opens on: the Claude provider the owner calls "coten", its Opus model, effort high.
enum PreferredRun {
  /// The provider must match BOTH, so a Codex instance that is also named "coten" never qualifies.
  static let providerName = "coten"
  static let providerDriver = "claudeAgent"
  /// The first model whose id contains this, so a version bump (`claude-opus-5-5` to a later one) keeps matching.
  static let modelIDFragment = "opus"
  static let effortOption = "effort"
  static let effort = RunOptionChoice.string("high")
}

/// The preferred selection for `catalog`, kept valid by `reconcileRun` (a model without an `effort` option, or without
/// a `high` value, degrades to its own default). `nil` when the catalog has no such provider. `project` is carried over
/// as given; a project the catalog lacks falls back to its first.
func preferredRun(_ catalog: T3Catalog, project: String?) -> RunSelection? {
  guard
    let provider = catalog.providers.first(where: {
      $0.driver.string == PreferredRun.providerDriver && $0.name.string == PreferredRun.providerName
    })
  else { return nil }
  let model = provider.models.first { $0.id.string.contains(PreferredRun.modelIDFragment) }
  return reconcileRun(
    catalog,
    wanted: RunSelection(
      projectId: project ?? "", providerId: provider.id.string, modelId: model?.id.string ?? "",
      options: [PreferredRun.effortOption: PreferredRun.effort]))
}
