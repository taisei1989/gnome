#!/usr/bin/env python3
"""Regenerates the D17 and D18 entries of conformance/divergences.json (never the goldens, R5).

D18 (the Gnome-only `set_context` tool) changes every `tools/list` reply. For each golden scenario that holds one, the
entry carries a `replace` for that reply: the golden line with the `set_context` listing appended. The listing is read
from the built `gnome-mcp`, so what the registry pins is the shipped text; the rest of the line stays the golden's.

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


def set_context_listing(binary):
    with tempfile.TemporaryDirectory() as directory:
        env = dict(os.environ, TASKBOARD_FILE=os.path.join(directory, "board.json"))
        request = '{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n'
        out = subprocess.run([binary], input=request, capture_output=True, text=True, env=env, check=True).stdout
    reply = out.strip().splitlines()[0]
    start = reply.index(SET_CONTEXT)
    if not reply.endswith(TAIL):
        sys.exit("unexpected tools/list reply shape")
    return reply[start : -len(TAIL)]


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
    listing = set_context_listing(binary)
    with open(REGISTRY, encoding="utf-8") as handle:
        registry = json.load(handle)
    kept = [entry for entry in registry["divergences"] if entry["id"] not in ("D17", "D18")]
    added = [{"id": "D17", "scenario": "", "summary": D17_SUMMARY, "pinnedBy": "TaskboardMCPTests (ListContextTests)"}]
    for scenario, index, line in tools_list_replies():
        if not line.endswith(TAIL):
            sys.exit(f"{scenario}: reply {index} is not a plain tools/list reply")
        replaced = line[: -len(TAIL)] + "," + listing + TAIL
        added.append({"id": "D18", "scenario": scenario, "summary": D18_SUMMARY, "replace": {str(index): replaced}})
    registry["divergences"] = kept + added
    with open(REGISTRY, "w", encoding="utf-8") as handle:
        json.dump(registry, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


main()
