import Foundation
import JSCompat
import TaskboardCore
import Testing

@testable import GnomeIntegrations

// `reconcileRun` against the oracle's probe (conformance/goldens/40-core-probe.txt, section `reconcileRun`): the same catalog
// and the same inputs, the same JSON out.
@Suite("reconcileRun")
struct ReconcileRunTests {
  /// core-probe.mjs `catalog`
  private let catalog = T3Catalog(
    environmentID: nil,
    projects: [.init(id: "p1", title: "P1", root: "/a"), .init(id: "p2", title: "P2", root: "/b")],
    providers: [
      .init(
        id: "claudeAgent", name: "Claude", driver: "claudeAgent",
        models: [
          .init(
            id: "m1", label: "M1",
            options: [
              .init(id: "effort", values: [.string("low"), .string("high")], default: .string("high")),
              .init(id: "fast", values: [.bool(true), .bool(false)], default: .bool(false)),
            ]),
          .init(id: "m2", label: "M2", options: []),
        ]),
      .init(
        id: "codex", name: "Codex", driver: "codex",
        models: [
          .init(
            id: "c1", label: "C1",
            options: [
              .init(id: "reasoningEffort", values: [.string("minimal"), .string("medium")], default: .string("medium"))
            ])
        ]),
    ])

  /// What `JSON.stringify` prints for the reference's `{projectId, providerId, modelId, options}`.
  private func json(_ selection: RunSelection?) -> String {
    guard let selection else { return "null" }
    var options = JSObject()
    for (id, value) in selection.orderedOptions {
      switch value {
      case .string(let text): options[JSString(id)] = .string(JSString(text))
      case .bool(let flag): options[JSString(id)] = .bool(flag)
      }
    }
    let value: JSONValue = [
      "projectId": .string(JSString(selection.projectId)), "providerId": .string(JSString(selection.providerId)),
      "modelId": .string(JSString(selection.modelId)), "options": .object(options),
    ]
    return JSON.stringify(value).string
  }

  private func expected(_ label: String) throws -> String {
    try #require(try CoreProbeGolden.section("reconcileRun").lines[label], "no golden line \(label)")
  }

  @Test func theOraclesCases() throws {
    #expect(json(reconcileRun(catalog, wanted: nil)) == (try expected("undefined wanted")))
    #expect(json(reconcileRun(catalog, wanted: nil)) == (try expected("null wanted")))
    #expect(json(reconcileRun(catalog, wanted: nil)) == (try expected("string wanted")))
    let full = RunSelection(
      projectId: "p2", providerId: "claudeAgent", modelId: "m1",
      options: ["effort": .string("low"), "fast": .bool(true)])
    #expect(json(reconcileRun(catalog, wanted: full)) == (try expected("valid full")))
    let unknownProvider = RunSelection(projectId: "p1", providerId: "nope", modelId: "c1")
    #expect(
      json(reconcileRun(catalog, wanted: unknownProvider)) == (try expected("unknown provider => first provider")))
    let modelElsewhere = RunSelection(projectId: "p1", providerId: "codex", modelId: "m1")
    #expect(
      json(reconcileRun(catalog, wanted: modelElsewhere)) == (try expected("model not in provider => first model")))
    // an option value that is not allowed, and a string where a boolean is allowed ("true" != true)
    let notAllowed = RunSelection(
      projectId: "p1", providerId: "claudeAgent", modelId: "m1",
      options: ["effort": .string("ultra"), "fast": .string("true")])
    #expect(json(reconcileRun(catalog, wanted: notAllowed)) == (try expected("option value not allowed => default")))
    // unknown wanted option keys are dropped
    let extra = RunSelection(
      projectId: "p1", providerId: "claudeAgent", modelId: "m1", options: ["bogus": .string("1")])
    #expect(json(reconcileRun(catalog, wanted: extra)) == (try expected("options: extra keys dropped, [] => default")))
  }

  @Test func optionNamedLikeAnInheritedPropertyIsOrdinary() throws {
    let odd = T3Catalog(
      environmentID: nil, projects: catalog.projects,
      providers: [
        .init(
          id: "z", name: "z", driver: "",
          models: [
            .init(
              id: "q", label: "q", options: [.init(id: "constructor", values: [.string("a")], default: .string("a"))])
          ])
      ])
    #expect(
      json(reconcileRun(odd, wanted: .init(projectId: "", providerId: "", modelId: "")))
        == (try expected(#"options inherited key "constructor""#)))
  }

  @Test func noProjectsOrNoProvidersIsNil() throws {
    #expect(reconcileRun(T3Catalog(environmentID: nil, projects: [], providers: catalog.providers), wanted: nil) == nil)
    #expect(reconcileRun(T3Catalog(environmentID: nil, projects: catalog.projects, providers: []), wanted: nil) == nil)
    #expect(try expected("no projects") == "null" && expected("no providers") == "null")
  }

  @Test func theOptionsFollowTheModelsOrderNotTheCallers() {
    let wanted = RunSelection(
      projectId: "p1", providerId: "claudeAgent", modelId: "m1",
      options: ["fast": .bool(true), "effort": .string("low")])
    let reconciled = reconcileRun(catalog, wanted: wanted)
    #expect(reconciled?.optionOrder == ["effort", "fast"])
    #expect(reconciled?.orderedOptions.map(\.id) == ["effort", "fast"])
  }

  @Test func theSelectionIsPersistedAsPlainJSON() throws {
    let selection = RunSelection(
      projectId: "p", providerId: "c", modelId: "m", options: ["effort": .string("high"), "fast": .bool(false)],
      optionOrder: ["effort", "fast"])
    let data = try JSONEncoder().encode(selection)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object.keys.sorted() == ["modelId", "options", "projectId", "providerId"])
    let options = try #require(object["options"] as? [String: Any])
    #expect(options["effort"] as? String == "high" && options["fast"] as? Bool == false)
    let back = try JSONDecoder().decode(RunSelection.self, from: data)
    #expect(back.options == selection.options && back.optionOrder.isEmpty)
  }

  @Test func theRunRecordIsTheReferencesObject() throws {
    let selection = RunSelection(
      projectId: "p-sel", providerId: "claudeAgent", modelId: "m1",
      options: ["fast": .bool(false), "effort": .string("high")], optionOrder: ["effort", "fast"])
    let started = StartedThread(threadId: "mcp:abc", projectId: "p-real", url: nil)
    let record = started.runRecord(selection: selection, at: Timestamp(epochMilliseconds: 1_767_225_600_000))
    // `{...selection, threadId, projectId, url: url ?? '', at}`: the spread's key order, projectId overwritten in place
    #expect(
      JSON.stringify(record.raw).string
        == #"{"projectId":"p-real","providerId":"claudeAgent","modelId":"m1","options":{"effort":"high","fast":false},"threadId":"mcp:abc","url":"","at":"2026-01-01T00:00:00.000Z"}"#
    )
  }
}
