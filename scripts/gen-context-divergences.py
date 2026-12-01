#!/usr/bin/env python3
"""Regenerates the D17 to D20 entries of conformance/divergences.json (never the goldens, R5).

D19 (the three extra statuses) and D20 (the `priority` field) are scenario-independent `rewrite` entries (scenario "*",
see conformance/kit/Divergences.swift): exact-substring rewrites of the GOLDEN text, applied to every golden reply line
and expected file before anything is compared. They are the one place that spells what the reference said and what
Gnome says instead; the conformance tests then check that the shipped `gnome-mcp` says exactly that (and that every
rewrite still changes some golden text).

D18 (the Gnome-only `set_context` tool) changes every `tools/list` reply. For each golden scenario that holds one, the
entry carries a `replace` for that reply: the golden line with D19 and D20 applied, and the `set_context` listing
appended. The listing is read from the built `gnome-mcp`, so what the registry pins is the shipped text; as a guard the
whole composed `tools/list` result must equal the one `gnome-mcp` answers, or this script fails before writing anything.

    swift build --product gnome-mcp && python3 scripts/gen-context-divergences.py [path/to/gnome-mcp]
"""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GOLDENS = os.path.join(ROOT, "conformance", "goldens")
REGISTRY = os.path.join(ROOT, "conformance", "divergences.json")
LIST_PREFIX = '{"jsonrpc":"2.0","id":'
TOOLS_MARK = '"result":{"tools":['
TAIL = "]}}"
SET_CONTEXT = '{"name":"set_context"'

D17_SUMMARY = (
    "list_tasks called without any filter argument also returns `context` ({updatedAt, entries: [{key, value, updatedAt, "
    "by}]}) read from ~/.taskboard/context.json; the key is absent when that file is missing, empty, corrupt or "
    "unreadable. The reference has no such file, and every golden board has none, so no golden differs."
)
D18_SUMMARY = (
    "A seventh tool, set_context, is listed after notify in every tools/list reply. It writes only context.json "
    "(never board.json) and attributes the write to `agent:<clientInfo.name>` of the preceding initialize."
)
D19_SUMMARY = (
    "Seven statuses instead of four: in_review, canceled and duplicate are added (backlog, todo, in_progress, in_review, "
    "done, canceled, duplicate). Canceled and Duplicate are closed like done, so a task in one of them is never "
    "overdue; complete_task still moves to done. list_tasks counts always has the reference's four keys and has "
    "in_review, canceled or duplicate only when a listed task holds it. Rewritten in every scenario: the statuses "
    "sentence of the initialize instructions, the status enums and description of the tool schemas, the overdue "
    "description and the tail of the Invalid status error."
)
D20_SUMMARY = (
    "An optional task priority (urgent, high, medium, low; none = absent): add_task, update_task (null, \"\" or "
    "\"none\" clears it) and list_tasks (filter, \"none\" = tasks without one) take `priority`, and a task that has one "
    "carries it right after status in get_task, add_task, update_task and complete_task results, in list_tasks "
    "summaries and in board.json. A task without a priority is byte-identical to the reference. Rewritten in every "
    "scenario: the `priority` property of the three tool schemas."
)

# What the reference said and what Gnome says instead, as the RAW text of a golden line (a JSON reply line, so a quote
# inside a string is \" there). `from` is exact; every occurrence is replaced.
OLD_STATUSES = '"backlog","todo","in_progress","done"'
NEW_STATUSES = '"backlog","todo","in_progress","in_review","done","canceled","duplicate"'
D19_REWRITES = [
    # the status enum of list_tasks, add_task and update_task
    {"from": '"enum":[' + OLD_STATUSES + "]", "to": '"enum":[' + NEW_STATUSES + "]"},
    # the status property description
    {
        "from": '"description":"Backlog / Todo / In Progress / Done"',
        "to": '"description":"Backlog / Todo / In Progress / In Review / Done / Canceled / Duplicate"',
    },
    # the `instructions` of initialize
    {
        "from": "Statuses: backlog, todo, in_progress, done.",
        "to": "Statuses: backlog, todo, in_progress, in_review, done, canceled, duplicate.",
    },
    # the tail of `Invalid status "<v>". Use one of: ...`
    {
        "from": "Use one of: backlog, todo, in_progress, done",
        "to": "Use one of: backlog, todo, in_progress, in_review, done, canceled, duplicate",
    },
    # list_tasks overdue
    {
        "from": "(due has passed and status is not done)",
        "to": "(due has passed and status is not done, canceled or duplicate)",
    },
]


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def priority_property(schema_type, enum, description):
    prop = {"type": schema_type}
    if enum:
        prop["enum"] = enum
    prop["description"] = description
    return '"priority":' + compact(prop) + ","


IDS = ["urgent", "high", "medium", "low"]
D20_REWRITES = [
    # add_task: right after status, before tags
    {
        "from": '"tags":{"type":"array","items":{"type":"string"},"description":"Tags"}',
        "to": priority_property("string", IDS, "Priority: urgent / high / medium / low. Leave it out for no priority.")
        + '"tags":{"type":"array","items":{"type":"string"},"description":"Tags"}',
    },
    # update_task: right after status, before due (the only `due` that is a nullable string)
    {
        "from": '"due":{"type":["string","null"]',
        "to": priority_property(
            ["string", "null"], None, 'Priority: urgent / high / medium / low. null, "" or "none" clears it.'
        )
        + '"due":{"type":["string","null"]',
    },
    # list_tasks: right after status, before tag
    {
        "from": '"tag":{"type":"string"',
        "to": priority_property(
            "string", IDS + ["none"], 'Only tasks with this priority: urgent / high / medium / low, or "none" for tasks without one'
        )
        + '"tag":{"type":"string"',
    },
]


def rewritten(text):
    for entry in D19_REWRITES + D20_REWRITES:
        text = text.replace(entry["from"], entry["to"])
    return text


def gnome_tools_list(binary):
    with tempfile.TemporaryDirectory() as directory:
        env = dict(os.environ, TASKBOARD_FILE=os.path.join(directory, "board.json"))
        request = '{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n'
        out = subprocess.run([binary], input=request, capture_output=True, text=True, env=env, check=True).stdout
    return out.strip().splitlines()[0]


def tools_list_replies():
    for name in sorted(os.listdir(GOLDENS)):
        if not name.endswith(".out.jsonl"):
            continue
        with open(os.path.join(GOLDENS, name), encoding="utf-8") as handle:
            for index, line in enumerate(handle.read().split("\n")):
                if line.startswith(LIST_PREFIX) and TOOLS_MARK in line:
                    yield name[: -len(".out.jsonl")], index, line


def main():
    binary = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, ".build", "debug", "gnome-mcp")
    shipped = gnome_tools_list(binary)
    if not shipped.endswith(TAIL) or SET_CONTEXT not in shipped:
        sys.exit("unexpected tools/list reply shape")
    listing = shipped[shipped.index(SET_CONTEXT) : -len(TAIL)]
    shipped_tools = shipped[shipped.index(TOOLS_MARK) :]

    with open(REGISTRY, encoding="utf-8") as handle:
        registry = json.load(handle)
    kept = [entry for entry in registry["divergences"] if entry["id"] not in ("D17", "D18", "D19", "D20")]
    added = [{"id": "D17", "scenario": "", "summary": D17_SUMMARY, "pinnedBy": "TaskboardMCPTests (ListContextTests)"}]
    for scenario, index, line in tools_list_replies():
        if not line.endswith(TAIL):
            sys.exit(f"{scenario}: reply {index} is not a plain tools/list reply")
        replaced = rewritten(line)[: -len(TAIL)] + "," + listing + TAIL
        if replaced[replaced.index(TOOLS_MARK) :] != shipped_tools:
            sys.exit(
                f"{scenario}: the golden tools/list with D19, D20 and set_context applied is not what {binary} answers"
            )
        added.append({"id": "D18", "scenario": scenario, "summary": D18_SUMMARY, "replace": {str(index): replaced}})
    added.append({"id": "D19", "scenario": "*", "summary": D19_SUMMARY, "rewrite": D19_REWRITES})
    added.append({"id": "D20", "scenario": "*", "summary": D20_SUMMARY, "rewrite": D20_REWRITES})
    registry["divergences"] = kept + added
    with open(REGISTRY, "w", encoding="utf-8") as handle:
        json.dump(registry, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


main()
