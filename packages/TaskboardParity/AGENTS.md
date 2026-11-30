# TaskboardParity

The shippable comparator: normalize two transcripts the same way (clock alpha-renaming, notice-id time parts) and
report what still differs. Used by the dev-only `ConformanceKit` (frozen clock, recorded goldens) and by
`gnome-mcp doctor --shadow` (two live servers on the real clock, through `GnomeInstall`), so it ships and the
logic exists once. Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **P1** It never depends on the code under test: no `JSCompat`, no `TaskboardCore`, Foundation only. A comparator
  built from the thing it judges can agree with it for the wrong reason. **[tool]** (repo-checks `layers`, `imports`)
- **P2** Normalization is exactly the two rules in `Normalizer.swift` and nothing else; every other difference is a bug
  or a registered divergence (`docs/DIVERGENCES.md`). A new rewrite needs a test that shows it cannot hide a real
  difference (equality structure preserved, seed data untouched). **[test]**
- **P3** A `ClockDomain` window renames only instants inside `[start - margin, end + margin]`; older data is compared
  verbatim. **[test]**
- **P4** Read-only: it compares strings and never touches the file system. **[tool]** (repo-checks `banned`
  `file-mutation`)
