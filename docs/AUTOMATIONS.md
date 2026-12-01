# Automations (定期実行)

Gnome shows the owner's schedulers: which ones exist, whether and when each ran, what each run did to the board, and
the prompts each one feeds a model. Gnome only reads. A scheduler describes itself with a manifest and reports its runs
in a JSONL file. Neither is part of the frozen `taskboard` contract (R4): no MCP tool reads or writes them, and the MCP
server never sees them. They are a Gnome extension next to the board.

## Where Gnome looks

`<board dir>/automations/*.json`, one manifest per scheduler. `<board dir>` is the directory of the board file:
`~/.taskboard/` for the owner, `.gnome-dev/` when `TASKBOARD_FILE` points there (rule R6). A file that is not valid
JSON, or not a version-1 manifest, is listed as broken with its path, and the others still load. Sorted by `name`.

## Manifest (version 1)

```json
{
  "v": 1,
  "id": "meeting-to-gnome",
  "name": "会議 → タスク",
  "description": "Google Meet の Gemini メモから自分の担当をカードにする。",
  "launchdLabel": "com.taisei.meeting-to-gnome",
  "schedule": "10分ごと（8時〜）。Gemini メモのメールが届いたときも起動",
  "prompts": [
    { "label": "skill: meeting-to-gnome", "role": "system", "path": "~/.agents/skills/meeting-to-gnome/SKILL.md" },
    { "label": "分類方針", "role": "system", "path": "~/.agents/skills/meeting-to-gnome/policy.md" },
    { "label": "判断役への指示", "role": "user", "path": "~/.claude/scheduled-tasks/meeting-to-gnome/lib/judge_prompt.md" },
    { "label": "権限", "role": "settings", "path": "~/.claude/scheduled-tasks/meeting-to-gnome/headless-settings.json" }
  ],
  "runs": "~/.claude/scheduled-tasks/meeting-to-gnome/state/runs-v1.jsonl",
  "log": "~/.claude/scheduled-tasks/meeting-to-gnome/state/run.log",
  "heartbeat": "~/.claude/scheduled-tasks/meeting-to-gnome/state/meta.json"
}
```

| Field | Required | Meaning |
|---|---|---|
| `v` | yes | `1`. |
| `id` | yes | Unique among the manifests. Run records and card timeline rows refer to the scheduler by it. |
| `name` | yes | Shown as is (owner-written, not localized). |
| `description` | no | One or two sentences. |
| `launchdLabel` | no | Gnome runs `launchctl print gui/<uid>/<label>` for loaded / running / last exit code. |
| `schedule` | no | Free text for people. Gnome never computes a next run. |
| `prompts[]` | no | In the order the model receives them. `role`: `system` (appended to the system prompt), `user` (the prompt), `settings` (permissions and tool settings, shown under 権限, not as a prompt). Gnome shows the text read-only. |
| `runs` | no | Run records (below). |
| `log` | no | A text log. Gnome shows its last lines. |
| `heartbeat` | no | A file whose modification time means "the scheduler last checked in". |

Paths: a leading `~/` is the home directory; a relative path is relative to the manifest's directory. Unknown fields
are ignored.

## Run record (version 1)

One JSON object per line, appended in time order, one line per run that did something or failed. A run with nothing to
do writes no line: "did it run" is answered by launchd and the heartbeat.

```json
{"v":1,"at":"2026-12-01T10:31:40+09:00","status":"ok","trigger":"schedule","summary":"『実証実験WG定例』から2件を更新","tasks":[{"id":"TB-13","title":"命題評価の検証の土台を仕上げてハジメさんと合意する","action":"updated","source":"実証実験WG定例"},{"id":"TB-3","title":"ベクトルDBについてリサーチする","action":"updated","source":"実証実験WG定例"}],"skipped":["正解データ生成のスキルを作る: 共有の場のため新規登録しない"],"costUsd":1.13}
```

| Field | Required | Meaning |
|---|---|---|
| `v` | yes | `1`. |
| `at` | yes | ISO 8601 with an offset. |
| `status` | yes | `ok` or `failed`. |
| `trigger` | no | `schedule`, `mail`, `manual`, or another word. |
| `summary` | yes | One line. |
| `tasks[]` | no | Board changes: `id` (`TB-n`), `title` (at the time; Gnome prefers the card's current title), `action` (`added`, `updated`, `completed`), `source` (what the change came from, e.g. the meeting title). |
| `skipped[]` | no | Candidates not registered, one `candidate: reason` line each. |
| `error` | no | Why a `failed` run failed. |
| `costUsd` | no | Model cost of the run. |

Gnome reads the last 500 lines, skips lines that are not valid version-1 records (and counts them), and shows the newest
first. Every `tasks[]` entry also appears on that card's timeline in the inspector as a read-only row
(「会議 → タスク が更新 · 12/1 10:31 · 実証実験WG定例」) that opens the run in the 定期実行 tab of Settings.
