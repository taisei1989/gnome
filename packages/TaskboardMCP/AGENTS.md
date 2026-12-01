# TaskboardMCP

The MCP wire contract of server `taskboard` (reference v0.2.0): framing, JSON-RPC classification, `initialize`, the
six tools (`list_tasks`, `get_task`, `add_task`, `update_task`, `complete_task`, `notify`), argument checks, result
envelopes. Plus Gnome's one own tool, `set_context` (D18): it writes only `context.json` through
`store.applyContext`, never the board; unfiltered `list_tasks` also carries the context (D17). And two extensions
of the board tools: seven statuses (D19) and the optional `priority` (D20); the filter `priority` counts as a filter, so
it hides the D17 context.
Hand-rolled JSON-RPC: an SDK would normalize away behaviour the contract includes.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **M1** Read `docs/DIVERGENCES.md` before touching framing or classification. **[prose]**
- **M2** This module may reference only the agent-facing `BoardCommand` cases: `addTask`, `updateTask`,
  `completeTask`. No delete, comment, run or link-meta over MCP. The user context is not a `BoardCommand`: only
  `set_context` changes it, through `ContextChange`. **[tool]** (repo-checks `mcp-commands`)
- **M3** Every verbatim string (names, descriptions, schema text, `serverInfo`, `instructions`) lives in
  `ToolSpecs.swift`. Goldens verify them byte for byte against the oracle; never reword. **[tool]** (goldens,
  `version-sync`)
- **M4** Tool-argument type checks run in schema key order before the store is touched. `list_tasks` order: status
  type, status membership, `priority` type and membership (D20), `due_by` type, tag, query, source, `source_prefix`,
  overdue type, `due_by` parse, THEN the board read. `add_task` and `update_task` check `priority` right after
  `status`. `update_task`: `due`, `source` and `priority` are nullable (`Args.nullableString`). **[tool]** (fixtures 46,
  47, `ExtendedBoardToolTests`)
- **M5** Tool errors are `result.isError` text. The only JSON-RPC errors are -32700, -32600, -32601, -32602 (unknown
  tool; `arguments` not an object) and -32603. **[tool]** (goldens 02, 03)
- **M6** Never serialize request handling: replies may arrive out of order, like the reference. Writes are serialized by
  the store. **[tool]** (golden 16)
- **M7** The in-process golden replay (`Tests/GoldenReplay`) is the default conformance layer. A replay failure is a bug
  in Swift or a missing registered divergence, never in the golden. **[tool]**
- **M8** Reply order inside one stdin chunk is the reference's: replies that needed no `await` there (parse error,
  invalid request, method not found) first, then `initialize` / `ping` / `tools/list` / argument-check failures in line
  order, then tool results as they finish. That is why `MCPServer.run` takes chunks (one `read(2)` each,
  `StdioTransport`), not bytes. **[tool]** (goldens 01, 32; `ServerTests`)
