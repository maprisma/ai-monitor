# Maprisma AI Journal

A standalone Linux and Windows desktop app (formerly *Maprisma AI Monitor*) that keeps a
simple, readable diary of the work your AI assistants do for you: writing and
editing texts, research, planning, learning, translating, emails, spreadsheets,
home automation, pictures, websites, and coding.

Works across **COSMIC**, **KDE Plasma**, **Hyprland / Omarchy**, other Linux
desktops, and **Windows**, following your desktop palette, fonts, corners, and
shared Maprisma window style (`~/.config/maprisma/windows.json`).

## Screenshots

| Agent Map & Live Receiving | Today & Quick Note |
| --- | --- |
| ![Agent Map with live receiving indicators](docs/screenshots/ai-monitor-map.webp) | ![Today view with running tasks and Quick Note](docs/screenshots/ai-monitor-today.webp) |

| Exact-Day History & Task Spans | Stats, Costs & Energy/Water Estimates |
| --- | --- |
| ![History view with exact-day drill-down and multi-lane Task Spans](docs/screenshots/ai-monitor-history.webp) | ![Stats view with Time/Tokens/Cost chart and opt-in Energy and Water scenario estimates](docs/screenshots/ai-monitor-stats.webp) |

| Read-Only Analyze Tab |
| --- |
| ![Analyze tab for Rules, Skills, and MCP startup context](docs/screenshots/ai-monitor-analyze.webp) |

**Made for everyone, not only developers.** You do not need to know what an MCP
server is or edit any settings files by hand:

- **Everyday & Developer modes.** **Everyday** mode (default) keeps Today,
  History, and Stats clean and approachable—hiding token counts, cost details,
  regex rule complexity, the Group × Agent matrix, CSV export, and Git badges.
  Switch to **Developer** mode in **Settings → Experience mode** (`ui_mode` in
  `~/.config/ai-monitor/config.json`) to reveal tokens, costs, cache/reasoning
  breakdowns, Energy & Water scenario estimates, CSV export, regex rules,
  Group × Agent stats, and optional Git/GitHub repository context.
- **Live receiving indicators.** A green indicator on the **Map** tab (and on
  the COSMIC panel applet / KDE & Hyprland tray icon) highlights assistants that
  are actively sending or recently sent journal data (excluding manual notes).
- **Optional per-agent token collection & session import.** Switch token and
  cost collection on or off per assistant in Settings (gated on both the client
  identifier and display label; fails closed on damaged or unsafe config).
  Developer mode can also import reported usage from Pi and Claude Code session
  logs without modifying source files.
- **Unified Stats chart & opt-in Energy/Water estimates.** Switch Stats between
  **Time**, **Tokens**, and **Cost**, grouped by agent or topic group, with
  cache/reasoning coverage counts. In Developer mode, opt in to transparent
  **Energy & Water scenario estimates** computed from collected tokens and a
  versioned factor table (`impact_factors.json`) with visible primary sources,
  cache-overlap caveats, and pasted-JSON updates, preview, rollback, and reset —
  making no network requests.
- **Quick note, inline Edit/Delete & exact-day History.** Use **+ Quick note**
  on **Today** (with optional backdating) to log tasks from browser AIs. Edit or
  permanently delete finished entries from their menu with same-second revision
  guards (UI-only, never exposed over MCP) and honest WAL truncation feedback.
  Drill into exact calendar days on **History** with multi-lane **Task spans**
  and cursor pagination.
- **Instant History search.** Search across titles, topics, summaries,
  highlights, assistants, and repository names in both modes.
- **Copy for another AI.** Every finished task card has a **Copy for another AI**
  action that copies a clean plain-language handoff recap (including repo,
  branch, and commit range in Developer mode). Handoff and History text copies
  are marked sensitive (`x-kde-passwordManagerHint` on Linux, Clipboard History
  / Cloud Clipboard exclusion formats on Windows) so compatible clipboard
  managers skip recording them, while the text remains available to paste
  until the clipboard is replaced or cleared.
  branch, and commit range in Developer mode) so you can continue the work in
  another assistant.
- **Connect by dragging.** Drag an agent onto AI Journal in the middle of the
  Map. AI Journal updates that agent's settings safely, saves a one-time backup
  (`<file>.ai-monitor.bak`), and **Undo** puts it back.
- **Plain words.** Every finished task comes back as a short note: what was
  done, a summary, highlights, and how long it took. No code, no diffs.
- **Choose what is recorded.** In **Settings → Topics**, switch any topic off
  and AI Journal stores nothing about it from then on.
- **Topic groups.** Topics are gathered into groups such as *Vibe coding*,
  *Mail & Office* or *Smart home* for History, Stats and exports (see
  [Topic groups](#topic-groups)).
- **Works alongside the Omarchy bar widget.** Maprisma AI Journal shares the
  same SQLite work log (`~/.local/share/ai-monitor/ai-monitor.sqlite3`) and
  settings (`~/.config/ai-monitor/config.json`) with
  [omarchy-ai-monitor](https://github.com/uBruckhaus/omarchy-ai-monitor) and
  recognizes agents already connected through the plugin without adding
  duplicate server entries.
- **Built-in Help in 8 languages** (English, German, French, Spanish, Italian,
  Portuguese, Dutch, Polish), with a 3-step start.

## Getting started in 3 steps

1. Open **Maprisma AI Journal** and go to the **Map** tab.
2. Drag your AI agent onto AI Journal in the middle (or click the agent and
   press **Connect**; Codex and Goose show copy-and-paste guides instead).
   Close the agent and start it again so it notices the change.
3. Work as usual. When the agent finishes a task, it writes a short note, and
   the task appears under **Today**, **History**, and **Stats**.

Supported agents:
- **One-click Connect / Disconnect / Undo:** Claude Code, Antigravity, Gemini CLI,
  OpenCode, GitHub Copilot CLI, and LM Studio.
- **Manual copy-and-paste guide:** Codex and Goose.

## What is stored, and who can read it

- **Recorded in the work log** (`~/.local/share/ai-monitor/ai-monitor.sqlite3`,
  folder `0700`, files `0600`):
  - `title`, `topic`, `description`, `summary`, `highlights`, `tags`
  - `status`, `outcome` (`done`, `partial`, `cancelled`, `auto_closed`)
  - `agent`, `model`, `client`, `language`
  - `started_at`, `updated_at`, `ended_at`, `paused_at`, `active_seconds`
  - `input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens`, `cost_usd` (only when reported by the agent and enabled in Settings)
  - `revision` (optimistic concurrency guard for UI-only edit/delete; schema v6 trigger also advances on usage imports)
  - `billing` and `billing_plan` (payment type snapshot copied from your
    Settings when the task starts)
  - Optional Developer mode Git/GitHub context (schema v4): `repo_name`,
    `repo_branch`, `git_base_sha`, `git_head_sha` (validated 7–40 hex chars),
    and `github_url` (validated `https://` GitHub, GitLab, or Codeberg URL)
- **Secret redaction:** Text matching common secret shapes (PEM private keys,
  URL credentials, Bearer tokens, `sk-…`, `ghp_…`/`github_pat_…`, `AIza…`,
  `xox?-…`, `AKIA…`/`ASIA…`, `hf_…`, JWTs, and long tokens/passwords after
  `key`/`token`/`secret`/`password` keywords) is replaced with `[REDACTED]`
  before anything is stored.
- **Settings:**
  - Work-log settings shared with the Omarchy plugin:
    `~/.config/ai-monitor/config.json` (`ui_mode`, `retention_days`, `billing`,
    `muted_topics`, `agents_read_history`, `topic_groups`; `0600`, atomic
    writes; a damaged or unsafe file is never overwritten).
  - App window preferences (language, saved window size):
    `~/.config/maprisma/ai-monitor.json` (`0600`).
  - Shared Maprisma window transparency/blur style:
    `~/.config/maprisma/windows.json` (read-only).
- **Markdown and CSV exports:** Saved only when you click **Save** or **Save
  as CSV** on History, to `~/Documents/AI Monitor/ai-monitor-<date>.md` or
  `.csv` (folder `0700`, file `0600`). Both follow what History shows
  (range, topic, agent and group filters).

### Topic groups

Every task belongs to a **topic group**, worked out from its topic each time
the history is shown (nothing extra is stored in the work log, so changes apply
to past tasks at once):

1. a topic **pinned** to a group goes there (*Put into group…* on a History
   card, **Sort now**, or the group picker in Settings → Topics);
2. otherwise the first group whose **rule** matches (topic, title or agent
   *contains* / *is* / *matches pattern*);
3. otherwise **Uncategorised**.

Eight default groups with simple rules are built in (Vibe coding, Mail &
Office, Images & Media, PC setup & System, Writing, Research & Learning, Smart
home, Planning & Personal). **Settings → Topic groups** adds, renames, colours,
orders and deletes groups and edits pinned topics and rules; **Reset to default
grouping** removes your changes (the `topic_groups` key in `config.json`; other
settings stay). History and Stats can be filtered to one group; Stats adds *By
group*, *Groups by week*, *This period vs last* and *Group × agent*, and the
daily chart can be coloured by agent or by group. **Save** (Markdown) and
**Save as CSV** both follow the History filters (range, topic, agent, group).
CSV writes one row per task of the range (with its group, oldest first, at most
50,000 rows) for spreadsheets; costs are plain decimals, line breaks stay inside
quoted cells, and text that starts with `=`, `+`, `-` or `@` is prefixed with
`'` so spreadsheets never run it as a formula. The Omarchy plugin reads and
writes the same groups: both apps change `config.json` only while holding a
lock on `config.json.lock`, refuse settings over 64 KiB (at most 1000 pinned
topics), accept the same small set of pattern rules (no `\b`, `\w`, look-arounds
or nested repeats) and leave groups written by a newer version alone until you
reset them. Connected assistants with read
access can filter `work_list` / `work_report` by `group` and use
`group_by: "group"`.

### What a connected assistant can do (MCP server)

AI Monitor makes **no network connections**. Connected agents talk to the
bundled stdio MCP server (`maprisma-ai-monitor-mcp`, or
`Maprisma-AI-Journal.AppImage mcp`).

| Surface | Always (default: write-only) | Only with **Settings → Assistants may read the history** (`agents_read_history: true`) |
| --- | --- | --- |
| **Tools** | `work_start`, `work_update`, `work_finish`, `work_log`. `work_update` and `work_finish` can only touch works started by the same server process (`owner_pid` + `owner_starttime`); errors never name other works, and write results omit `billing` and `billing_plan`. | `work_list`, `work_report`: exposes **every** work of **every** agent including `id`, `title`, `topic`, `description`, `summary`, `highlights`, `tags`, `status`, `outcome`, `agent`, `model`, `client`, `language`, `started_at`, `updated_at`, `ended_at`, `paused_at`, `active_seconds`, `input_tokens`, `output_tokens`, `cost_usd` (cost), and `billing` / `billing_plan` (payment type). |
| **Resources** | none | `aimonitor://active`, `aimonitor://recent` (same fields as above) |
| **Prompts** | `finish_and_summarize` (fixed text, no work data) | `work_digest` |

- The `agents_read_history` switch is off by default and is re-read from
  `config.json` on **every** tool, resource, and prompt request.
- Switching it **on** counts immediately for new tool lists and read requests
  (assistants that cache tool lists see the new read tools after restarting).
- Switching it **off** refuses reading immediately with a fixed message and no
  data. A missing, damaged, symlinked, foreign-owned, or group/other-writable
  `config.json` always counts as off.
- What an assistant reads enters its context and may be sent to its provider.

### Agent settings files touched by Connect / Disconnect / Undo

Agent files are inspected **only while the window is active** (never while
hidden) and are modified **only** when you click Connect, Disconnect, or Undo
for that single agent (close and restart Claude Code or other running agents
after connecting so they pick up the new MCP server cleanly):

| Agent | MCP entry (`ai-monitor`) | Rule block (`<!-- ai-monitor:start -->` … `<!-- ai-monitor:end -->`) |
| --- | --- | --- |
| Claude Code | `~/.claude.json` (`mcpServers`); `~/.claude/settings.json` (`permissions.allow` for the 4 write-only logging tools only) | `~/.claude/CLAUDE.md` |
| Antigravity | `~/.gemini/config/mcp_config.json` (`mcpServers`) | `~/.gemini/GEMINI.md` |
| Gemini CLI | `~/.gemini/settings.json` (`mcpServers`) | `~/.gemini/GEMINI.md` |
| OpenCode | `~/.config/opencode/opencode.json` (`mcp`; `opencode.jsonc` is reported for manual setup) | `~/.config/opencode/AGENTS.md` |
| GitHub Copilot CLI | `~/.copilot/mcp-config.json` (`mcpServers`) | `~/.copilot/copilot-instructions.md` |
| LM Studio | `~/.lmstudio/mcp.json` (`mcpServers`) | none |
| Codex (manual) | `~/.codex/config.toml` (`[mcp_servers.ai-monitor]`) | `~/.codex/AGENTS.md` |
| Goose (manual) | `~/.config/goose/config.yaml` (`extensions.ai-monitor`) | `~/.config/goose/.goosehints` |

JSON files are edited in place as exact text spans (unrelated keys and
formatting stay byte-identical), with a one-time `<file>.ai-monitor.bak` backup
(`0600`, which you can delete at any time if you later rotate keys in that
file) and busy-file checks. Symlinks, foreign-owned, group/other-writable,
oversized, or damaged files are never modified.

## Installing

### Release archive (recommended — includes COSMIC applet & KDE/Hyprland tray)

```sh
sha256sum -c maprisma-ai-monitor-*-x86_64.tar.gz.sha256
tar -xzf maprisma-ai-monitor-*-x86_64.tar.gz
cd maprisma-ai-monitor-*
./install.sh
```

`install.sh` installs into `~/.local/opt/maprisma-ai-monitor`, links the
binaries into `~/.local/bin`, writes desktop entries with absolute paths into
`~/.local/share/applications`, installs the KDE/Hyprland tray autostart entry
into `~/.config/autostart`, and installs the icons into
`~/.local/share/icons/hicolor`. Run `./uninstall.sh` to remove them (your work
log and settings are kept).

### Windows portable zip

Download `Maprisma-AI-Journal-Windows-x64.zip` from the latest GitHub Release,
extract it to a folder of your choice, and run `maprisma_ai_monitor.exe`. The
bundled `maprisma-ai-monitor-mcp.exe` sits alongside it for MCP connections.

### Portable AppImage

```sh
sha256sum -c Maprisma-AI-Journal-*-x86_64.AppImage.sha256
chmod +x Maprisma-AI-Journal-*-x86_64.AppImage
./Maprisma-AI-Journal-*-x86_64.AppImage
```

To also run the KDE/Hyprland system-tray icon directly from the AppImage:

```sh
./Maprisma-AI-Journal-*-x86_64.AppImage tray
```

## Desktop compatibility

- **COSMIC, KDE Plasma, and Hyprland:** Live palette, light/dark mode, accent,
  fonts, and corner radius via `maprisma-kit`; GTK header bar follows dark/light
  mode; single-instance `com.maprisma.AiMonitor` with `--toggle`;
  `windows.json` Solid / Transparent / Glassy / Follow styles (following
  Omarchy toggles on Hyprland and `theme_blur` on KDE/COSMIC); `Esc` steps back
  through overlays before hiding; `1`–`4` switch tabs, `?` opens Help, `F12`
  saves a PNG screenshot into `~/Pictures/Maprisma AI Monitor`.
- **Panel & tray icons (`bar/`):** Optional Rust bar icons bundled with every
  release:
  - **COSMIC:** `maprisma-ai-monitor-applet` (`io.github.ubruckhaus.CosmicMaprismaAiMonitor.desktop`)
  - **KDE Plasma & Hyprland:** `maprisma-ai-monitor-tray` (`org.kde.StatusNotifierItem`, autostart desktop entry `OnlyShowIn=KDE;Hyprland;`)
  - Both highlight while an agent is active, show live tasks in their tooltip,
    toggle the window on click (`maprisma-ai-monitor --toggle`), and poll only
    the AI Monitor SQLite database (`maprisma-ai-monitor-mcp --bar-status`) —
    never reading agent config files.

## Building from source

Requires Flutter/Dart SDK (3.8+), Rust toolchain (for `bar/`), GTK3 development headers, and `libsqlite3`:

```sh
# Run pure-Dart core tests (store, MCP server, connect, reports, model)
(cd packages/maprisma_ai_monitor_core && dart pub get && dart analyze && dart test)

# Run Rust bar applet/tray unit tests
(cd bar && cargo test --no-default-features)

# Run Flutter UI & desktop theme tests
(cd flutter_app && flutter pub get && flutter analyze && flutter test)

# Build release tarball (dist/maprisma-ai-monitor-<ver>-x86_64.tar.gz)
tools/build-release.py

# Build AppImage (dist/Maprisma-AI-Journal-<ver>-x86_64.AppImage)
packaging/build-appimage.py
```

## License

MIT — see [LICENSE](LICENSE).
