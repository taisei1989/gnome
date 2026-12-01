# TaskboardCore

The taskboard domain for reference v0.2.0: types, the closed `BoardCommand` algebra and its pure interpreter
`Board.applying`, parse/repair and the on-disk shapes, queries, checklists, notices, config, error text. Plus the two
registered extensions of the frozen contract: seven statuses (D19) and the optional priority (D20).
Pure and Foundation-free. Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **C1** Pure: no I/O, no clock reads (`now` and the time zone are parameters), no randomness. **[tool]** (repo-checks
  `layers`: no platform import is possible)
- **C2** Validation order is part of the contract.
  `add_task`: title, status, priority (D20), links, due, source, parent.
  `update_task`: task-not-found FIRST, then title, description, status, priority (D20), due, source, tags, addTags,
  removeTags, removeLinks, addLinks. Reorder only with a golden scenario proving parity. **[tool]** (goldens 05, 09, 46)
- **C3** Invariants live in types (`Title`, `HTTPURL`, `DueDate`, `TaskSource`, `LinkState`, `LinkList`, `TagList`,
  `Timeline`, `FieldPatch`). Do not add an optional that is "always set in practice": make it non-optional, or model
  the states as an enum. A nullable patch field is `FieldPatch`, never a double optional. **[prose]**
- **C4** `setLinkMeta` and `resetLinkMeta` never bump `updatedAt`. Every other command does, including a no-op
  `completeTask` that returns the task unchanged (the file is rewritten, the task is not). **[tool]** (tests, goldens)
- **C5** The timeline is a closed enum (`run`, `completed`, `reopened`, `comment`). A new kind is a new case plus a new
  parser branch, reviewed once. Entering done records `completed`, leaving done records `reopened`, other moves are
  silent, Canceled and Duplicate included (`BoardTask.moving`: the one rule). Legacy `runs` migrate on parse. **[tool]** (goldens 34, 35, 41-43)
- **C6** `now` for the fallback date in `Board.decode` is called exactly once per entry with a valid id and title, like
  the reference's `parseTask` (`const now = nowIso()`), whether or not the task needs it. With the real clock this is
  invisible. With the conformance testhost's frozen clock it keeps every persisted timestamp byte-identical to the
  oracle's, which matters when a seed's own timestamp equals an early tick (goldens 22). The same holds for every
  other clock read: one per mutation (`apply`), one per `list_tasks` (`localNow`), one per `notify`. **[tool]** (goldens)
- **C7** The domain type is `BoardTask`. Never `Task`: it shadows `_Concurrency.Task` in every importer. **[tool]**
  (it does not compile otherwise)
- **C8** `BoardCommand.toggleChecklistItem(id, line:, expectedText:)` is app-only (the checkbox of the inspector's
  description): it is applied to the FRESH description under the lock and throws `.checklistItemChanged` (nothing is
  written) when the line no longer holds that checklist item's text, so a toggle cannot overwrite an agent's
  concurrent description edit. `TaskboardMCP` never references it (only `addTask`, `updateTask`, `completeTask`).
  **[tool]** (repo-checks `mcp-commands`, tests)
- **C9** The user context (`context.json`) changes only through the closed `ContextChange` and `UserContext.applying`, which
  checks every limit on the RESULT. `ContextFile.decode` never repairs: a file that is not a valid context, or that is
  over a limit, is `.corrupt`, and `ContextFile.applying` throws `.contextCorrupt` instead of starting over. `OrderedDictionary`
  stays private to the module. **[test]** (`UserContextTests`)
- **C10** D19 and D20 stay small. A board that uses only the reference's four statuses and no priority is byte-identical
  to the reference's on disk and on the wire: `Status.allCases` keeps the reference's four in order, `list_tasks` counts
  show the other three only when held (`[BoardTask].statusCounts`), `priority` is `nil` unless set and is written (after
  `status`) only when set, and decode repairs an invalid stored priority to `nil`. "Closed" is `Status.isClosed` (done,
  canceled, duplicate: never overdue); only `done` is a completion. Every list of ids, labels, schema enums and error text
  derives from `Status.allCases` / `Priority.allCases`. **[tool]** (goldens, `StatusAndPriorityTests`, repo-checks
  `single-source`)
