# Gnome task board: design system and visual specification (v0.2.0)

Scope: visual/UI layer only (tokens, layout, components and states, icons, tag colour algorithm, app icon, UI strings). Data model / persistence / MCP are covered by other files (`01-domain-mcp.md`); only how the UI presents and edits them is described here.

Version: this file describes the reference app **v0.2.0**. Everything added or changed since v0.1 is marked "(v0.2.0)"; statements that stopped being true were deleted. v0.2.0 adds a card meta row (checklist progress, due), a parent crumb in the panel header, a description READ view with interactive checklist checkboxes, a due date/time row, a sub-issues section and an Activity timeline with a comment composer; it removes the boxed run rows from the panel properties (runs are now timeline rows). Colour tokens, fonts, window, sidebar, topbar, columns, modals, settings, run dialog, gate and toast are unchanged.

All CSS px are points in a native macOS app (1 CSS px = 1 pt). "Source" cites `docs/spec/reference/style.css` as `css:LINE` and `docs/spec/reference/app.js` as `js:LINE` (v0.2.0 line numbers; `app.js` L1-789 is the shared `core`, L791-2868 the app). `docs/spec/reference/artifact.html` embeds both verbatim: the `<style>` body is L9-481 (equal to `style.css`, which starts with one blank line), the markup is L482-526 (byte-identical to v0.1), the app script is the `<script type="module">` body from L529.

Icon files: `docs/spec/icons/` (36 files: 35 SVG + 1 PNG, index in section A.12; the 5 files added in v0.2.0 are marked there).

---

### Components Found

#### A.1 Colour tokens (every CSS variable)

Source: css:2-61. Light = `:root`. Dark = `@media (prefers-color-scheme: dark) :root:not([data-theme="light"])` AND `:root[data-theme="dark"]` (identical values). Theme pref `system | dark | light` sets/removes `data-theme` on `<html>` (js:2434).

IMPORTANT: only 12 tokens are redefined for dark. `--accent`, `--on-accent`, `--ring`, `--ok`, `--warn`, `--font`, `--mono` are NOT overridden, so they are identical in both themes.

| Token | Light | Dark | Role / where used |
|---|---|---|---|
| `--bg` | `#fcfcfd` | `#0f1011` | window/body background; detail panel bg; `.run-message` textarea bg; `.seg` track bg; `.tile` bg; `.gate` bg; code boxes (`.cmd pre`, `.code-pill`) bg; second input of the one `color-mix` in the CSS (read-only checked checkbox fill, see below) (v0.2.0) |
| `--sidebar` | `#f5f5f6` | `#0b0b0c` | sidebar bg; settings left tab column bg |
| `--card` | `#ffffff` | `#141516` | card bg; `.btn` bg; search input bg; `<select>` bg; picker button bg; link-row bg; int-list bg; `.sub-add` row, `.composer`, `.tl-card` bg (v0.2.0) |
| `--card-hover` | `#f4f4f6` | `#18191a` | hover bg for nav-item, btn, icon-btn, card, chip x, btn-link, picker option (hover and keyboard-active), set-tab; drop-target column bg (`.col.over`); `button.sub-row` hover (v0.2.0) |
| `--raised` | `#ffffff` | `#191a1b` | modal bg, picker list bg, toast bg; "selected" bg of nav-item.active / pressed tag item / set-tab.active / seg-item checked; switch track (off) |
| `--border` | `#e6e6e9` | `#23252a` | all hairlines: sidebar right edge, section rules, topbar bottom, card/btn/chip/search/select/link-row borders, panel-head bottom, panel-foot top, modal-head/foot rules, int-list border and row separators; `.fav-tile` bg; `.pi-mono` bg; nav-item.active inset ring; `.tl-card`, `.sub-add`, `.composer` borders; `.send:disabled` bg (v0.2.0) |
| `--border-strong` | `#d3d3d9` | `#34343a` | hover borders (btn, search, select, card, picker-btn, run-message); panel left edge; modal border; picker-list border; toast border; switch border; `.col.over` border; ring of active set-tab / checked seg-item / active picker-opt; `.composer:hover` border (v0.2.0) |
| `--text` | `#1b1b1f` | `#f7f8f8` | body text; hover/selected text; link-title; provider logos (`.pi` colour); `.panel-parent:hover`, unchecked checklist box `:hover` border, composer text (v0.2.0) |
| `--muted` | `#3f4247` | `#d0d6e0` | nav-item label colour; chip text; description text; set-tab/seg-item/tile label; int-status text; mono path text; gate paragraph; description read view text, `.tl-body` text (v0.2.0) |
| `--secondary` | `#6b6f76` | `#8a8f98` | icons in nav/ws-mark/icon-btn; counts; 12px meta text (card-id is tertiary, see below); select chevron; backlog/todo status icon; run-label; hint; fav-tile letter; pi-mono letter; `.meta-due`, `.sec-count`, `.tl-row` label, `.panel-parent`, checklist box border, done checklist item text (`.desc-task.done .desc-text`), `status-todo` icon in the `再開` row (v0.2.0) |
| `--tertiary` | `#9b9ea4` | `#62666d` | placeholders; search glyph; card id ("TB-12"); prop-icon (tag/link glyph in panel); run-hint (mono); neutral status dot (`.int-status::before` default); switch knob (off); `.meta-progress`, `.panel-sep`, `.sub-id`, `.tl-icon` / `.tl-dot` / `.tl-time`, `.desc-empty`, empty `.due-input`, sub-issue/comment placeholders, `.send:disabled` glyph (v0.2.0) |
| `--accent` | `#5e6ad2` | `#5e6ad2` | primary button bg/border; selected card border; `is-new` ring; pressed tag ring; btn-link text; picker check; checked tile border+ring; switch on; run-message focus border; agent icon inside panel-foot buttons; Done status circle (hardcoded `#5e6ad2` in the SVG, not via token); checked checklist box bg+border, `.send` bg, `border-color` of `.sub-add:focus-within` / `.composer:focus-within` (v0.2.0) |
| `--accent-hover` | `#4b57c0` | `#828fff` | primary button hover bg/border; btn-link hover text. NOTE dark hover is LIGHTER, light hover is DARKER; `.send:hover` bg (v0.2.0) |
| `--on-accent` | `#ffffff` | `#ffffff` | text on primary button; switch knob when on; send arrow glyph (v0.2.0) |
| `--danger` | `#cf222e` | `#f2555a` | `.btn.danger` text; `.btn.danger-solid` bg+border (text hardcoded `#fff`); run-error border+text; `tone-bad` dot; overdue due label on a card (`.meta-due.overdue`) and overdue `.due-input` text in the panel (`.prop-row.overdue .due-input`) (v0.2.0) |
| `--ok` | `#30a46c` | `#30a46c` | `tone-ok` status dot |
| `--warn` | `#f2c94c` | `#f2c94c` | In Progress status icon; `取得失敗` link error text; `tone-warn` dot |
| `--scrim` | `rgba(20,20,26,0.3)` | `rgba(0,0,0,0.55)` | modal scrim |
| `--ring` | `rgba(94,105,209,0.5)` | same | focus ring colour (see A.7); `.desc-view:focus-visible`, `.sub-add:focus-within`, `.composer:focus-within` (v0.2.0) |
| `--c` | per-element | per-element | set inline on `.dot` = `tagColor(tag)` |
| `--indent` | per-row | per-row | (v0.2.0) set inline on `.desc-task` (`--indent:N`, unitless indentation width, space = 1, tab = 4, capped at 12); `padding-left = --indent x 7px`. Not a theme token |

Fonts: `--font: Inter, -apple-system, BlinkMacSystemFont, "Hiragino Sans", "Hiragino Kaku Gothic ProN", "Segoe UI", system-ui, sans-serif`; `--mono: ui-monospace, "SF Mono", Menlo, Consolas, monospace`. Inter 400/500/600 is loaded from Google Fonts (`display=swap`). Japanese glyphs fall back (Inter has none): effectively Hiragino Sans on macOS. `color-scheme: light|dark` is set per theme (native controls/scrollbars follow). `-webkit-font-smoothing: antialiased`.

Hardcoded colours outside tokens: Done icon `#5e6ad2` + `#fff` check; `.btn.danger-solid` text `#fff`; picker-list shadow `rgba(0,0,0,0.28)`; provider logo colours (A.12); app icon colours (A.9); tag palette (A.8); (v0.2.0) the white `#fff` check glyph inside a checked checklist box (CSS data-URI SVG, `DERIVED-desc-checkbox-check.svg`).

`color-mix` (v0.2.0): the CSS uses it exactly once, `background-color: color-mix(in srgb, var(--accent) 60%, var(--bg))` (css:308), for a CHECKED checkbox inside a timeline card (`.tl-body .desc-task input:checked`, same value on `:hover`; its border becomes `transparent`). Resolved values: light `rgb(157,164,227)` = `#9da4e3`; dark `rgb(62,70,133)` = `#3e4685` (60% `--accent` `#5e6ad2` + 40% of `--bg` `#fcfcfd` / `#0f1011`, sRGB, rounded). Native: use these two precomputed colours (or mix 60/40 in sRGB). The editable description checkbox uses the plain accent instead.

Not set anywhere: no `::selection` colour, no custom scrollbars (macOS overlay scrollbars), no `backdrop-filter`, no gradients (except the Muse provider logo), no blur. (v0.2.0) The global `[hidden] { display: none !important }` (css:76) now matters: the due time input, due clear button, sub-issue add row and description edit/read swap rely on the `hidden` attribute.

#### A.2 Typography (every size/weight/line-height/tracking actually used)

Base (css:65-69): `font: 400 13px/1.45 var(--font)` on body; `button, input, select, textarea { font: inherit; color: inherit }` (so controls are 13px / 400 / lh 1.45 unless a class overrides weight). Line-height is UNITLESS 1.45, so computed line-height = font-size x 1.45 per element (13px -> 18.85px; 12px -> 17.4px; 11.5px -> 16.675px).

| Element (class) | size | weight | line-height | other | colour |
|---|---|---|---|---|---|
| body text, nav-item label (400!), tag-item label, topbar, link-title, int-status, toast, gate p, `.sub-title`, `.due-input` | 13px | 400 | 1.45 | | per element |
| `.ws` (workspace name "Gnome") | 13px | 600 | 1.45 | | text |
| `.btn`, `.select select`, `.picker-btn`, `.set-tab`, `.seg-item`, `.btn-link`, `.col-name`, `.crumb`, `.int-name` | 13px | 500 | 1.45 | | |
| `.nav-count`, `.count` | 12px | 400 | 1.45 | | secondary |
| `.card-id`, `.meta` (card meta items, tabular-nums), `.panel-id`, `.panel-parent`, `.panel-sep`, `.sec-count` (tabular-nums), `.sub-id`, `.tl-row`, `.tl-time` (tabular-nums), `.link-err`, `.run-label`, `.hint` (lh 1.6), `.int-detail`, `.err-list` | 12px | 400 | 1.45 (hint 1.6) | | secondary (card-id, `.meta-progress`, `.panel-sep`, `.sub-id`, `.tl-time` tertiary; `.meta-due` secondary, danger when overdue; `.panel-parent` secondary, `--text` on hover; link-err warn). `.run-time` was removed in v0.2.0 (run rows are timeline rows) |
| `.run-task` (task id next to dialog title) | 12px | 500 | 1.45 | margin-left 8 | secondary |
| `.chip` (tag/link chips), `.fav-tile` letter | 11.5px | 400 (fav-tile 600) | 1.45 (fav-tile 14px fixed) | | chip muted |
| `.card-title` | 13.5px | 500 | 1.4 | `overflow-wrap:anywhere` | text |
| `.run-error` | 12.5px | 400 | 1.45 | pre-wrap | danger |
| `.pi-mono` (provider monogram) | 10.5px | 600 | 1 | | secondary |
| `.modal-head h2` (modal and settings section title) | 15px | 600 | 1.45 | | text |
| `.field-title` in panel | 20px | 600 | 1.3 | letter-spacing -0.3px | text; placeholder tertiary |
| `.modal-form .field-title` (new issue) | 17px | 600 | 1.3 | letter-spacing -0.3px | |
| `.sec-head h3` (section titles `サブイシュー`, `アクティビティ`) (v0.2.0) | 13px | 600 | 1.45 | h3 margin 0 | text |
| `.field-desc` (the `#p-desc` textarea and, v0.2.0, the read view `.desc-view` incl. `.desc-text`), `.tl-body` (v0.2.0), `.composer textarea` (v0.2.0) | 13px | 400 | 1.55 | `.desc-view`, `.desc-text`, `.tl-body` are `white-space: pre-wrap; overflow-wrap: break-word` | muted (done checklist text and empty-description hint differ: secondary / tertiary; composer text `--text`); placeholders tertiary |
| `.run-message` | 13px | 400 | 1.55 | | text |
| mono: `.run-hint` 12px/1.4 (tertiary); `.paths` 12px/1.55 (muted); `.cmd pre`, `.code-pill` 12px/1.55; `.err-list code` 12px | 12px | 400 | per-row | `--mono` | |
| `.section h3` 13px/600 | | | | DEAD CSS (no markup uses `.section`). Do not confuse with the live `.sec-head h3` above | |

Dead CSS (never produced by markup): `.modal.wide`, `.modal-body`, `.section h3`, `.code`. Ignore.

Letter-spacing: only `-0.3px` on `.field-title`. No uppercase transforms, no text-decoration except `a.link-title:hover { underline }`.

Number formatting: timeline times (`.tl-time` on every timeline row, and at the top of comment cards; function `shortTime`, js:1542) use `toLocaleString('ja-JP', {month:'numeric', day:'numeric', hour:'2-digit', minute:'2-digit', hour12:false})`, verified output: `11/29 00:05`, `11/29 23:14`, `1/3 09:07` (month/day not zero-padded, hh:mm zero-padded, 24h, midnight is `00`). Swift: `DateFormatter` with `dateFormat = "M/d HH:mm"`, `locale = ja_JP`, local time zone. (v0.2.0) Due labels are a second, separate format (`dueLabel`, js:1398): `今日` / `明日` / `M/D` (current year) / `Y/M/D` (any other year), optionally followed by ` HH:MM`; month/day are not zero-padded, the time is the stored `HH:MM`. Examples (today = 2026-11-30): `今日`, `明日 09:00`, `12/3`, `11/2 14:30`, `2027/1/9`. Full form for aria-labels: `Y/M/D` or `Y/M/D HH:MM`.

#### A.3 Spacing, radii, borders, heights, shadows, z-index, motion

Control heights (px): `.btn` 28; `.icon-btn` 28x28; `.search` 28; `.select`/`select` 28; `.picker-btn` 28; `.picker-opt` min 28; `.mini-input` 28; `.prop-row` min 28; `.nav-item` 30; `.set-tab` 30; `.seg-item` 24 (seg track = 24+2*2 padding+2*1 border = 30); `.btn-link` 26; `.chip` 22; `.link-row` min 36 (4+28+4); `.col-head` 36; `.ws` 32; topbar/drag-strip/panel-head 44; `.switch` 34x20; `.tile` ~81 (8+40 img+4+18.85 label+8+2 border) x label-width+26. (v0.2.0) `.due-input` 28; `.sec-head` min 28; `.sub-row` min 32 (the add row: 2 border + 30 input); `.send` 28x28; `.tl-row` min 24 with a 16x20 icon cell; `.composer` min 42 (2 border + 6 + 28 textarea min + 6), textarea max 240 (so the composer maxes at 254); checklist box 14x14.

Radii: 3 (`.fav`), 4 (`.chip .x`, `.pi-mono`, checklist box (v0.2.0)), 6 (btn, icon-btn, nav-item, set-tab, seg-item, card, chip, input, select, link-row, picker-btn, picker-opt, code boxes, run-message, run-error, btn-link, `.sub-row`, `.desc-view` (v0.2.0)), 8 (`.col`, `.seg`, `.tile`, `.int-list`, `.picker-list`, `.toast`, `.tl-card`, `.composer` (v0.2.0)), 10 (`.modal`; also switch track radius 10 = pill), 50% (dot, switch knob, status circle, `.send`, `.tl-dot` (v0.2.0)).

Border widths: 1px everywhere (borders), 1.5px only for the select chevron strokes. Cards: border 1px `--border`.

Shadows/rings (box-shadow values; there is only ONE real drop shadow in the app):
- focus ring: `0 0 0 2px var(--ring)`
- `.card.is-new`: `0 0 0 2px var(--accent)` (2px solid accent halo OUTSIDE the 1px border)
- `.nav-item.active`: `inset 0 0 0 1px var(--border)`
- `.tag-item[aria-pressed=true]`: `inset 0 0 0 1px var(--accent)`
- `.picker-opt.active`: `inset 0 0 0 1px var(--border-strong)`
- (v0.2.0) `.sub-add:focus-within`, `.composer:focus-within`: border-color `--accent` + `0 0 0 2px var(--ring)` drawn on the WRAPPER (the inner `input` / `textarea` shows no ring of its own); `.desc-view:focus-visible`: `0 0 0 2px var(--ring)` (keyboard focus only).
- `.set-tab.active`: `inset 0 0 0 1px var(--border-strong)`
- `.seg-item[aria-checked=true]`: `0 0 0 1px var(--border-strong)` (outer 1px)
- `.tile[aria-checked=true]`: border accent + `0 0 0 1px var(--accent)` (visually 2px accent)
- `.picker-list` (provider dropdown): `0 8px 24px rgba(0,0,0,0.28)` (also while focused)
- `.toast`: `box-shadow:none`; `.modal`, `.panel`: NO shadow (separation = border-strong + scrim for modals; panel has no scrim)

z-index: `.picker-list` 5 (inside run modal); `.panel` 30; `.modal-scrim` 40; `.gate` 50; `.toast` 60.

Transitions/animations: exactly one: `.switch::after { transition: transform 0.12s }` (knob slide, default ease). No other transition, animation, keyframe, or `prefers-reduced-motion` handling. All hover/selected/focus changes are instant. Panel and modals appear/disappear instantly (no slide/fade). Toast appears/disappears instantly (auto-hide 3600 ms).

Cursor: `pointer` on button/card; `help` on `.link-err`; `not-allowed` on disabled `.btn`. No `user-select:none` anywhere (all text selectable). (v0.2.0) `text` on `.desc-view`; `pointer` on editable checklist boxes and on `#p-due-date`; `default` on the disabled `.send` and on the read-only checkboxes of timeline cards.

#### A.4 App layout

`.app`: CSS grid, `grid-template-columns: 232px minmax(0,1fr)`, one row filling the window (100dvh). body `overflow:hidden`. Window options (js:823, applied via host `window.setOptions`): `{ titleBarStyle: 'hiddenInset', dragHeight: 6, width: 1280, height: 800, minWidth: 720, minHeight: 480 }`.

Native mapping: `NSWindow` with `titlebarAppearsTransparent = true`, `titleVisibility = .hidden`, `styleMask.insert(.fullSizeContentView)` (traffic lights float over the sidebar's 44px drag strip), content min size 720x480, default 1280x800.

##### Sidebar (css:86-109), width 232 incl. 1px right border `--border`, bg `--sidebar`
Flex column, padding `0 8px 8px`. Children in order:
1. `.drag-strip`: height 44, `margin: 0 -8px` (full bleed), `app-region: drag`. This is where the traffic lights sit.
2. `.ws` (workspace row): height 32, padding `0 8px`, gap 8, weight 600. `.ws-mark` 18x18 svg (colour secondary) then text "Gnome". Not interactive.
3. `.nav`: margin-top 8, gap 2. Contains one `.nav-item.active` ("Issues", action `clear-filters`): height 30, padding `0 8`, gap 8, radius 6, label colour muted -> text when active. Icon 16x16 secondary; count `.nav-count` (12px secondary, `margin-left:auto`) = TOTAL task count (unfiltered). Item is ALWAYS in the `.active` state (static class). Clicking it clears tag filter AND search text.
4. `.side-section`: margin-top 12, padding-top 12, `border-top: 1px --border`, flex 1, `overflow-y:auto`. Border becomes transparent while `#tag-list` is empty. Contains tag items (one per distinct tag, case-insensitively merged), each is a `.nav-item.tag-item` with `aria-pressed`: dot 8px (tag colour) + `.chip-text` (truncating label) + `.nav-count` (number of tasks having the tag, over ALL tasks, not search-filtered). Pressed: bg `--raised`, text `--text`, inset 1px `--accent`. Hover: `--card-hover`. Order: count desc, then `localeCompare` on tag. Clicking toggles filter (single-select).
5. `.side-foot`: padding-top 8, `border-top: 1px --border` (always visible). One `.nav-item` "設定" with gear icon 16px; action `open-settings` (Cmd+, too).

##### Topbar (css:112-126), height 44, padding `0 16`, gap 8, `border-bottom: 1px --border`, `app-region: drag` (children `button, input, .chip` are `no-drag`; `.banner` is no-drag)
Order left to right: `.crumb` | `.banner` | spacer | search | (narrow-only settings icon-btn, hidden at >=720px) | `New issue` primary button.
- `.crumb` (gap 8, weight 500, min-width 0): empty unless a tag filter is active; then one `.chip` (max-width 160): dot + tag label + 16x16 x-button (aria "タグの絞り込みを解除"; margin-right -4).
- `.banner`: `display:none` when empty. Only used in browser mode (`ブラウザ表示` chip + `Macアプリとしてインストール` button). NOT needed natively.
- Search: `label.search-wrap` `flex: 0 1 240px; min-width:0; position:relative`. Glyph 14px at left 8, vertically centred, colour tertiary, `pointer-events:none`. Input: width 100%, height 28, padding `0 8px 0 28px`, border 1px `--border`, radius 6, bg `--card`, hover border `--border-strong`, placeholder "Search issues" (tertiary), focus: 2px ring. Live filtering on every keystroke. Esc in the field clears text and blurs.
- `New issue` button: `.btn.primary`, plus glyph 14px (stroke 1.7) + label, `data-status=todo`.
- Search input AND the New issue button are physically covered by the detail panel when it is open (panel is `position:fixed; top:0; right:0; bottom:0`, 520 wide).

##### Board (css:148-157)
`.board`: flex row, gap 10, padding `12px 16px 16px`, `overflow-x:auto; overflow-y:hidden`, fills remaining height (window height - 44).
`.col` (x4: backlog, todo, in_progress, done): `flex: 1 1 0; min-width: 232px`, flex column, `border: 1px solid transparent`, radius 8. `.col.over` (drag hover): bg `--card-hover`, border `--border-strong`.
`.col-head`: height 36, padding `0 4px 0 8px`, gap 8, content: status icon 14px | name (500) | count (12px secondary; = FILTERED count) | spacer | `+` icon-btn (28x28, 16px plus, aria "{Status}にissueを追加", creates in that status).
`.col-body`: flex 1, `overflow-y:auto`, flex column gap 8, padding `2px 4px 8px`. Cards sorted by `updatedAt` desc (string compare of ISO). No empty-state text, no column footer.
At default 1280 width: main = 1048, board content = 1016, column width = (1016-30)/4 = 246.5. Columns reach their 232 minimum when main < 232*4+30+32 = 990 (window < 1222 wide), below which the board scrolls horizontally. Horizontal scroll position is preserved across re-renders; per-column vertical scroll too.

##### Detail panel (css:194-327): right sheet over the board (NOT a split view)
`position:fixed; top:0; right:0; bottom:0; width:min(520px,100vw); z-index:30`, bg `--bg`, `border-left: 1px --border-strong`, no shadow, NO scrim; the board underneath stays interactive and visible (it is simply overlapped; the board does not reflow). Appears/disappears instantly.
- `.panel-head`: height 44, padding `0 12px 0 24px`, `border-bottom:1px --border`, drag region (buttons no-drag); left (v0.2.0): `.panel-crumb` (flex, centre, gap 6, `flex:1; min-width:0`) holding an optional parent link and then the task id; right: close icon-btn (x, aria "閉じる (Esc)"). The 44px height lines up with the topbar. The id `.panel-id` (12px secondary, `flex:none`, e.g. `TB-7`) never shrinks. The parent link (wrapper `#p-parent` is `display:contents`) exists only when the task has a `parent` that is still on the board: `button.panel-parent` with text `{parentId} {parentTitle}` (e.g. `TB-3 検索の改善`; 12px secondary, no padding/border/background, left aligned, one line, ellipsis, `flex: 0 1 auto; min-width: 0` so a long parent title shrinks first; hover colour `--text`; global focus ring; aria-label `親イシュー {id} {title}`) followed by the separator `.panel-sep` = the character `›` (U+203A, 12px tertiary, `aria-hidden`). Reads `TB-3 検索の改善 › TB-7`. Clicking the parent opens it in the same panel (identical to clicking its card).
- `.panel-body`: scroll, padding `20px 24px 24px`:
  1. title textarea `#p-title` (rows=1, auto-grow to scrollHeight, no border/bg/outline, padding `4px 0`, 20/600/-0.3px, placeholder "Issue title"). Commit on `change` (blur). Enter blurs (IME-aware). No focus ring (`box-shadow:none`).
  2. description (v0.2.0: two stacked elements, exactly one visible): the READ view `#p-desc-view` (`div.field-desc.desc-view`, tabindex 0, role group, aria "説明"; default state; renders checklist lines as real checkboxes, A.5) or, in edit mode, the `#p-desc` textarea (same box: margin-top 8, min-height 88, lh 1.55, muted, placeholder "説明を追加…", auto-grow, commit on blur). Click / Enter on the view switches to the textarea; blur / Esc switches back. State machine: 03 section G.
  3. `.props`: margin-top 16, border-top 1px, padding-top 12, grid gap 10:
     - status select (justify-self:start): `.select` 28 high; select padding `0 26px 0 30px`, border 1px, radius 6, bg card, weight 500; status icon absolutely at left 9 / top 7 (14px); chevron at right 10.
     - (v0.2.0) due row `#p-due-row` (`.prop-row`): prop-icon (16x28, calendar glyph, tertiary) + `input[type=date]#p-due-date.due-input` + `input[type=time]#p-due-time.due-input` (hidden while there is no due) + clear icon-btn `#p-due-clear` (x glyph, 28x28, aria "期限を外す", hidden while there is no due). `.due-input`: `flex:none`, height 28, padding `0 4px`, no border/background/outline/ring, 13px; `.empty` = tertiary text; the native calendar glyph is hidden and the whole date field is the click target (`cursor:pointer`, opens the native picker). Aria: "期限" (date), "期限の時刻" (time). Both inputs use `lang="ja"` (Japanese field order/format, 24-hour time; the exact placeholder text is the OS control's). States and entry rules: A.5 "Due row" and 03 section G.
     - tags row: `.prop-row` = prop-icon (16x28 tag glyph, tertiary) + `.tag-edit` (flex wrap gap 6, min-height 28) containing removable chips (dot + label + 16x16 x) then `.mini-input` (flex 1, min-width 96, h 28, padding `0 4px`, placeholder "タグを追加"). Enter or `,` (and full-width `、` via split) commits; splits on `[,、]`.
     - links: grid gap 6 of `.link-row`s, then a `.prop-row` with link glyph + `.mini-input` placeholder "URLを追加" (Enter commits; field cleared only on success).
     - (deleted in v0.2.0: the `.runs` grid of boxed run rows. Runs are now rows of the Activity timeline, below.)
  4. (v0.2.0) Sub-issues: `section.sec` (margin-top 24; no rule between it and `.props`). `.sec-head` (flex, centre, gap 8, min-height 28) = h3 `サブイシュー` (13/600) | `.sec-count` (12px secondary tabular-nums: `{done}/{total}` of the sub-issues, empty when there are none) | spacer | `+` icon-btn `#p-sub-open` (aria "サブイシューを追加", `margin-right:-6`, ui-plus glyph). Below: `.subs` (margin `4px -8px 0`: rows bleed 8px into the body padding) holding `ul#p-subs` (sub-issue rows) and the initially hidden add row `#p-sub-add`. Row anatomy: A.5 "Sub-issue row".
  5. (v0.2.0) Activity: `section.sec` (margin-top 24). `.sec-head` with h3 `アクティビティ` only; `ol.timeline#p-timeline` (margin `4px 0 0`, grid gap 2); then `.composer` (margin-top 12) = comment textarea + circular send button. Row/card anatomy: A.5 "Timeline" and "Composer".
- `.panel-foot` (`#p-foot`): padding `10px 24px`, `border-top:1px --border`, flex, `justify-content:flex-end`, gap 12, wrap. Normal: `[エージェントで実行 btn (agent glyph in accent colour)] spacer [Delete (btn.danger)]` (run button only when the host can run agents, i.e. file mode + childProcess). Confirm state replaces content with `削除しますか?` + group `[キャンセル] [削除する (btn.danger-solid)]` right-aligned.

Panel behaviour: opening a card blurs the active element (no focus ring left behind); Esc closes (after overlays/picker/description edit/composer/add row/confirm, see A.6); clicking blank board area (not a card, not under an overlay) closes; panel auto-closes if the task disappears (deleted externally). Field values are not overwritten while that field is focused (external-update safe). Selected card gets `.selected` (accent border). (v0.2.0) The body is one scrolling column (title, description, props, sub-issues, activity, composer); only head and foot are fixed. The panel DOM is built once per task id: switching tasks, closing and re-opening discard an unsent comment, an open sub-issue add row and description edit mode, while a board poll (same task) keeps all of them and re-renders only the read-only parts (description view when not editing, due row except a focused input, parent link, sub-issue list, timeline).

##### Modals (css:328-342)
`.modal-scrim`: fixed inset 0, z 40, flex, `justify-content:center; align-items:flex-start`, padding `12vh 16px 16px`, bg `--scrim`, `overflow-y:auto`. Click on the scrim itself (not the dialog) closes. `.modal`: `width:min(640px,100%)`, bg `--raised`, border 1px `--border-strong`, radius 10, `overflow:hidden`, no shadow.
- `.modal-head`: flex, space-between, padding `12px 12px 12px 20px`, `border-bottom:1px --border`; h2 15/600; close icon-btn.
- New issue (`modal`, aria "New issue"): `.modal-form` padding `16px 20px 0`, grid gap 8: title textarea (17px) + description textarea (min-height 72, margin-top 0). `.modal-foot`: flex, gap 8, padding `12px 16px 14px 20px`, `border-top:1px --border`, `margin-top:8px`: `[status select with icon]` spacer `[キャンセル] [Create issue (primary)]`. Title textarea auto-focused. Enter in title (no modifier) moves focus to description; Cmd/Ctrl+Enter creates. After create: modal closes and the new task's panel opens.
- Run dialog (css:343-388): scrim `padding-top:8vh`; `.modal.run` width `min(680px,100%)`, `overflow:visible` (so the provider dropdown can overflow). Head: `エージェントで実行` + `.run-task` (task id, 12/500 secondary, margin-left 8) + close. Body states (phase): `loading` (note "T3 Code に接続しています…", padding 32/20, secondary, centred, foot has only キャンセル), `ready`/`starting` (form), `error` (form if a catalog is cached, else error box + `再読み込み` primary). Form (`fieldset.run-form`, grid gap 14, padding `16px 20px 4px`, disabled while starting): `.run-message` textarea (height `clamp(120px, 28vh, 260px)`, padding `10px 12px`, border 1px, radius 6, bg `--bg`, vertical resize, lh 1.55, `spellcheck=false`; focus: border accent + ring) pre-filled with the ticket prompt; `.run-grid` 2 columns, gap `12px 16px`: [プロジェクト select, spans both columns, with mono `.run-hint` showing the project root path below] [プロバイダー custom picker] [モデル select] [per-model option selects (label `Effort` for effort/reasoningEffort/thought_level, else raw id; values オン/オフ for booleans; only options with >1 value)]. `.run-error`: margin `12px 20px 0`, padding `8px 10px`, border 1px danger, radius 6, danger text 12.5px, pre-wrap. Foot: spacer, キャンセル, primary `実行` (label `開始中…` and disabled while starting).
- Settings (css:389-425): `.settings-scrim` align-items center, padding 24. `.modal.settings`: grid `188px minmax(0,1fr)`, width `min(880px,100%)`, height `min(620px,100%)` (fixed 880x620 whenever the window allows; with 720x480 min window it shrinks to 672x432). Left `.set-side`: flex column gap 2, padding `16px 8px`, bg `--sidebar`, `border-right:1px --border`; tabs 一般 / 連携 / MCP (`.set-tab` 30 high, padding `0 10`, radius 6, 500, muted; hover card-hover+text; active raised+text+inset 1px border-strong). Right `.set-main`: `.modal-head` (h2 = current section title) + `.set-body` (scroll, padding `16px 20px 24px`, grid gap 4, `grid-auto-rows:max-content`).

##### Gate (css:433-436) and Toast (css:438-441)
Gate: fixed inset 0, z 50, bg `--bg`, centred card (`grid`, gap 12, centred text). Top 44px strip is a drag region. Content: optional `<p>` (muted) + primary button. Only used to request the host's full-access permission; native app can omit it (see Boundaries).
Toast: fixed, `left:50%; bottom:20px; translateX(-50%)`, z 60, `max-width: calc(100vw - 32px)`, padding `8px 14px`, border 1px `--border-strong`, radius 8, bg `--raised`, no shadow, 13px/400 text colour `--text`. Single instance (new text replaces old and restarts the 3600 ms timer). `role=status aria-live=polite`.

##### Responsive rules, and what they mean for this app
- `@media (max-width:719px)`: sidebar hidden, topbar settings icon-btn shown, crumb hidden, search flex 1, panel/modal full-width, settings modal full-screen with horizontal tab bar, etc. The native window has `minWidth: 720`, so this breakpoint is NEVER reached: do not implement the narrow layout. (The `only-narrow` settings button in the topbar is never visible.)
- `@media (max-width:519px)`: run dialog single column: unreachable (settings/run dialogs are capped by window width >= 720).
- `@media (pointer:coarse)` (44px min-heights; v0.2.0: its selector list gained `.sub-row` and `.send`): never applies on a Mac with a pointer. Ignore.
- Effective dialog sizing at the 720x480 minimum: settings = 672x432; panel 520 leaves 200px of board visible.

#### A.5 Components and states (exact)

Notation: `bg/bd/fg` = background/border/foreground. All borders 1px unless noted.

**Button `.btn`** (inline-flex, centre, gap 6, h 28, padding `0 10`, radius 6, weight 500, nowrap): rest bg card, bd border, fg text. hover: bg card-hover, bd border-strong. disabled: opacity 0.5 (hover colours still apply in CSS). focus-visible: 2px ring.
- `.btn.primary`: bg/bd accent, fg on-accent; hover bg/bd accent-hover.
- `.btn.danger`: fg danger (bg/bd as default; same hover as default).
- `.btn.danger-solid`: bg/bd danger, fg `#fff`; NO hover change (rule order keeps danger bg).
- `.btn-link`: h 26, padding `0 8`, no border, transparent, fg accent, weight 500; hover bg card-hover, fg accent-hover. Used only for "T3 Code で開く" on run rows of the Activity timeline (v0.2.0: was the panel run row).
- Min width 104 for `コピー` buttons (`.cmd-box .btn`, `.int-detail .btn`).
- `.panel-foot .btn svg { color: accent }`.

**Icon button `.icon-btn`** (28x28, radius 6, no border, transparent, fg secondary): hover bg card-hover, fg text. Glyph 14px (x) or 16px (plus, gear).

**Nav item `.nav-item`** (30 high, padding `0 8`, gap 8, radius 6, fg muted, left aligned, weight 400): hover bg card-hover fg text; `.active` bg raised, fg text, inset 1px border; icon fg secondary; `.nav-count` right aligned 12px secondary. `.tag-item[aria-pressed=true]`: bg raised, fg text, inset 1px accent (beats hover).

**Search input** (see topbar). **Select `.select`** (see panel): hover border border-strong. The native `<select>` popup is the OS menu. Status-select rows: icon + label (Backlog/Todo/In Progress/Done).

**Chips `.chip`** (inline-flex, gap 6, h 22, padding `0 8`, bd border, radius 6, 11.5px, fg muted, transparent bg, min-width 0, max-width 180, label truncates with ellipsis):
- tag chip: dot 8px (tag colour) + label (+ optional x button 16x16, radius 4, fg secondary, `margin-right:-4`; hover fg text bg card-hover).
- link chip (board card only): favicon 14x14 (or letter tile) + label (`linkLabel`: stored title else `host+path` truncated to 28 chars + `…`; `title` tooltip = label + newline + full URL). Not clickable (the whole card is the click target).
- crumb chip (max-width 160) and browser-mode chip.

**Dot `.dot`**: 8x8 circle, bg = tag colour. **Favicon `.fav`**: 14x14, radius 3, clipped; image 14x14 (scaled from 64px Google s2 PNG). `.fav.lg` 16x16 (in panel link rows). Fallback `.fav-tile`: bg `--border`, fg secondary, 11.5px/600, line-height 14px, centred; letter = first char of hostname with leading `www.` removed, uppercased, `?` if empty.

**Status icon `.si`** (14x14 svg, `flex:none`): colour classes `si-backlog`/`si-todo` = secondary, `si-in_progress` = warn, Done has hardcoded fills. Geometry in A.12.

**Card `.card`** (`<article>`, draggable, tabindex 0, role button): flex column gap 6, padding `10px 12px`, bd border, radius 6, bg card, pointer.
- hover: bg card-hover, bd border-strong.
- `.selected` (is the open task): bd accent (1px, no ring).
- `.is-new` (task added externally, e.g. by an agent via MCP; cleared after 6000 ms while the window is active, or when opened): `box-shadow: 0 0 0 2px accent`.
- `.dragging`: opacity 0.4 (set on next animation frame after dragstart).
- keyboard: Tab focuses (2px ring unless `is-new`), Enter/Space opens.
- Content: row1 `.card-id` (flex, **wrap** (v0.2.0), gap `2px 6px`, 12px, tertiary): `TB-n` + optional agent glyph (14px sparkle, secondary, tooltip `エージェント実行 N件`, shown when the task has at least one `run` item in its timeline; N = number of run items) + (v0.2.0) optional `.card-meta` (see "Card meta" below); row2 `.card-title` 13.5/500/1.4 (wraps anywhere, no line clamp); row3 `.chips` (flex wrap gap 6) = tag chips then link chips (omitted if none). Sub-issues are ordinary cards: no parent/child marker, indent or count appears on the board (v0.2.0).
- Derived height for one-line title with chips: 2 (bd) + 20 (pad) + 17.4 + 6 + 18.9 + 6 + 22 = 92.3pt; without chips 64.3pt. (v0.2.0) The meta row does not change this while it fits on the id row (row height is the 17.4pt text line; meta icons are 12pt); if the id, agent glyph and meta items do not fit the card width (206-220pt) the meta wraps to a second right-aligned line: +2 (row gap) +17.4 = +19.4pt.
- **Card meta `.card-meta` (v0.2.0)**: `display:flex; align-items:center; gap:10px; margin-left:auto` (right-aligned on the id row). It contains up to two items and is omitted entirely when both are absent. `.meta` item: `inline-flex`, centre, gap 4, `white-space:nowrap`, tabular-nums, 12px; its svg is forced to 12x12 (`flex:none`; the 14px width/height attributes are overridden, so 16-box strokes render at 1.4 x 12/16 = 1.05pt), glyph colour = item colour.
  - Checklist progress `.meta-progress` (tertiary): present when the description contains at least one checklist item (`core.checklistProgress`; items inside fenced code blocks do not count). Icon `ui-checklist.svg` (empty rounded box), or `ui-checklist-done.svg` (box with check) when `done === total`; text `{done}/{total}`, e.g. `2/5`. `role=img`, aria-label `チェックリスト {done}/{total}`.
  - Due `.meta-due` (secondary; `.overdue` = `--danger` for icon and text): present when the task has a due. Icon `ui-calendar.svg` + the label from `dueLabel` (formats in A.2 "Number formatting"). `role=img`, aria-label `期限 {full}`, or `期限切れ {full}` when overdue, `{full}` = `Y/M/D` or `Y/M/D HH:MM` (e.g. `2026/12/3 14:30`). Overdue = `core.isOverdue(task)`: status is not `done` AND the due end (a date-only due ends at `23:59` of that day, a due with a time ends at that minute, so a due at `14:30` is red from 14:31) is earlier than the current local `YYYY-MM-DDTHH:MM` (minute resolution, string comparison). A date-only due therefore turns red at 00:00 the next day; `done` tasks are never red.
  - Clock refresh: a label or overdue colour can change without any board change (midnight, the due minute passing). Every 1.5 s tick runs `refreshDueMarks()` (js:1450): it builds a signature `"{id} {label text} {overdue}"` for every task that has a due, compares it with the signature stored at the last `renderBoard`, and on a difference re-renders the board and syncs the panel (so `明日` becomes `今日`, and a due turns red, while the app stays open).
- Drag: payload = task id. Column highlights (`.col.over`) while hovering; drop on a column changes `status` only (no reorder inside a column; position is always `updatedAt` desc, and a status change bumps `updatedAt`, so the card lands at the TOP of the target column). Re-rendering and file polling are suspended during a drag. Dropping on the same column = no-op. Cancel (dragend) restores.

**Link row `.link-row`** (panel): flex, gap 8, min-height 36, padding `4px 4px 4px 10px`, bd border, radius 6, bg card. Content: `.fav.lg` 16px; `.link-title` (flex 1, truncating, fg text; `<a target=_blank rel=noopener>` ONLY if URL starts with `https://`, underline on hover; `http://` URLs render as non-clickable `<span>`; tooltip = full URL); optional `取得失敗` (12px, warn, `cursor:help`, tooltip = localized reason from ERROR_HELP, A.13); remove icon-btn (x, aria "リンクを削除").

**Run row (changed in v0.2.0)**: the boxed `.link-row.run-row` (and `.run-time`, `.runs`) no longer exist. A run is a row of the Activity timeline (see "Timeline" below): provider logo, `{provider name} / {model label}` (raw ids until the T3 catalog is cached), optional `T3 Code で開く` `.btn-link` (only if the run has a `t3code://` url and the host can run agents), time `M/d HH:mm`.

**Description read view `.desc-view` (v0.2.0)** (`#p-desc-view`): `div.field-desc.desc-view`, `role=group`, `tabindex=0`, aria "説明", `cursor:text`, radius 6, 13px/1.55 muted, `white-space:pre-wrap`, `overflow-wrap:break-word`, margin-top 8, min-height 88, padding `4px 0`; keyboard focus shows the 2px ring. Content = one row per source line (`core.descriptionLines`: split on `\n`, a trailing `\r` is dropped). NO Markdown is rendered: `#`, `**`, backticks and links appear literally.
- Plain line: `div.desc-line` with the escaped text; an empty line is a `<br>` (one blank line high).
- Checklist line: `^\s*([-*+]|\d{1,9}[.)])\s+\[( |x|X)\]` followed by whitespace or end of line (so `- [ ]`, `* [x]`, `+ [X]`, `1. [ ]`, `2) [x]`, any indentation). Lines inside a fenced block (opened by a line of 3+ backticks or tildes, closed by a line of the same character, at least as long, with nothing else on it; a backtick fence whose info string contains a backtick is not a fence) are always plain text. Row = `div.desc-task` (+ `.done` when checked): flex, `align-items:flex-start`, gap 8, `padding-left: calc(var(--indent,0) * 7px)` where `--indent` is the indentation width (space = 1, tab = 4) capped at 12 (max 84px); children = checkbox + `span.desc-text` (flex 1, min-width 0, pre-wrap; the marker and `[ ]` are not shown; text = rest of the line minus one leading whitespace). Done item: `.desc-text` colour `--secondary` (no strike-through).
- Checkbox: native `input[type=checkbox]` redrawn with `appearance:none`: 14x14, `margin:3px 0 0`, border 1.5px `--secondary`, radius 4, transparent bg, `cursor:pointer`; hover border `--text`; `:checked` border + bg `--accent` with a centred white 10x10 check (`DERIVED-desc-checkbox-check.svg`); aria-label = the item text, or `項目` if empty; global 2px focus ring.
- Empty description (`trim()` is empty): the view contains only `span.desc-empty` "説明を追加…" (tertiary) as its placeholder.
- Read-only variant: the same renderer (`descLinesHtml(text, true)`) fills timeline cards (`.tl-body`): rows carry no `data-line`, checkboxes are `disabled`, `cursor:default`, hover border `--secondary`, checked fill = the `color-mix` colour (A.1), border transparent.

**Due row `#p-due-row` states (v0.2.0)**: (1) no due: date field shows the OS empty placeholder in `--tertiary` (`.empty`), time input and clear button are `hidden`; (2) date only (stored `2026-12-03`): date shown in `--text`, the time input appears EMPTY (tertiary placeholder), clear button appears; (3) date + time (stored `2026-12-03T14:30`): both filled; (4) overdue (`core.isOverdue`, same rule as the card): `#p-due-row.overdue` makes BOTH inputs `--danger`, including the empty time placeholder (`.prop-row.overdue .due-input` out-specifies `.due-input.empty`). A focused input keeps its value during syncs (`setInputValue` skips the focused element) and has no ring of its own. How a date, a date-time and "no due" are entered: 03 section G.

**Sub-issue row `.sub-row` (v0.2.0)**: `li > button.sub-row`: flex, centre, gap 10, width 100%, min-height 32, padding `0 8`, no border, radius 6, transparent, left aligned; hover bg `--card-hover`. Content: status icon (14px, `STATUS_ICON[status]`) | `.sub-title` (flex 1, one line, ellipsis) | `.sub-id` (12px tertiary, `TB-n`). aria-label `{title}, {id}, {status label}` (English status label). Click opens that task in the panel. The `ul` sits in `.subs` (margin `4px -8px 0`), so row text aligns with the 24px body gutter and the hover plate extends 8px beyond it. Order = the order of those tasks in `board.tasks` (file/creation order, NOT `updatedAt`). Count `.sec-count`: `{done}/{total}` (done = status `done`), `role=img`, aria `完了 {done} / {total}`, empty when there are no sub-issues.
- Add row `.sub-row.sub-add#p-sub-add` (a `div`, hidden until `+` is pressed): margin-top 4, padding `0 7` (+1px border = 8), 1px `--border`, bg `--card`, radius 6, min-height 32; content = Todo status icon (14px) + `input#p-sub-input` (flex 1, height 30, no border/bg/ring, placeholder `タイトル` tertiary, aria `サブイシューのタイトル`, autocomplete off). `:focus-within`: border `--accent` + 2px ring on the row.

**Timeline `ol.timeline` (v0.2.0)** (`#p-timeline`; `list-style:none`, margin `4px 0 0`, grid gap 2). Items are `li.tl-item.tl-{kind}` in this order: a synthetic `created` row (always first; time = `createdAt`), then `task.timeline` in stored order (sorted by `at` ascending, ties in recorded order; newest at the bottom, next to the composer). An item has an optional row and an optional card:
- Row `.tl-row`: flex, centre, gap 8, min-height 24, 12px `--secondary`; children `.tl-icon` (grid, centred, 16x20, `--tertiary`) | `.tl-label` (flex 1, min-width 0, one line, ellipsis) | optional action | `time.tl-time` (12px tertiary tabular-nums, `M/d HH:mm`, `datetime` = ISO string). A run row that shows the 26pt `.btn-link` is 26pt high instead of 24.
- Card `.tl-card`: margin `4px 0 8px`, padding `10px 12px`, border 1px `--border`, radius 8, bg `--card`. For a comment, `time.tl-time` sits on top as a block (margin-bottom 4). `.tl-body`: lh 1.55, muted, pre-wrap, rendered with the read-only line renderer (so a comment or completion report can contain disabled checklist checkboxes and plain text lines).

| kind | row icon | label | extra |
|---|---|---|---|
| `created` (synthetic, not stored) | `.tl-dot` (6x6 circle, `--tertiary`, CSS) | `作成` | none |
| `run` | provider logo (`.pi` 16x16, monogram tile if unknown) | `{provider name} / {model label}` (raw ids until the catalog is cached; tooltip = same) | `T3 Code で開く` `.btn-link` between label and time, only if `run.url` is set and the host can run agents |
| `completed` | Done status icon (14px, fixed colours) | `完了` | card with the report under the row (no time in the card) only when `report` is non-empty |
| `reopened` | Todo status icon (14px, `--secondary`) | `再開` | none |
| `comment` | none: NO row | none | card only, time on top |

The app writes `completed` (empty report) / `reopened` whenever a status change crosses `done` (status select, drag; `core.updateTask` -> `moveToStatus`), `run` when an agent run starts, and `comment` from the composer. Reports come from agents (MCP `complete_task`), the UI has no field for them.

**Composer `.composer` (v0.2.0)**: flex, `align-items:flex-end`, gap 8, margin-top 12, padding `6px 6px 6px 12px`, border 1px `--border`, radius 8, bg `--card`; hover border `--border-strong`; `:focus-within` border `--accent` + 2px ring. Children: `textarea#p-comment` (rows 1, placeholder `コメントを残す…`, aria `コメント`, min-height 28, max-height 240, padding `4px 0`, lh 1.55, `resize:none`, `overflow-y:auto`, no border/bg/ring; auto-grows to its content height, then scrolls at 240) and `button.send#p-comment-send` (28x28 circle, bg `--accent`, glyph `--on-accent`, `ui-send.svg` 14px, aria `コメントを送信`; hover bg `--accent-hover`). The send button is `disabled` whenever the textarea is empty or whitespace-only (initially too): bg `--border`, glyph `--tertiary`, `cursor:default`, and it stays that colour on hover (`.send:disabled` comes later in the file). Behaviour: 03 section G.

**Provider logo `.pi`**: 16x16 box (inline-grid, centred, `color:--text`); svg forced 16x16. Missing logo -> `.pi-mono` tile: 16x16, radius 4, bg `--border`, fg secondary, 10.5/600, lh 1, glyph = first Unicode scalar of provider name, trimmed, uppercased (`?` if empty).

**Custom provider picker** (run dialog): `.picker-btn` (flex, gap 8, w 100%, h 28, padding `0 26px 0 8px`, bd border, radius 6, bg card, weight 500, left aligned; hover bd border-strong; chevron at right 10 as in select; disabled dims logo to 0.5) showing logo + name. Opens `.picker-list` (absolute, `top: calc(100% + 4px)`, full width of the button, padding 4, `max-height: min(260px, 50vh)`, scroll, bd border-strong, radius 8, bg raised, shadow `0 8px 24px rgba(0,0,0,.28)`). `.picker-opt`: flex gap 8, min-height 28, padding `0 8`, radius 6; hover OR keyboard-active: bg card-hover; active additionally inset 1px border-strong; selected option shows 14px check in accent at the right (after the flex name). Keyboard: Up/Down on the button opens; in list Up/Down/Home/End move, Enter/Space picks, Tab closes, Esc closes picker only; click outside closes (no refocus); picking refocuses the button. `aria-selected` = current provider.

**Segmented control `.seg`** (role radiogroup; `justify-self:end`): inline-flex, padding 2, gap 2, bd border, radius 8, bg `--bg`. `.seg-item`: h 24, padding `0 12`, radius 6, no border, fg muted, weight 500. `[aria-checked=true]`: bg raised, fg text, `0 0 0 1px border-strong`. Theme items: システム / ダーク / ライト.

**Tiles `.tiles/.tile`** (app icon chooser; role radiogroup; justify end; gap 8): `.tile`: grid, centre, gap 4, padding `8px 12px`, bd border, radius 8, bg `--bg`, fg muted; contents = 40x40 `<img>` of the drawn app icon + label (ダーク / ライト). `[aria-checked=true]`: bd accent + `0 0 0 1px accent`, fg text.

**Switch `.switch`** (role switch): 34x20, radius 10, bd 1px border-strong, bg raised; knob 14x14 circle at (2,2) inside the padding box, tertiary; on: bg+bd accent, knob on-accent, translateX(14px); knob transition `transform 0.12s`. (`aria-label` "MCP".)

**Integration list `.int-list`** (bd border, radius 8, clip, bg card) of `.int-row` (grid `minmax(0,1fr) auto`, gap `4px 12px`, align centre, padding `10px 12px`; rows separated by 1px border-top): name (`.int-name` 500) | status (`.int-status`: flex, gap 8, justify end, wrap, fg muted, with an 8px leading dot: default tertiary, `tone-ok` green, `tone-warn` yellow, `tone-bad` red, `tone-muted` = default) | optional `.int-detail` row (spans both columns, flex wrap gap 8, 12px secondary). For the theme/app-icon rows the second column is the `.seg`/`.tiles` directly (no status dot). `.row-actions` (flex, gap 12, margin-top 10, wrap) holds `リンク情報を再取得`. `.err-list` (margin-top 10, grid gap 4, 12px secondary) lists `<code>{code}</code> ×{n} {help}`. `.paths` (grid gap 4, mono 12/1.55 muted; margin-top 12 inside settings). `.cmd` (margin-top 10) = `.cmd-box` (flex gap 8, align start): `<pre>` (flex 1, padding `8px 10px`, bd border, radius 6, bg `--bg`, mono 12/1.55, pre-wrap, break anywhere) + `コピー` button (min-width 104; text turns to `コピーしました` or `コピーできません` for 1500 ms). `.code-pill` = same box as the `<pre>`, used for the `gh auth login` / `brew install gh` hint.

**Hint `.hint`**: 12px/1.6 secondary (only `Macアプリで利用できます` in non-file mode).

**Focus ring** (css:79-82): all `button, input, textarea, select, a, [tabindex]` get `outline:none; box-shadow: 0 0 0 2px var(--ring)` on `:focus-visible` (a 2pt ring drawn outside the control's border box, colour `rgba(94,105,209,0.5)` in both themes). Exceptions: `.field-title`, `.field-desc` (the textarea), `.mini-input` (no ring); (v0.2.0) `.due-input`, `.sub-add input` and `.composer textarea` have no ring of their own (the wrappers `.sub-add` / `.composer` show the accent border + ring through `:focus-within`), while the read view `.desc-view` DOES show the ring (its own later rule re-enables it); `.run-message` (border turns accent AND ring); `.picker-list` (keeps its drop shadow). Elements that define their own box-shadow later in the file (`.nav-item.active`, `.tag-item[aria-pressed=true]`, `.set-tab.active`, `.seg-item[aria-checked=true]`, `.tile[aria-checked=true]`, `.card.is-new`) keep their own shadow instead of the ring when focused (equal specificity, later rule wins). On macOS use the system focus ring where convenient; strict parity is low value.

**Selected/active summary table**

| Control | State attr | Look |
|---|---|---|
| Issues nav | `.active` (constant) | bg raised, fg text, inset 1px border |
| Tag filter | `aria-pressed=true` | bg raised, fg text, inset 1px accent |
| Settings tab | `.active` + `aria-current=page` | bg raised, fg text, inset 1px border-strong |
| Segmented | `aria-checked=true` | bg raised, fg text, outer 1px border-strong |
| Tile | `aria-checked=true` | bd accent, 1px accent halo, fg text |
| Switch | `aria-checked=true` | accent track, white knob right |
| Card | `.selected` | bd accent |
| Card | `.is-new` | 2px accent halo |
| Card | `.dragging` | opacity 0.4 |
| Column | `.over` | bg card-hover, bd border-strong |
| Picker option | `.active` | bg card-hover, inset 1px border-strong |
| Card meta due | `.meta-due.overdue` (v0.2.0) | icon + text `--danger` |
| Due row | `#p-due-row.overdue` (v0.2.0) | both inputs `--danger` text |
| Checklist checkbox | `:checked` (v0.2.0) | border+bg accent, white check (read-only in timeline: 60% accent mix) |
| Send button | `:disabled` (v0.2.0) | bg border, glyph tertiary, no hover change |
| Composer, sub-issue add row | `:focus-within` (v0.2.0) | border accent + 2px ring |
| Description view | `:focus-visible` (v0.2.0) | 2px ring |

#### A.6 Interaction / keyboard summary (affects component behaviour)

- Global keys (ignored while typing in input/textarea/select, with modifier keys, or while an overlay is open): `c` opens New issue (status Todo); `/` focuses search. `Cmd+,` (or Ctrl+,) opens Settings anywhere (also menu item `設定…`).
- `Esc` priority (v0.2.0): provider picker -> top overlay -> description edit mode (saves, returns to the read view and focuses it) -> comment composer that has focus and non-blank text (only blurs it) -> open sub-issue add row (clears and closes it, focuses its `+` button) -> delete confirmation -> detail panel -> (if focus is in search) clear search + blur. `Esc` does nothing while an IME is composing. An empty or unfocused composer does not intercept `Esc`.
- `Cmd/Ctrl+Enter` submits New issue / Run dialog and (v0.2.0) sends the comment while the composer has focus. (v0.2.0) `Enter` with no modifier: in the description read view (when the view itself is focused) it enters edit mode; in the sub-issue add input it adds the sub-issue; in the comment composer it inserts a newline (as does Shift+Enter) and only Cmd/Ctrl+Enter sends. IME composition is respected everywhere (`isComposing || keyCode 229`): none of these Enter/Esc shortcuts fire while composing.
- App menu set by the web app: standard `editMenu` role + a `Gnome` submenu containing `設定…` (`CmdOrCtrl+,`).
- Dock: badge text = number of tasks added externally while the window was not active (cleared when the window becomes active/visible); Dock icon = drawn app icon (dark/light variant).
- Notification when an agent calls `notify`: if window inactive and permission granted -> native notification with body only (no title); else in-app toast.
- Polling: board file and notifications file stat every 1500 ms; (v0.2.0) the same tick also runs `refreshDueMarks()` (card due labels and overdue colours follow the clock, see A.5).

#### A.7 Worked layout at the default window (1280x800)

Sidebar 0-232 (rule at x=231). Traffic-light strip y 0-44. `Gnome` row y 44-76 (icon x 16-34, text x 42). Issues item y 84-114. Tag section rule at y ~126, tag items every 32pt (30 + gap 2) from y ~139. Settings item bottom-pinned (item height 30, 8pt bottom padding, 8pt top padding + rule). Topbar y 0-44 (x 232-1280): New issue button right edge x = 1264; search box 240 wide to its left (gap 8). Board y 44-800, padding top 12 -> column top y=56; column header 36 high; first card y = 56+1(border)+36+2 = 95.

#### A.8 Tag colour algorithm (exact)

```
TAG_COLORS = ['#e5484d','#f76b15','#f2c94c','#30a46c','#12a594','#3e63dd','#8e4ec6','#d6409f']
h = 0 (uint32)
for each Unicode code point ch of tag.toLowerCase():   // JS `for..of` iterates code points
    h = (h * 31 + codePoint(ch)) >>> 0                  // wraps modulo 2^32
color = TAG_COLORS[h % 8]
```
Swift: `var h: UInt32 = 0; for s in tag.lowercased().unicodeScalars { h = h &* 31 &+ s.value }; palette[Int(h % 8)]`. (`h*31` stays below 2^53 in JS so the `>>>0` is exactly mod 2^32 = Swift wrapping arithmetic.)

Test vectors (computed with the original code): `design`=2959720894 -> idx 6 `#8e4ec6`; `search`=3388630440 -> 0 `#e5484d`; `bug`/`Bug`/`BUG`=97908 -> 4 `#12a594`; `board`=93908710 -> 6 `#8e4ec6`; `docs`=3088955 -> 3 `#30a46c`; `mcp`=107930 -> 2 `#f2c94c`; `links`=102977465 -> 1 `#f76b15`; `feature`=3315759862 -> 6 `#8e4ec6`; `バグ`=399840 -> 0 `#e5484d`; `設計`=1131899 -> 3 `#30a46c`; `😀`=128512 -> 0 `#e5484d`; `a`=97 -> 1; `ß`=223 -> 7 `#d6409f`; empty string -> h 0 -> `#e5484d`; `mcp ` (trailing space) 3345862 -> 6.
Case-insensitivity comes from `toLowerCase()` before hashing, so `Bug` and `bug` share colour. Caveat: JS `toLowerCase()` applies the Final_Sigma rule (`'ΑΣ'` -> `'ας'`, U+03C2) and the special `İ` -> `i̇` (2 scalars); Swift `String.lowercased()` maps per scalar and may produce U+03C3 for a word-final capital sigma. Only matters for Greek tags; handle if exact parity is wanted. The sidebar dot, crumb chip dot, card tag chips and panel tag chips all use this same colour. The swatches are fixed (not theme-dependent): Radix-like 9-step colours except `#f2c94c` (= `--warn`).

#### A.9 App icon (`drawIcon`, js:2375-2411)

256x256 canvas, exported as PNG data URL (also shown at 40x40 in the settings tiles and set as Dock icon). Geometry (px on the 256 canvas):
1. Tile: rounded rect x=16,y=16,w=224,h=224, corner radius 54 (arcTo, equivalent to a circular-corner rounded rect), fill `bg`, then `lineWidth 3` stroke `border` (stroke centred on the path, so 1.5 in/1.5 out). No shadow, no gradient, no gloss. Outer margin 16 on each side (tile = 87.5% of canvas).
2. Three bars, each a rounded rect radius 10, no stroke: `(x=60,y=70,w=38,h=116)` accent, `(109,70,38,78)` bars colour, `(158,70,38,96)` bars colour.
The bars are the workspace mark (`ws-mark.svg`: bars x=2,7,12 w=4 y=3 h=12/8/10 rx=1 in an 18 box) scaled by about 9.75 and centred at (128,128); left bar is the accent colour, i.e. the first column.

| Variant | bg | border | accent bar | other bars |
|---|---|---|---|---|
| `dark` (default) | `#0f1011` | `#34343a` | `#5e6ad2` | `#62666d` |
| `light` | `#f7f8f8` | `#d3d3d9` | `#5e6ad2` | `#a6aab1` |

Derived SVGs: `icons/DERIVED-app-icon-dark.svg`, `icons/DERIVED-app-icon-light.svg` (256 viewBox; rect rx=54 stroke 3; bars rx=10). Preference key `gnome-icon` (`dark` default unless the stored value is exactly `light`); applied at boot and on change. The repo's `assets/icon.svg` (indigo `#4f46e5` rounded square rx 14/64 with a white "G") is a DIFFERENT placeholder and does not match this design; the native app icon should follow `drawIcon`. Note the tile is not on Apple's 824/1024 grid (it is 224/256), so for an `.icns` either keep these proportions or re-grid deliberately.

#### A.10 Favicon / link-kind icons

There are NO per-kind (GitHub/Notion/Slack) icons. `kind` (`github|notion|slack|web`) only selects the title resolver. Link chips and link rows show the site favicon: fetched once per host via `https://www.google.com/s2/favicons?domain={host}&sz=64` (curl | base64), validated with `^data:image/png;base64,[A-Za-z0-9+/=]{16,100000}$`, host must match `^[a-z0-9.-]+$`, attempted once per session per host, cached on disk as `~/.taskboard/favicons.json` = `{ "<host>": "data:image/png;base64,..." }` (so the native app can share this file). Until loaded, or on failure, the letter tile fallback shows (A.5). Generic link glyph `ui-link.svg` is only the leading icon of the "URLを追加" input row.

#### A.11 Window / chrome specifics (macOS-native translation hints)

- Draggable regions: sidebar top 44px strip (full bleed), the whole topbar except buttons/inputs/chips (and the banner), the panel-head except buttons, the gate's top 44px. Everything else is not draggable. `dragHeight: 6` is a host option (probably a thin always-draggable strip at the very top of the window); semantics not visible in the source.
- Traffic lights: `hiddenInset` places them inside the sidebar's 44px strip at the top-left; `.ws` row starts at y=44 so nothing overlaps them. At the top-right the topbar/panel-head leave no extra reserved space.
- No native toolbar, no title text, no vibrancy (opaque backgrounds, no `NSVisualEffectView`).
- Text scale: nothing uses `rem`; all fixed px. Implement fixed point sizes (do not use Dynamic Type).

#### A.12 Icon inventory (files in `docs/spec/icons/`)

All files are the exact source SVG strings from `app.js` / `artifact.html` with only `xmlns="http://www.w3.org/2000/svg"` added so they open standalone (exception: the `DERIVED-` files, which are derived from CSS and carry an explanatory comment). `currentColor` = icon colour comes from the surrounding element's `color`. All stroke widths are in viewBox units; "px@size" is the real rendered stroke thickness (width x size/viewBox). (v0.2.0) Not SVG: the timeline `created` dot is a 6x6 CSS circle (`.tl-dot`, `--tertiary`), and the panel crumb separator is the text glyph `›`.

| File | Where used | width/height -> viewBox | fill / stroke | stroke px@size | colour (context) | SF Symbol equivalent |
|---|---|---|---|---|---|---|
| `ws-mark.svg` | sidebar workspace mark | 18 -> 0 0 18 18 | fill currentColor; 3 rects x=2/7/12 y=3 w=4 h=12/8/10 rx=1 | n/a | secondary | CUSTOM (draw as 3 rounded rects) |
| `nav-issues.svg` | "Issues" nav item | 16 -> 0 0 16 16 | stroke 1.5, round caps; path `M3 4.5h10M3 8h10M3 11.5h6` | 1.5 | secondary | close: `text.alignleft` / `line.3.horizontal`; exact = CUSTOM (lines 10,10,6 long) |
| `settings-gear.svg` (and identical `settings-gear-narrow-topbar.svg`) | sidebar footer, narrow topbar | 16 -> 0 0 24 24 | stroke 1.7, round cap+join; Lucide "settings" cog + circle r3 | 1.13 | secondary | `gearshape` (approx; keep custom for exact) |
| `search.svg` | search field | 14 -> 0 0 16 16 | stroke 1.5, round cap; circle c(7,7) r4.5 + `M10.5 10.5L14 14` | 1.31 | tertiary | `magnifyingglass` |
| `plus-new-issue-btn.svg` | New issue button | 14 -> 0 0 16 16 | stroke 1.7, round cap; `M8 3v10M3 8h10` | 1.49 | on-accent | `plus` |
| `ui-plus.svg` | column header add button | 16 -> 0 0 16 16 | stroke 1.6, round | 1.6 | secondary (icon-btn) | `plus`; (v0.2.0) also the `+` of the sub-issues section header (`#p-sub-open`) |
| `ui-x.svg` | close buttons, chip remove, clear tag | 14 -> 0 0 16 16 | stroke 1.6, round; `M4 4l8 8M12 4l-8 8` | 1.4 | secondary | `xmark`; (v0.2.0) also the due clear button |
| `ui-tag.svg` | panel tag row | 14 -> 0 0 16 16 | stroke 1.4, round cap+join; tag outline + dot circle r.8 fill currentColor | 1.23 | tertiary | `tag` |
| `ui-link.svg` | panel link input row | 14 -> 0 0 16 16 | stroke 1.4, round; two arc paths | 1.23 | tertiary | `link` |
| `ui-agent.svg` | card agent marker, "エージェントで実行" button | 14 -> 0 0 16 16 | stroke 1.4, round join, fill none; 4-point star `M8 2.2l1.5 3.9 3.9 1.5-3.9 1.5L8 13l-1.5-3.9L2.6 7.6l3.9-1.5z` | 1.23 | secondary (card), accent (panel btn) | `sparkle` (close; outline variant not identical) |
| `ui-check.svg` | picker selected option | 14 -> 0 0 16 16 | stroke 1.6, round cap+join; `M3.5 8.5l3 3 6-6.5` | 1.4 | accent | `checkmark` |
| `ui-calendar.svg` (v0.2.0) | card meta due item (rendered 12), panel due row prop-icon (14) | 14 -> 0 0 16 16 | stroke 1.4, round cap+join, fill none; `<rect x=2.5 y=3.5 width=11 height=10 rx=2>` + path `M2.5 6.7h11M5.7 2v2.5M10.3 2v2.5` | 1.23 @14, 1.05 @12 | card: secondary (overdue: danger); panel: tertiary | `calendar` (close; exact = CUSTOM: binder ticks at x 5.7 / 10.3, header rule at y 6.7) |
| `ui-send.svg` (v0.2.0) | comment send button | 14 -> 0 0 16 16 | stroke 1.8, round cap+join; up arrow `M8 13V3M3.5 7.5L8 3l4.5 4.5` | 1.58 | on-accent (disabled: tertiary) | `arrow.up` |
| `ui-checklist.svg` (v0.2.0) | card meta progress, not all done (rendered 12) | 14 -> 0 0 16 16 | stroke 1.4, round cap+join, fill none; `<rect x=2.5 y=2.5 width=11 height=11 rx=3>` | 1.23 @14, 1.05 @12 | tertiary | `square` (close; corner radius 3/16 of the box = CUSTOM) |
| `ui-checklist-done.svg` (v0.2.0) | card meta progress, all done (rendered 12) | 14 -> 0 0 16 16 | same rect + check path `M5.5 8.2l1.9 1.9 3.2-3.8` (stroke 1.4, round) | 1.23 @14, 1.05 @12 | tertiary | `checkmark.square` |
| `DERIVED-desc-checkbox-check.svg` (v0.2.0) | checked checklist checkbox (CSS data URI background, `center / 10px`) | 10 -> 0 0 10 10 | stroke `#fff` 1.6, round cap+join, fill none; `M2 5.2l2.1 2.1L8 2.9` | 1.6 | fixed white | `checkmark` (custom 10pt path) |
| `status-backlog.svg` | Backlog column/status | 14 -> 0 0 14 14 | circle c(7,7) r5.75, fill none, stroke 1.5, `stroke-dasharray="1.7 1.9"` (butt caps, ~10 dashes, start at 3 o'clock) | 1.5 | secondary | `circle.dashed` (close; dash pattern differs) / CUSTOM |
| `status-todo.svg` | Todo | 14 -> 0 0 14 14 | circle r5.75 stroke 1.5, fill none | 1.5 | secondary | `circle` (ring weight differs); (v0.2.0) also leading icon of the sub-issue add row and of the `再開` timeline row (and the todo status icon in sub-issue rows) |
| `status-in_progress.svg` | In Progress | 14 -> 0 0 14 14 | circle r5.75 stroke 1.5 + inner right half-disc `M7 3.75a3.25 3.25 0 0 1 0 6.5z` fill currentColor | 1.5 | warn `#f2c94c` | CUSTOM (SF `circle.righthalf.filled` fills the full radius, not r3.25) |
| `status-done.svg` | Done | 14 -> 0 0 14 14 | filled circle r7 `#5e6ad2` + check `M4.2 7.3l2 2 3.6-4.2` stroke `#fff` 1.5 round | 1.5 | fixed colours | `checkmark.circle.fill` (colour override) / CUSTOM; (v0.2.0) also `完了` timeline row icon and the done status icon in sub-issue rows |
| `DERIVED-select-chevron.svg` | select + picker-btn chevron (CSS-drawn) | 10 viewBox | derived: 7pt wide x 3.5pt tall "v", stroke 1.5, colour secondary, 10pt from right edge | 1.5 | secondary | `chevron.down` |

Provider logos (`PROVIDER_ICONS`, js:887-899; rendered in `.pi` 16x16 with svg forced to 16x16; source SVGs have NO width/height, only viewBox):

| File | key | viewBox | fill | notes |
|---|---|---|---|---|
| `provider-codex.svg` | `codex` | `100 100 411 411` | currentColor | evenodd path (OpenAI knot) |
| `provider-claudeAgent.svg` | `claudeAgent` | `0 0 256 257` | `#d97757` | fixed colour |
| `provider-antigravity.svg` (+ `provider-antigravity.png` extracted 64x64 RGBA) | `antigravity` | `0 0 128 128` | raster | `<image href="data:image/png;base64,...">` 128x128 |
| `provider-grok.svg` | `grok` | `0 0 24 24` | currentColor | 2 paths |
| `provider-cursor.svg` | `cursor` | `0 0 466.73 532.09` | currentColor | |
| `provider-opencode.svg` | `opencode` | `0 0 32 40` | currentColor | inner square at fill-opacity .2 |
| `provider-fx.svg` | `fx` | `166.241 0 155.861 156` | currentColor | |
| `provider-kiro.svg` | `kiro` | `0 0 1200 1200` | `#9046FF` | purple tile, white ghost, black eyes (`#FFFFFF`/`#000000`) |
| `provider-muse.svg` | `muse` | `0 0 287.56 191` | `#0081fb` + 2 linearGradients (ids `pi-muse-1`, `pi-muse-2`) | |
| `provider-pi.svg` | `pi` | `165.29 165.29 469.43 469.43` | currentColor | |
| `provider-acpRegistry-devin.svg` | `acpRegistry:devin` | `0 0 263 300` | currentColor | key is `acpRegistry:<agent id>` (agent id = provider id with `acpRegistry_` prefix stripped) |

Lookup: `key = driver === 'acpRegistry' ? 'acpRegistry:' + id.replace(/^acpRegistry_/,'') : driver`; `Object.hasOwn(PROVIDER_ICONS,key)` ? logo : monogram tile. All logos are third-party brand marks: use the SVG as vectors in an asset catalog (template-render those with `currentColor` so they follow `--text`; keep colour for claudeAgent, kiro, muse, antigravity).

Also derived: `DERIVED-app-icon-dark.svg`, `DERIVED-app-icon-light.svg`.

#### A.13 Every user-visible string (localization table)

Language note: the UI is a MIX. Navigation and some labels are English (Issues, New issue, Search issues, Backlog/Todo/In Progress/Done, Issue title, Status, Create issue, Delete), the rest is Japanese. Keep every string verbatim; there is no i18n layer in the source.

Static markup
| String | Where |
|---|---|
| `Gnome` | `<title>`; sidebar workspace row; app menu submenu title |
| `Issues` | sidebar nav item |
| `設定` | sidebar footer item; aria-label of the narrow topbar settings button; settings dialog aria-label / nav aria-label |
| `Search issues` | search placeholder + aria-label |
| `New issue` | topbar primary button; new-issue dialog aria-label |

Board / sidebar / topbar
| String | Where |
|---|---|
| `Backlog`, `Todo`, `In Progress`, `Done` | column names, status selects, aria-labels (ids `backlog`,`todo`,`in_progress`,`done`) |
| `{status}にissueを追加` | aria-label of each column's `+` button, e.g. `Backlogにissueを追加` |
| `タグの絞り込みを解除` | aria-label of crumb chip x |
| `エージェント実行 {n}件` | tooltip of the agent marker on a card |
| `{label}\n{url}` | tooltip of a link chip |
| `ブラウザ表示` / `ブラウザ表示中。データはこのブラウザだけに保存されます。Macアプリとしてインストールするとエージェント(MCP)と同じボードを共有します。` / `Macアプリとしてインストール` | browser-mode banner only (not needed natively) |

Detail panel
| String | Where |
|---|---|
| `{TB-n}` | panel aria-label and id label |
| `閉じる (Esc)` | aria-label of panel/modal close buttons |
| `Issue title` | title placeholder (panel and new-issue) |
| `説明を追加…` | description textarea placeholder; (v0.2.0) also the text of the empty description read view (`.desc-empty`) |
| `タイトル`, `説明`, `Status` | aria-labels of title, description (the read view and the textarea share `説明`), status select; (v0.2.0) `タイトル` is also the placeholder of the sub-issue add input |
| `タグを追加`, `タグ` | tag input placeholder, aria-label |
| `URLを追加`, `リンク` | link input placeholder, aria-label |
| `{tag} を外す` | aria-label of a tag chip's x |
| `リンクを削除` | aria-label of link remove |
| `取得失敗` | link row error badge (tooltip = ERROR_HELP below) |
| `エージェントで実行` | panel footer button; run dialog title and aria-label |
| `Delete` | panel footer danger button |
| `削除しますか?` / `キャンセル` / `削除する` | delete confirmation |
| `T3 Code で開く` | btn-link on a run row of the Activity timeline (v0.2.0: was the panel run row) |
| `{provider} / {model}` | label of a run row in the Activity timeline (v0.2.0) |

Detail panel additions (v0.2.0)
| String | Where |
|---|---|
| `{parentId} {parentTitle}` + `›` | panel header parent crumb (button text, e.g. `TB-3 検索の改善`; separator glyph U+203A) |
| `親イシュー {id} {title}` | aria-label of the parent crumb button |
| `期限` / `期限の時刻` / `期限を外す` | aria-labels: due date input / due time input / due clear button |
| `サブイシュー` | section title (h3) |
| `サブイシューを追加` | aria-label of the section `+` button |
| `サブイシューのタイトル` | aria-label of the add input (its placeholder is `タイトル`) |
| `{done}/{total}` ; aria `完了 {done} / {total}` | sub-issue count next to the title (omitted when no sub-issues) |
| `{title}, {id}, {status}` | aria-label of a sub-issue row (`{status}` = English label: Backlog / Todo / In Progress / Done) |
| `アクティビティ` | section title (h3) |
| `作成` / `完了` / `再開` | timeline row labels: created, completed, reopened (run rows use `{provider} / {model}`, comments have no label) |
| `コメントを残す…` / `コメント` / `コメントを送信` | composer placeholder / textarea aria-label / send button aria-label |
| `項目` | aria-label fallback of a checklist checkbox whose item text is empty (otherwise the item text) |

Board card meta (v0.2.0)
| String | Where |
|---|---|
| `チェックリスト {done}/{total}` | aria-label of the card checklist progress (visible text `{done}/{total}`) |
| `期限 {full}` / `期限切れ {full}` | aria-label of the card due item (`{full}` = `Y/M/D` or `Y/M/D HH:MM`) |
| `今日` / `明日` | visible due label when the due date is today / tomorrow; otherwise `M/D` or `Y/M/D`, plus ` HH:MM` when the due has a time |

New issue dialog: `キャンセル`, `Create issue`, status select labels as above.

Run dialog
| String | Where |
|---|---|
| `T3 Code に接続しています…` | loading note |
| `エージェントへの指示` | aria-label of the message textarea |
| `プロジェクト`, `プロバイダー`, `モデル` | field labels |
| `Effort` | label for options with id `effort`, `reasoningEffort`, `thought_level` (others show the raw option id) |
| `オン` / `オフ` | boolean option values |
| `実行` / `開始中…` | primary button (idle / starting) |
| `再読み込み` | retry button in the catalog-error state |
| `指示を入力してください` | validation error |
| `T3 Code に使えるプロジェクトまたはプロバイダーがありません` | NO_RUN_TARGET error |
| `ホームディレクトリを取得できませんでした` | runBridge error |
| `T3 Code の応答がありませんでした` / `ブリッジが終了コード {n} で終了しました` / `ブリッジの出力を解釈できませんでした` | bridge failure messages |
| `T3 Code が起動していません。アプリを開いてからやり直してください。` / `t3 コマンドが見つかりません。` / `t3 を実行できません: {msg}` / `T3 Code が HTTP {n} を返しました` / `T3 Code の応答を解釈できませんでした` / `T3 Code: {msg}` / `t3 auth session issue の出力を解釈できませんでした` / `start: 標準入力が JSON ではありません` / `start: {key} が必要です` / `start: options は {id: 文字列または真偽値} の形で指定してください` / `t3 の出力に threadId がありません: {line}` / `使い方: t3-bridge.mjs {commands}` / `t3 が終了コード {n} で終了しました` | `t3-bridge.mjs` BridgeError messages surfaced in the dialog (stderr first line) |

Toasts
| String | Trigger |
|---|---|
| `T3 Code でスレッドを開始しました` | run started |
| `スレッドは開始しましたが、チケットに記録できませんでした: {msg}` | run started but board write failed |
| `T3 Code を開けませんでした` | `open-run` failed |
| `リンク情報を再取得しています` | resolve-all |
| `インストールを開始しました` / `インストールできませんでした` | browser-mode install (not native) |
| `MCPサーバーの書き出しに失敗しました: {msg}` / `T3ブリッジの書き出しに失敗しました: {msg}` | installing `~/.taskboard/*.mjs` failed |
| `ボードに接続されていません` | mutate with no backend |
| core errors shown verbatim in a toast (English): `title must not be empty`; `Invalid link (only http/https URLs): {first 80 chars}`; `Invalid status "{x}". Use one of: backlog, todo, in_progress, done`; `Task {id} not found` (v0.2.0: also what a sub-issue add shows when the parent vanished meanwhile); `Link not found on {id}: {url}`; `Invalid run`; `Board is locked by another process ({lockpath})`; (v0.2.0, not reachable from the app's own controls, listed for completeness) `comment must not be empty`; `due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): {first 80 chars}`; `source must be a string`; `source must be at most 200 characters`; `{id} is already done with a different completion report` | validation/lock failures |
| agent `notify` text (up to 300 chars, newline-joined) | `notify` MCP tool delivery |
| `コピー` / `コピーしました` / `コピーできません` | copy buttons |

Gate (host-permission flow; likely not needed natively)
| String | State |
|---|---|
| `ファイルへのアクセスを許可` | gate (button only) |
| `アクセスが拒否されています` / `権限を管理` | denied |
| `ファイルにアクセスできません: {reason}` / `再試行` | blocked |

Settings
| String | Where |
|---|---|
| `一般`, `連携`, `MCP` | tab names and section titles |
| `テーマ`; `システム`, `ダーク`, `ライト` | general: theme row |
| `アプリアイコン`; `ダーク`, `ライト` | general: icon tiles (only if the host can set the Dock icon) |
| `通知`; `許可済み` / `未許可` + `許可` / `拒否済み` + `権限を管理` | general: notification permission row (hidden if state is `unavailable`) |
| `GitHub`, `Notion`, `Slack` | integration names |
| `確認中…`, `Macアプリで利用できます`, `利用できません`, `接続済み` / `接続済み ({account})`, `未接続`, `接続` (primary), `拒否済み`, `権限を管理`, `コネクタがありません`, `再接続が必要です` | integration statuses |
| `claude.ai の設定 → コネクタで追加してください。` / `claude.ai の設定 → コネクタで再接続してください。` | integration details |
| `brew install gh` / `gh auth login` | gh hint (code pill + コピー) |
| `リンク情報を再取得` | integrations action button |
| `{code} ×{n} {help}` | integrations error summary |
| `MCP` (switch aria-label and row name) | mcp tab |
| `{home}/.taskboard/board.json`, `{home}/.taskboard/mcp-server.mjs` | mcp tab path list |
| `claude mcp add -s user taskboard -- node {server}`; `codex mcp add taskboard -- node {server}`; JSON `{"mcpServers":{"taskboard":{"command":"node","args":["{server}"]}}}` (2-space indent) | mcp tab command blocks |
| `Macアプリで利用できます` | hint when not file mode |

ERROR_HELP (tooltip text of `取得失敗` and the integrations error summary; keys are the stored `link.error` codes)
`no_childprocess` = このリンクの取得にはMacアプリ(フルアクセス)が必要です。 | `no_mcp` = Claudeのコネクタを利用できません。 | `server_not_connected` = コネクタが未接続です。claude.ai の設定 → コネクタで追加してください。 | `needs_reauth` = コネクタの認証が切れています。claude.ai の設定 → コネクタで再接続してください。 | `not_in_manifest` = このコネクタの利用が許可されていません。設定の連携で許可してください。 | `approval_required` = コネクタの利用に承認が必要です。設定の連携で「接続」を押してください。 | `gh_not_logged_in` = gh にログインしていません。gh auth login を実行してください。 | `gh_not_found` = GitHubで見つかりません。権限がない可能性があります。 | `gh_failed` = gh の実行に失敗しました。 | `no_title` = タイトルを取得できませんでした。 | `fetch_failed` = ページを取得できませんでした。 | `bad_url` = このURLは取得に対応していません。 | `unsupported` = このURLの形式には対応していません。 | `failed` (default for unknown codes) = 取得に失敗しました。

Other runtime text: `Slackメッセージ` (`SLACK_FALLBACK_TITLE`, link title when Slack text cannot be read). `linkLabel` = title else `host + path` (strip `www.`, path+query minus one trailing `/`, truncated to 27 chars + `…` when the path part exceeds 28).

First-run sample data (browser/local mode only, js:1121-1157): six Japanese seed tasks (`ダークモードのコントラストを確認する` etc.). Not used in file mode; no first-run seed in the real board.

Ticket prompt placed in the run message (js:656): `# {id} {title}` + blank line + description + `Tags: a, b` + `Links:\n- {title}: {url}`, sections joined by blank lines.

---

### Flow

1. Boot: render empty shell -> request host capabilities -> in the desktop app apply window options (hiddenInset, 1280x800, min 720x480), set Dock icon from `gnome-icon` pref, install app menu, resolve full-access permission (gate/denied/blocked screens otherwise), load `~/.taskboard/board.json`, render. Every 1500 ms: stat board and notifications; on change reload, diff, flag externally added task ids as `is-new`, badge Dock when inactive.
2. Render pipeline: `renderAll = sidebar + crumb + banner + board + panel-sync`. Board is rebuilt entirely on every state change (innerHTML), preserving scroll offsets; skipped while dragging. Filter = tag (single) AND query (substring over id/title/description/tags; not due, parent, timeline or comments). (v0.2.0) The panel sync also re-renders the parent crumb, sub-issue list and timeline every time, and the 1.5 s tick redraws the board when a due label or overdue colour changes (A.5).
3. Opening a task: select id -> card `.selected` -> panel built once per task id, then field values synced on each render without clobbering the focused field (title, due inputs, the description textarea while editing, composer and add-sub inputs are never touched by a sync). Edits persist immediately (`change`/Enter; a checklist checkbox, the due inputs and the comment send persist on the interaction itself) through a locked read-modify-write on the shared file; any failure becomes a toast and the field reverts (v0.2.0: or, for the composer / add input, the typed text is put back).
4. Overlays stack at most one (new / settings / run); picker is a sub-state of run. Esc and scrim click close the top layer. Settings re-checks integrations each time it opens.
5. Drag and drop: dragstart records id, dims source (0.4), columns highlight on hover, drop updates status.
6. (v0.2.0) Description: read view by default; click or Enter enters edit mode (textarea), blur or Esc commits and returns; a click on a checkbox toggles that checklist line and saves immediately. Comments and sub-issues are created through the composer / add row without leaving the panel.

---

### Files Read

- `docs/spec/reference/style.css` (all 472 lines; v0.1 vs v0.2.0 diffed, every added/changed rule read)
- `docs/spec/reference/artifact.html` lines 1-12 (head, font link, theme bootstrap), 482-526 (markup, diffed identical to v0.1), plus a check that its embedded `<style>` equals `style.css` and its module script equals `app.js`
- `docs/spec/reference/app.js` lines 1-2868 (v0.1 vs v0.2.0 diffed in full; read fully: core additions L107-480, icons/helpers L790-910, card/panel rendering L1396-1730, panel actions/keys L2237-2290 and L2480-2530 and L2570-2850)
- `ref/t3-bridge.mjs` (grep of user-visible Japanese error strings only)
- `assets/icon.svg` (comparison only)
- Generated: `docs/spec/icons/*` (36 files; v0.2.0 added `ui-calendar.svg`, `ui-send.svg`, `ui-checklist.svg`, `ui-checklist-done.svg`, `DERIVED-desc-checkbox-check.svg`)

---

### Boundaries

- Not covered here: data model, file protocol, locking, MCP tools, notification file format (other explorers). Only visual/UI behaviour touching them is noted.
- Host-capability UI that the web app only has because it runs inside Claude desktop's artifact sandbox and that a native app can drop or replace: the full-access gate/denied/blocked screens; the browser-mode banner and install button; the `mcp:Notion` / `mcp:Slack` connector permission rows (native app has no `caps.mcp`; decide separately whether Notion/Slack title resolution is reimplemented); the notification permission row (native: `UNUserNotificationCenter` authorization); app icon tiles (always available natively). Native replacement for `curl`-based resolvers and `gh` is a feature decision for the feature explorers.
- The narrow (<720px) layout, coarse-pointer sizes and the 519px grid are unreachable given `minWidth: 720`.
- Third-party provider logos are brand marks; licensing is not assessed.
- Inter is not a macOS system font; the SwiftUI app must bundle Inter 400/500/600 (OFL) to match metrics, with Hiragino Sans for Japanese fallback; otherwise SF Pro will be used and text widths shift slightly.

---

### Non-Obvious Things

1. Dark mode redefines only 12 tokens; `--accent`, `--ring`, `--ok`, `--warn`, `--on-accent` are the same in both themes. `--accent-hover` goes lighter in dark (`#828fff`) and darker in light (`#4b57c0`).
2. System dark applies only when the theme pref is `system` (no `data-theme`): `:root:not([data-theme="light"])`. `dark`/`light` prefs force the value regardless of OS.
3. The detail panel is an overlay sheet (520 wide, no scrim, no shadow, board not resized); it covers the topbar's search field and New issue button while open. The board stays clickable; clicking blank board space closes it.
4. Zero animations except the switch knob (0.12s). No fade/slide on panel or modals; the toast is instant.
5. The only drop shadow is the provider dropdown (`0 8px 24px rgba(0,0,0,.28)`). Modals and the panel rely on 1px `--border-strong` borders.
6. "Issues" nav item is permanently `.active`; its count is the unfiltered total, column counts are filtered counts, tag counts ignore the search box.
7. Cards cannot be reordered; each column is sorted by `updatedAt` desc, and a status change bumps `updatedAt`, so a moved card always lands on top of its destination column.
8. Link metadata updates do not bump `updatedAt` (so they do not reorder cards), by design in core.
9. `https://` links are clickable; `http://` links render as plain text in the panel (non-clickable), because the anchor is emitted only for `https://`.
10. Status icons are exact 14pt geometry; Done is the only icon with hardcoded colours (`#5e6ad2` circle, white check) and does not change with theme.
11. Stroke widths are in viewBox units: the 24-box gear at 1.7 renders as ~1.13pt, 16-box icons at 14pt scale by 0.875. Use the "px@size" column when redrawing in SwiftUI.
12. Tag colours hash the lowercased tag by code point with uint32 wrapping (`h*31+cp`); `Bug` and `bug` share a colour. Final-sigma caveat in A.8.
13. App icon bars are the workspace mark scaled ~9.75x; the repo's `assets/icon.svg` ("G" on indigo) is unrelated and does not match the design.
14. There is a mixed JA/EN UI, including English `Delete`, `Create issue`, `New issue`, `Issue title`; aria-labels are Japanese. Keep verbatim.
15. Focus ring is `0 0 0 2px rgba(94,105,209,.5)`; several selected states define their own box-shadow later and therefore suppress the ring when focused. Card click blurs focus, so rings appear only for keyboard navigation.
16. Timeline times are `M/d HH:mm` (ja-JP, 24h, no year, via `shortTime`): the right-hand time of every timeline row and the time on top of comment cards. Due labels are a different format (`今日` / `明日` / `M/D` / `Y/M/D` + optional ` HH:MM`).
17. `Esc` closes layers in a fixed order (picker, overlay, delete confirm, panel, then clears search if focused). `Cmd+Enter` submits dialogs; IME composition is respected for Enter handlers (important for Japanese input: never treat Enter as submit/commit while composing).
18. Panel title/description commit on blur (`change`), not per keystroke; tag input splits on `,` and `、`; link input only clears if the add succeeded.
19. The favicon cache `~/.taskboard/favicons.json` is shared on-disk state (host -> PNG data URL); the native app should read/write the same file to stay drop-in.
20. Window min size 720x480 means the settings dialog may be as small as 672x432 and the panel (520) leaves only 200pt of board; test layout at the minimum.
21. `.nav-item` label weight is 400 while `.btn`, `.set-tab`, `.col-name`, selects are 500; the workspace name is 600. Only these three weights exist.
22. Dead CSS (`.modal.wide`, `.modal-body`, `.section h3`, `.code`) should not be ported.
23. (v0.2.0) The card meta row is the only card change: no parent marker, sub-issue count, comment count or description preview appears on the board. Checklist progress and due are the only extra cues; both disappear when absent.
24. (v0.2.0) Overdue is a clock comparison with minute resolution on local `YYYY-MM-DDTHH:MM` strings: a date-only due turns red at 00:00 the next day, a due at `14:30` turns red at 14:31, `done` tasks are never red. The board repaints these without any data change (`refreshDueMarks`, every 1.5 s).
25. (v0.2.0) The description is only Markdown for checklists: a checklist line is drawn as a checkbox, every other line is shown literally (no headings, bold, links, code styling). Items inside fenced code blocks stay plain text and are not counted.
26. (v0.2.0) Toggling a checkbox in the description saves immediately (a full `description` rewrite through `core.toggleChecklistItem`), unlike text edits which save on blur, so it also bumps `updatedAt` and moves the card to the top of its column. Checkboxes in timeline cards are read-only.
27. (v0.2.0) `.desc-view` carries the `field-desc` class, so the read view and the textarea share the same minimum height (88), margin-top (8), padding (`4px 0`), font and line height; only the content differs (checkboxes instead of Markdown markers, so heights can differ for checklists). An empty description still shows the placeholder text `説明を追加…` as ordinary content of the view.
28. (v0.2.0) The comment send button is a circle that is grey (`--border` bg) while the text is blank and indigo otherwise; plain Enter never sends. Only Cmd/Ctrl+Enter or the button sends, so Japanese IME confirmation Enter is safe.
29. (v0.2.0) The timeline always starts with a synthetic `作成` row built from `createdAt` (it is not stored), comments have no row, only a card, and `完了` shows a card only when a report exists. The app itself never writes a report.
30. (v0.2.0) Sub-issue ordering is board (creation) order, not `updatedAt`; the panel count is `done/total`; sub-issues are plain cards on the board and can have their own sub-issues. Only the parent crumb, the sub-issue list and the add row show hierarchy.
31. (v0.2.0) `color-mix(in srgb, accent 60%, bg)` is the only computed colour: it tints checked boxes in read-only timeline cards (`#9da4e3` light, `#3e4685` dark).
32. (v0.2.0) `[hidden]` now has an `!important` display rule, because several new elements (due time input, clear button, add row, textarea/view swap) are toggled by the attribute even though their classes set `display`.

---

### Open Questions

1. Exact traffic-light inset: `hiddenInset` is Electron's default placement; the web code only guarantees a 44pt drag strip. Verify by screenshot of the running Claude desktop app, or accept AppKit's default with `fullSizeContentView`.
2. Meaning of `dragHeight: 6` (host-specific). Likely an invisible always-draggable strip; in native, make the top 6pt draggable regardless of content or ignore it.
3. Whether Inter will be bundled (affects glyph widths and truncation points). The web app downloads Inter 400/500/600 at runtime from Google Fonts; no fallback metrics override is declared.
4. Whether the native app should keep the Notion/Slack/`gh`-based link title resolution (and therefore the Integrations rows) or reduce settings to General + MCP. UI strings for all variants are listed above.
5. Final-sigma and other locale-sensitive lowercasing parity for `tagColor` on non-Latin tags (edge case).
6. Dock-icon pref and theme pref storage: web uses `localStorage` keys `gnome-theme` (`dark|light`, absent = system), `gnome-icon` (`dark|light`), `gnome-agent-run` (JSON of last run selection); native should map to UserDefaults. Confirm whether the native app and the web artifact should share these (they cannot; separate stores).
7. `.btn:disabled` still shows hover colours in CSS; unclear if intentional. Native can suppress hover on disabled.
8. Select popups and the date/time/IME behaviour inside textareas are rendered by the OS in the web app; native replacement (custom `Menu` styled like `.select`, or `NSPopUpButton`) is a design choice, spec above gives the closed-state look only.
9. (v0.2.0) The due date and time pickers are native `<input type=date|time lang=ja>` controls whose appearance (segment order, popover, placeholder) is rendered by the OS in the web app. A native app should use a `DatePicker`/`NSDatePicker` (date, and a separate time part that appears after a date is set) with the Japanese locale and 24-hour time; the pixel look of the closed state (28pt, borderless, 13pt, tertiary when empty, danger when overdue) is specified above.
10. (v0.2.0) Click-to-edit places the caret at the clicked text position using `document.caretRangeFromPoint` (WebKit/Chromium API). The native text view must map the click point to the same source offset (see 03 section G); when the click does not land on a text line the caret goes to the end of the description.
11. (v0.2.0) The hit target of the description read view is the whole 88pt+ box; Enter on the focused view enters edit mode but Space does not (only Enter is handled).
