# Protocol compatibility

The goldens record taskboard v0.2.0 responses and disk changes on synthetic boards. The public distribution includes these recordings, the wire version and the expected design palette. The original application and the live differential harness are omitted.

Run `make check` for in-process replay, unit tests and fixture digest checks. Run `make conformance` to replay the protocol through the release executable. The golden manifest and `CONTRACT.sha256` protect the expected outputs from accidental changes.

## Registered divergences

Every observable difference from the v0.2.0 recordings is a registered divergence: a row of [docs/DIVERGENCES.md](../docs/DIVERGENCES.md)
and an entry of `conformance/divergences.json`, read by `conformance/kit/Divergences.swift` (the header of that file is the
reference for the entry shapes). Per-scenario entries (`replies`, `replace`, `files`) replace the golden expectation of ONE
scenario. A divergence that touches the same text in (almost) every scenario is a scenario-independent rewrite instead:

```json
{ "id": "D19", "scenario": "*", "summary": "...", "rewrite": [ { "from": "<exact substring>", "to": "<replacement>" } ] }
```

Every rewrite of the registry is applied, in registry order, to every golden reply line and every expected file content
(every occurrence, plain substring) before normalization and before the other entries resolve. Only the golden side is
rewritten, never the server's output, and the goldens themselves are never edited. The literal lines of per-scenario entries
are final, so they must already carry what the rewrites do: `scripts/gen-context-divergences.py` regenerates D17 to D20 (D18's
`tools/list` lines are the golden line with D19 and D20 applied plus the `set_context` listing, checked against what the built
`gnome-mcp` answers). A rewrite that changes no golden text (its `from` matches nothing, or maps a text to itself) is stale and
fails conformance (`BinaryReplayTests/everyRegisteredRewriteStillChangesSomeGoldenText`), like any registered divergence that stops
diverging.
