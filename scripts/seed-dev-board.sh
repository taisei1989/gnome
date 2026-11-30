#!/bin/sh
# Seeds the DEV board (.gnome-dev/board.json) with the reference's `seedBoard` (docs/spec/03 section N): six tasks,
# timestamps relative to now (70, 52, 30, 20, 6, 2 hours ago), link metadata preset to `ok` with their titles.
# Only ever writes when the file does not exist (never overwrites a board you have been working on); `--force`
# replaces it. NEVER touches ~/.taskboard (rule R6): the target is always inside this checkout.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
board="$root/.gnome-dev/board.json"
force=0
[ "${1:-}" = "--force" ] && force=1

mkdir -p "$root/.gnome-dev"
if [ -f "$board" ] && [ "$force" -eq 0 ]; then
  echo "seed-dev-board: $board exists, keeping it (--force replaces it)"
  exit 0
fi

ago() { date -u -v-"$1"H +%Y-%m-%dT%H:%M:%S.000Z; }

cat > "$board.tmp" <<JSON
{
  "version": 1,
  "nextNumber": 7,
  "tasks": [
    {
      "id": "TB-1",
      "title": "ダークモードのコントラストを確認する",
      "description": "",
      "status": "backlog",
      "tags": ["design"],
      "links": [{ "url": "https://www.notion.so/acme/Design-tokens-0a1b2c3d", "title": "Design tokens", "kind": "notion", "state": "ok" }],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 70)",
      "updatedAt": "$(ago 70)"
    },
    {
      "id": "TB-2",
      "title": "検索に担当者フィルタを追加する",
      "description": "タグだけでなく、あとから担当者でも絞り込めるようにしたい。",
      "status": "backlog",
      "tags": ["search"],
      "links": [],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 52)",
      "updatedAt": "$(ago 52)"
    },
    {
      "id": "TB-3",
      "title": "ドロップ後にスクロール位置が戻らない",
      "description": "",
      "status": "todo",
      "tags": ["bug", "board"],
      "links": [
        { "url": "https://github.com/acme/taskboard/issues/42", "title": "#42 Board scroll jumps after drop", "kind": "github", "state": "ok" },
        { "url": "https://developer.mozilla.org/en-US/docs/Web/API/HTML_Drag_and_Drop_API", "title": "HTML Drag and Drop API - Web APIs | MDN", "kind": "web", "state": "ok" }
      ],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 30)",
      "updatedAt": "$(ago 30)"
    },
    {
      "id": "TB-4",
      "title": "MCPサーバーの接続手順をまとめる",
      "description": "",
      "status": "todo",
      "tags": ["docs", "mcp"],
      "links": [],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 20)",
      "updatedAt": "$(ago 20)"
    },
    {
      "id": "TB-5",
      "title": "リンクのタイトルをGitHub・Notion・Slackから取得する",
      "description": "gh CLI とClaudeのコネクタを使って、貼り付けたURLを実際のタイトルで表示する。",
      "status": "in_progress",
      "tags": ["links", "feature"],
      "links": [
        { "url": "https://github.com/acme/taskboard/pull/57", "title": "#57 Resolve link titles via gh and connectors", "kind": "github", "state": "ok" },
        { "url": "https://acme.slack.com/archives/C0123456789/p1700000000123456", "title": "来週のリリース範囲を決めたい", "kind": "slack", "state": "ok" }
      ],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 6)",
      "updatedAt": "$(ago 6)"
    },
    {
      "id": "TB-6",
      "title": "カンバンの列とステータスアイコンを実装する",
      "description": "",
      "status": "done",
      "tags": ["board"],
      "links": [],
      "timeline": [],
      "due": null,
      "source": null,
      "parent": null,
      "createdAt": "$(ago 2)",
      "updatedAt": "$(ago 2)"
    }
  ]
}
JSON
mv "$board.tmp" "$board"
echo "seed-dev-board: wrote $board (the reference seed board, 6 tasks)"
