# JSCompat

ECMAScript and WHATWG semantics as V8 / Node 26.8.1 compute them. The only place that knows them, and the only
importer of `WebURL`. Foundation-free. Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **J1** Every public function's doc comment names the spec operation it reproduces (`String.prototype.trim`,
  `ToString`, V8 `DateParser`, WHATWG "URL serializer"). If you cannot name one, the function does not belong here.
  **[prose]**
- **J2** Behaviour is defined by vectors generated from the oracle (`Tests/Vectors/*.json`, later
  `conformance/vectors` from `refresh.mjs`). Add the input to the vectors first, then make it pass. Never edit an
  expectation by hand. **[tool]** (a missing vector fails the test; `oracle-pins`)
- **J3** No Foundation, no platform import. Unicode data comes from the standard library
  (`Unicode.Scalar.Properties`). **[tool]** (repo-checks `layers`)
- **J4** `JSURL` patches over WebURL live in ONE table (`JSURL.Delta`), each with the vectors that require it
  (`webURLDelta` in `url-seed.json`). The test cross-checks table and vectors in both directions. **[tool]**
- **J5** Time zones are inputs, never read from the OS here: `parse` and `localStamp` take a `JSTimeZone`.
  `TaskboardStore.SystemTimeZone` is the Foundation-backed one. Goldens 39, 40, 43 differ per zone. **[tool]**
- **J6** JavaScriptCore is not the reference: `2026-02-30` is NaN in JSC and valid in V8. Follow V8. **[prose]**
- **J7** A fast path answers only a shape whose result it can show equal to the general path's (`JSDate.parseCanonicalISO`,
  `JSURL.alreadyNormalizedHTTP`, the ASCII and well-formed branches of the UTF-8 codec, `JSONTextWriter`), declines
  everything else to the general code, and ships with a differential test that runs both on shape-near, corrupted and
  generated input (`DateCanonicalPathTests`, `JSURLCanonicalTests`, `UTF8DifferentialTests`, `JSONDifferentialTests`
  against the kept previous implementation in `ReferenceJSON.swift`). A new fast path without that test is not merged.
  **[test]**
