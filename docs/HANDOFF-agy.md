# Handoff to Antigravity (agy): Maprisma AI Monitor app

Status: **planning only, nothing built yet** (written 2026-12-05 by Claude Code for Uwe).
Do not start coding before Uwe has answered the "Decisions for Uwe" at the end.
Your first deliverable is `docs/plan.md` (see "Your first task").

## 1. What this app is

**Maprisma AI Monitor** is the stand-alone desktop app version of the Omarchy plugin
**AI Monitor** (`ubruckhaus.ai-monitor`). It keeps a simple, readable diary of what
AI assistants do for the user. It covers writing, research, planning, learning,
translating and home tasks, not only coding. It is for **normal users**: no git, no
diffs, no MCP knowledge needed.

It must run on every Maprisma desktop (COSMIC, KDE Plasma, Hyprland/Omarchy, others)
like the other Maprisma apps. It is published on GitHub only (org `maprisma`). It is
never published to the Omarchy marketplace and never added to Settings Manager pins
unless Uwe asks.

## 2. Source of truth: the Omarchy plugin

- **Plugin repo:** `/mnt/Data/Projects/omarchy-ai-monitor`, public at
  https://github.com/uBruckhaus/omarchy-ai-monitor. It is at **0.1.1** (commit `4c20824`), and
  marketplace review is open at `omacom/omarchy-plugin-marketplace#17047`.
- **Port the behaviour, not the QML.** Read these first, in this order:

| File | What it holds |
|---|---|
| `README.md` | User-facing behaviour, privacy table, "what a connected agent can do" |
| `docs/CONTRACT.md` | Store API, MCP tools/resources/prompts, panel ↔ helper JSON commands, topic keys, read opt-in |
| `docs/RULES-agents.md` | Rules the plugin was built under (security, texts, tests) |
| `scripts/store.py` | SQLite store (schema v3, additive migrations), sanitizing + secret redaction, topic keys, muted topics, billing, auto-close via `/proc` start time, owner-only resolve |
| `scripts/mcp_server.py` | stdio JSON-RPC MCP server: write tools, opt-in read tools, fixed refusal texts |
| `scripts/connect.py` | Detect / Connect / Disconnect / Undo / copy guides for claude, agy, gemini, opencode, copilot, lmstudio (auto) and codex, goose (manual); text splicing, `.ai-monitor.bak`, undo journal |
| `scripts/reports.py` | Today / History / Stats / Markdown export |
| `scripts/monitor.py` | The panel's helper (JSON lines); settings, topics, billing, clear-all |
| `MonitorView.qml`, `Model.js` | All pages and pure view logic: map geometry, drop thresholds, day blocks with lanes, stats |
| `tests/` | ~210 Python unittest cases + `node tests/test_model.js`; port the cases that describe behaviour |

- **Strings:** all 8 languages (en, de, fr, es, it, pt, nl, pl) live in the i18n kit
  `~/Projects/omarchy-plugin-i18n/strings/aim/*.py`, keys listed in `strings/ai_monitor.py`.
  Reuse the wording; Maprisma apps use `maprisma_core_kit/i18n.dart` (Flutter) or the
  app's own translations (Rust).

## 3. Features to reach parity with (plugin 0.1.1)

1. **Map:** AI Monitor in the middle, agents around it.
   - Drag an agent onto the middle to connect it; drag it away (or ×) to disconnect.
   - **Undo** for every change.
   - The agent card shows details, the payment type and "What does this change?".
   - Manual copy-and-paste guides for Codex and Goose.
2. **Today:** running tasks with a live clock, and finished tasks as cards (summary, highlights).
3. **History:**
   - filters for time span, topic and agent;
   - a timeline per day with lanes for overlapping tasks;
   - *Copy as text*, and *Save* as Markdown to `~/Documents/AI Monitor`.
4. **Stats:** 7 days / 30 days / all.
   - time and tasks per agent, per topic and per payment type;
   - KPI cards and a daily chart;
   - tokens and cost only when agents report them.
5. **Payment type per agent:** subscription + plan, pay per use, local, free. Help explains
   that AI Monitor measures time but cannot check bills.
6. **Settings:**
   - language and retention (Keep history);
   - Clear all history (asks twice);
   - **Topics**: switch a topic off and nothing is recorded (privacy; an optional
     "Also delete its N tasks…");
   - **Assistants may read the history**: opt-in, off by default, asks once more before on.
7. **Help:** built in, in 8 languages, for non-technical users, including a 3-step start
   and troubleshooting.
8. **Layout:** a wide two-column layout. A normal resizable window is the natural home
   for it; the plugin's 680 px breakpoint design is in `MonitorView.qml`.

## 4. Security and privacy rules (non-negotiable)

Every one of these came from a review finding (marketplace reviewer HANCORE, or agy
rounds r1–r5 + h1). Port them deliberately and keep a test for each:

- **Connections are write-only by default:**
  - connected agents get only `work_start`, `work_update`, `work_finish`, `work_log`;
  - reading the history (`work_list`, `work_report`, `aimonitor://active|recent`,
    `work_digest`) needs the explicit opt-in `agents_read_history: true` in config.json;
  - when called while off, they get a fixed refusal that contains **no data**.
- **Owner-only writes:** `work_update` / `work_finish` by id resolve only to works started
  by the same server process (`owner_pid` + `owner_starttime`). Unknown and foreign ids get
  the same message, and errors never list other works. Write results never include the
  user's billing settings.
- **Topic switch:**
  - keys are exact (`"Q&A"` ≠ `"QA"`); cleaned, spaces collapsed, casefolded and capped
    at 60;
  - keys are repeated until stable, so they are **fixed points**;
  - the UI sends the key as **hex id**, never the displayed text;
  - only filters may match loosely (without `< > &`);
  - a muted topic stores nothing on start, log, update, finish or auto-close.
- **Sanitizing:** control chars removed, length caps, secrets redacted (`sk-…`, `ghp_…`,
  AKIA…, Bearer, PEM, `user:pass@`, long tokens after key/token/password words) **before**
  anything is stored.
- **Files:**
  - data dir `0700`, files `0600`;
  - `O_NOFOLLOW`, owner and mode checks, atomic writes;
  - an unsafe or damaged config means defaults, and is never overwritten.
  - `maprisma_core_kit/files.dart` (`PrivateFolder`, `atomicPrivateWrite`, …) or
    `maprisma-kit-rs` already implement this; use them.
- **Agent config files:**
  - changed **only** on Connect / Disconnect / Undo for that one agent;
  - in-place text splice, `<file>.ai-monitor.bak`, ownership, symlink and size checks;
  - nothing read from agent files unless the app window is open.
- **Processes and network:**
  - no network at all;
  - processes as argv lists only (no shell);
  - nothing private in process arguments (other users can read `/proc/*/cmdline`);
    clipboard via stdin.
- **UI text:** all UI text is plain text (no rich text from data).
- **Future AI summaries:** if the app ever sends report data to a model, it goes only to a
  loopback model server owned by Uwe's own uid, checked on the connection. Never to a
  Pi/agent CLI helper. This is Uwe's rule from 2026-12-05.

Known Lows from the last review, worth fixing in the port:
- the README must list every field the read opt-in exposes, including description,
  highlights, cost and payment type;
- the opt-in hint must say it counts at once for new tool lists;
- `_resolve` must treat a missing `owner_starttime` strictly;
- a confirm prompt left open in a second view must be cleared;
- the per-row cost of `topic_key` in SQL could use an LRU cache;
- markup-only topics show an empty name.

## 5. Compatibility with the plugin (important)

Users may run the plugin and the app at the same time, on Omarchy. Decide together with
Uwe (see section 8), but design for this:

- **Data:**
  - same data dir `~/.local/share/ai-monitor/ai-monitor.sqlite3` (SQLite WAL, schema v3,
    `PRAGMA user_version`, additive migrations only) and the same
    `~/.config/ai-monitor/config.json` keys (`retention_days`, `billing`, `muted_topics`,
    `agents_read_history`);
  - both writers must respect each other's migrations: never drop or rename a column;
  - a newer schema keeps working with older code.
- **One MCP server registration per agent:** the plugin registers
  `python3 <plugin>/scripts/mcp_server.py` under the server name used in `connect.py`.
  - Recommended: the app ships its own server command with the **identical wire
    protocol** (same tool names, schemas, texts and opt-in), and Connect in either UI
    detects an existing AI Monitor entry instead of adding a second one.
  - Alternative: reuse the Python server (Python 3 stdlib is present on all target
    distros).
- **`connect.py` rule text:** the rule text added to `CLAUDE.md` / `GEMINI.md` / `AGENTS.md`
  must be recognised by both UIs (same markers), so Disconnect and Undo work whichever UI
  connected it.

## 6. Maprisma conventions to follow

- Read the `maprisma` skill. App windows follow `~/.config/maprisma/windows.json`
  (Solid / Transparent / Glassy / Follow the desktop) via `window_style.dart` (Flutter)
  or the kit (Rust).
- **Shared kits:**
  - Flutter: `maprisma-kit` (`maprisma_core_kit` + `maprisma_ui`), pinned by **full
    40-character commit SHA** of a release tag (see its README);
  - Rust: `maprisma-kit-rs` (tag pin).
  - Use the kit's settings widgets, EscFallback, window size keeper, F12 screenshot and
    8-language i18n.
- **Similar apps to copy structure from:**
  - Flutter + `<app>_core` pure-Dart package + `bar/` applet: `maprisma-my-apps`,
    `maprisma-radio`, `maprisma-dev-monitor`. Dev Monitor also has a native stdio MCP
    server (`maprisma-dev-monitor mcp serve|setup`): reuse that pattern.
  - Rust / libcosmic with tray: `maprisma-llm-monitor`, `maprisma-home`.
- **Packaging:** AppImage + tarball + AUR `-bin`, like the other apps. Releases are on
  GitHub (org `maprisma`). Later an entry on maprisma.com (`/mnt/Data/Projects/Netcup`,
  `js/apps.js`, EN + DE).
- **Collaboration:** Claude Code and agy cross-review until CLEAN, task files
  `docs/tasks/<nr>-<name>.md`. Tests: scoped tests only (the changed area), no full
  suites. Uwe signs anything that needs signing. No push or release without Uwe's OK.

## 7. Your first task (agy)

Write `docs/plan.md` in this folder:

1. **Stack recommendation:** Flutter or Rust, with pros and cons for *this* app. Weigh:
   - the map with drag & drop;
   - charts and timelines;
   - an MCP server binary;
   - tray/applet;
   - sharing the SQLite store with the Python plugin;
   - kit maturity;
   - startup time.
2. **Architecture:** core package (store, MCP server, connect, reports) vs UI; how the
   store stays compatible with plugin schema v3; how Connect coexists with the plugin.
3. **Milestones:** small, testable, each with acceptance tests ported from the plugin's
   `tests/`. Suggested: M1 core store + sanitizing + tests · M2 MCP server (write-only +
   opt-in) · M3 connect/undo · M4 UI pages · M5 settings/topics/help/i18n · M6 packaging
   + review.
4. **Section 4 checklist:** how every rule there is met, and with which test.
5. **Open questions for Uwe.**

End the plan with the line `PLAN READY FOR REVIEW`. Claude Code reviews it before anything
is built.

## 8. Decisions for Uwe (answer before M1)

1. **Flutter or Rust?** Wait for agy's recommendation.
2. **Shared data with the plugin:** one store and config for both (recommended), or a
   separate app store?
3. **MCP server:** the app's own compatible server, or the plugin's Python server?
4. **Repo name and visibility:** `maprisma/ai-monitor`, public or private at first?
5. **Tray / bar applet:** in v1 or later?
