# Maprisma AI Monitor — Implementation Plan

Status: **Draft plan for review** (nothing built yet).  
Source of truth: `omarchy-ai-monitor` v0.1.1 (`4c20824`) and `docs/HANDOFF-agy.md`.  
Target: standalone desktop app for all Maprisma desktops (COSMIC, KDE Plasma, Hyprland/Omarchy, generic Wayland/X11), published on GitHub under the `maprisma` org.

---

## 1. Stack Recommendation

### Recommendation: **Flutter (`flutter_app/`) + pure-Dart core (`packages/maprisma_ai_monitor_core`)** — with an optional lightweight Rust `bar/` applet/tray (same pattern as `maprisma-my-apps`, `maprisma-price-watch`, and `maprisma-radio`).

#### Weighted comparison for *this* app

| Criterion | Flutter + pure-Dart `*_core` (+ optional Rust `bar/`) | Rust + `libcosmic` (`iced`) | Winner for AI Monitor |
|---|---|---|---|
| **1. Map with drag & drop** | First-class: `CustomPainter` for connection lines, dashed rings, and pulsing active-agent glow; `GestureDetector` / `AnimatedPositioned` for 60 fps drag-to-hub (connect), pull-away (disconnect), spring-back, hover tooltips, and exact `mapGeometry` / `dropAction` parity. Already proven in `maprisma`. | Requires a custom `iced::widget::canvas::Program` with manual pointer hit-testing, custom drag/spring physics, and manual hover tooltips; notably more boilerplate and harder to keep smooth beside a resizable side card. | **Flutter** |
| **2. Charts & timelines** | `CustomPainter` + `LayoutBuilder` + `Tooltip` handle the 24-hour 2-lane overlap timeline (`dayBlocks`), 7d/30d stacked daily bars (`dailyBars`), KPI cards, and the 680 px two-column responsive breakpoint cleanly, with deterministic widget tests. | Custom `canvas` works for static bars, but per-block hover tooltips and clickable timeline blocks need custom hit-testing and overlay positioning. | **Flutter** |
| **3. MCP server binary** | `dart compile exe` builds a standalone native AOT binary (`bin/maprisma-ai-monitor-mcp`, ~7 MB, ~15–25 ms startup, zero Flutter/GTK deps) directly from `packages/maprisma_ai_monitor_core`. Proven by `maprisma-dev-monitor` (`mcp serve`) and `maprisma-price-watch`. | Single ~3–5 MB native binary (~5 ms startup) via `rusqlite`. Slightly leaner per spawned agent process. | **Tie / slight edge Rust** (both are fast native stdio binaries; Dart keeps 100% shared store/sanitizer code with the GUI) |
| **4. Tray / bar applet** | Flutter cannot run a lightweight panel applet directly, so Maprisma uses a tiny dedicated `bar/` Rust crate (`bar/applet` for COSMIC panel + `bar/tray` for KDE/Hyprland SNI tray, using `maprisma-kit-rs` `present` feature). Proven in `maprisma-my-apps`, `maprisma-radio`, `maprisma-price-watch`. | Same language as the main app; no secondary toolchain in the repo. | **Rust** (though the hybrid `bar/` pattern is already standard across 3 Flutter Maprisma apps, and tray can be deferred if Decision #5 says "later") |
| **5. Sharing SQLite store with Python plugin** | `package:sqlite3` (`^2.9.4`, already proven in `maprisma-price-watch`) binds system `libsqlite3.so` via FFI and supports WAL, `busy_timeout`, `PRAGMA user_version`, `PRAGMA secure_delete`, `wal_checkpoint(TRUNCATE)`, and deterministic custom SQL functions (`db.createFunction` for `aim_topic_key` / `aim_topic_loose`). Requires a small full-Unicode casefold table in Dart so `topic_key` matches Python's `str.casefold()` byte-for-byte (e.g. `ß` → `ss`). | `rusqlite` supports WAL, busy timeout, pragmas, and scalar functions equally well; also needs a full-Unicode casefold helper to match Python's `str.casefold()`. | **Tie** |
| **6. Kit maturity & Maprisma conventions** | `maprisma-kit` (`v0.3.5`, SHA `852cb6d16ae954f802e02e5ba8a832f4dd3c1636`) **already ships almost every cross-cutting requirement**: `PrivateFolder`, `atomicPrivateWrite`, `readRegularNoFollow`, `statx` identity checks (`O_NOFOLLOW`, `O_EXCL`, `0700`/`0600`), `whichCommand`, `MaprismaI18n` (8 languages), `window_style.dart` (`~/.config/maprisma/windows.json` Solid/Transparent/Glassy/Follow + RGBA runner), `EscFallback`, `WindowSizeKeeper`, F12 screenshot, and COSMIC-style `SettingsPage`/`SettingsSection`/`SettingsToggle`/`SettingsChoice` widgets. | `maprisma-kit-rs` (`v0.2.0`) covers `desktop`, `look`, `corners`, `window_size`, `shot`, `present`, `voice`, but currently **lacks** `~/.config/maprisma/windows.json` transparency/blur support (Rust monitor apps do not follow App windows), generic `PrivateFolder`/`O_NOFOLLOW` helpers outside `shot.rs`, and a shared 8-language i18n module. | **Flutter (decisive)** |
| **7. Startup time & footprint** | GUI cold start ~250–450 ms (~90–140 MB RSS); headless MCP server binary ~15–25 ms (~15–25 MB RSS). Because agents only spawn the lightweight AOT MCP binary and users open the diary window on demand, GUI startup is unobtrusive. | GUI cold start ~100–200 ms (~35–60 MB RSS); MCP binary ~3–5 ms (~5–8 MB RSS). | **Rust** |

#### Summary of why Flutter + pure-Dart core fits *this* app best

1. **UI complexity is visual and interactive:** The signature UX of AI Monitor is the draggable radial agent Map, the 2-lane 24-hour activity timelines, stacked 7d/30d charts, and a responsive 680 px two-column window. Flutter delivers all four with far less custom plumbing and full headless `WidgetTester` coverage.
2. **Exact alignment with Maprisma conventions:** `HANDOFF-agy.md` §6 explicitly calls for `~/.config/maprisma/windows.json` window styles (Solid / Transparent / Glassy / Follow the desktop), `maprisma_core_kit/files.dart`, `EscFallback`, `WindowSizeKeeper`, F12 screenshots, and 8-language i18n. All of those already exist and are battle-tested in `maprisma-kit` v0.3.5.
3. **Zero compromise on MCP speed or reliability:** Putting `store`, `mcp_server`, `connect`, and `reports` in a pure-Dart `maprisma_ai_monitor_core` package gives us one single codebase for both the GUI and a fast native AOT `maprisma-ai-monitor-mcp` binary (no Python runtime dependency, no GUI library linkage).
4. **Clean path for a bar icon/tray:** If Uwe wants a bar icon/tray (v1 or later), a small `bar/` Rust crate (`bar/applet` + `bar/tray`) matches `maprisma-my-apps` and `maprisma-price-watch` without dragging Flutter into a long-lived tray process.

*Note on the alternative:* If Uwe prefers **Rust + `libcosmic`** (e.g. to unify with the other `*monitor` apps like `maprisma-llm-monitor` and accept deferring `windows.json` transparency), the architecture, schema compatibility, MCP protocol, and milestones below translate cleanly to a Cargo workspace (`ai-monitor-core` library + `maprisma-ai-monitor-mcp` binary + `maprisma-ai-monitor` GUI + `tray`). We wait for Uwe's Decision #1 before scaffolding.

---

## 2. Architecture

### 2.1 Repository layout (Flutter + pure-Dart core)

```text
maprisma-ai-monitor/
├── docs/
│   ├── HANDOFF-agy.md
│   ├── plan.md
│   ├── SCHEMA.md                  # Additive SQLite schema contract (shared with plugin)
│   └── tasks/                     # Per-milestone task & review logs
├── packages/
│   └── maprisma_ai_monitor_core/  # Pure Dart (no Flutter dep); pinned to maprisma_core_kit v0.3.5 SHA
│       ├── bin/
│       │   └── maprisma_ai_monitor_mcp.dart  # Compiled via `dart compile exe` -> bin/maprisma-ai-monitor-mcp
│       ├── lib/
│       │   ├── maprisma_ai_monitor_core.dart
│       │   └── src/
│       │       ├── paths.dart         # XDG data/config/export paths + safe dir/file validation
│       │       ├── config.dart        # ~/.config/ai-monitor/config.json safe reader + atomic writer
│       │       ├── sanitize.dart      # Control-char strip, caps, secret redaction, mdEscape
│       │       ├── unicode_casefold.dart # Full Unicode casefold table matching Python str.casefold()
│       │       ├── topics.dart        # Exact fixed-point topicKey (with LRU cache) + topicLoose
│       │       ├── agents.dart        # AGENT_ALIASES, CLIENT_LABELS, LABEL_PATTERNS, agentKey/agentLabel
│       │       ├── proc.dart          # Bounded O_NOFOLLOW /proc/<pid>/stat field-22 reader (own uid only)
│       │       ├── store.dart         # SQLite WAL store (schema v3, migrations, CRUD, auto-close, prune)
│       │       ├── reports.dart       # today(), history(), stats(), atomic Markdown export
│       │       ├── mcp_server.dart    # Stdio JSON-RPC 2.0 MCP server (write-only default + read opt-in)
│       │       ├── json_span.dart     # In-place JSON text-span editor (byte-preserving insert/remove)
│       │       ├── connect.dart       # detect / connect / disconnect / undo / guide for all 8 agents
│       │       ├── model.dart         # Pure view logic ported from Model.js (geometry, drops, lanes, bars)
│       │       └── translations_generated.dart # Built from ~/Projects/omarchy-plugin-i18n/strings/aim/*.py
│       └── test/                      # Ported unit & integration tests (temporary HOME/XDG only)
├── flutter_app/                   # Flutter Linux desktop app; pinned to maprisma_ui + maprisma_core_kit
│   ├── linux/runner/              # RGBA visual runner (windows.json support) + WindowChannel
│   ├── lib/
│   │   ├── main.dart              # Entrypoint, WindowStyleWatcher, WindowSizeKeeper, F12 shot, EscFallback
│   │   ├── app_state.dart         # Polling controller (2s DB/WAL mtime, 60s orphans, 60s agents while open)
│   │   ├── theme.dart             # Desktop look + MaprismaStyleExtension + withWindowAlpha
│   │   ├── pages/
│   │   │   ├── map_page.dart      # Interactive radial Map + drag/drop + Agent detail/billing/guide card
│   │   │   ├── today_page.dart    # Live running tasks (1s clock) + today's finished cards
│   │   │   ├── history_page.dart  # Filters, per-day 2-lane timeline, Copy as text, Save Markdown
│   │   │   ├── stats_page.dart    # 7d/30d/all KPIs, stacked daily bar chart, agent/topic/billing tables
│   │   │   ├── settings_page.dart # Language, retention, topics mute/delete, read opt-in, clear all
│   │   │   └── help_page.dart     # 8-language built-in help (3-step start, privacy, billing, troubleshooting)
│   │   └── widgets/               # Reusable cards, timeline painter, bar chart painter, confirm strips
│   └── test/                      # Widget tests (pages, 680 px breakpoint, confirm-clear, plain-text, Esc)
├── bar/                           # (Optional: v1 or M7 per Decision #5) Rust COSMIC applet + SNI tray
├── tools/
│   ├── gen-translations           # Imports ~/Projects/omarchy-plugin-i18n/strings/aim/*.py + app deltas
│   └── build-release.py           # Tarball builder (Flutter bundle + AOT MCP binary [+ bar/])
└── packaging/
    ├── build-appimage.py          # Pinned appimagetool + AppRun routing `mcp` -> bin/maprisma-ai-monitor-mcp
    ├── com.maprisma.AiMonitor.desktop
    ├── com.maprisma.AiMonitor.svg
    └── aur/PKGBUILD               # AUR -bin package template
```

### 2.2 Core vs UI boundary (no Python helper subprocess needed)

In the Omarchy plugin, QML needed a long-running Python helper (`scripts/monitor.py`) because QML cannot open SQLite or make `O_NOFOLLOW` syscalls. In the Flutter app:

- **All business logic lives in `packages/maprisma_ai_monitor_core`:** `Store`, `ConfigStore`, `Reports`, `Connector`, `McpServer`, and pure view helpers (`Model`). None of them import Flutter.
- **No subprocess for UI ↔ DB:** `flutter_app` calls `maprisma_ai_monitor_core` directly, offloading potentially heavy operations (`connect.detect()` reading up to 8 MiB `~/.claude.json`, large `history`/`stats` queries, Markdown export) to a background Dart `Isolate` so the UI stays at 60 fps.
- **Live sync without `inotify` WAL pitfalls:** While the window is active/focused, `AppState` polls `(mtime, size)` of `ai-monitor.sqlite3`, `ai-monitor.sqlite3-wal`, and `config.json` every 2 s (matching the plugin's exact cadence). Only when a signature changes does it reload `today` / `stats7` / visible page data.
- **Privacy-respecting scan cadence:**
  - `connect.detect()` runs **only while the window is open** (on window open, explicit Refresh, Connect/Disconnect/Undo, and at most once every 60 s while open). When the window is minimized/hidden (or in any background tray), agent config files are **never** read.
  - `store.autoCloseOrphans()` runs once on startup and then at most every 60 s only while open works exist.
- **Clipboard:** Uses Flutter's built-in `Clipboard.setData` (GTK/Wayland clipboard API directly — no external `wl-copy` subprocess and zero sensitive data in `/proc/*/cmdline`).
- **Two separate config files, clear ownership:**
  - Shared work-log config: `$XDG_CONFIG_HOME/ai-monitor/config.json` (`retention_days`, `billing`, `muted_topics`, `agents_read_history`). Owned jointly with the Omarchy plugin; unknown keys are always preserved on write.
  - App UI preferences: `$XDG_CONFIG_HOME/maprisma/ai-monitor.json` (`language`, window size/position via `WindowSizeKeeper`). Window transparency is read from `$XDG_CONFIG_HOME/maprisma/windows.json` via `maprisma_ui/window_style.dart`.

### 2.3 SQLite schema v3 compatibility with the Omarchy plugin

Assuming Decision #2 keeps one shared store (recommended):

- **Paths & permissions:** `$XDG_DATA_HOME/ai-monitor/ai-monitor.sqlite3` (dir `0700`, DB/`-wal`/`-shm` `0600`). Verified with `O_NOFOLLOW`, regular-file, own-uid, and non-group/other-writable checks before opening via `sqlite3.open()`.
- **Pragmas on every connection:**
  - `PRAGMA busy_timeout = 5000`
  - `PRAGMA journal_mode = WAL` (verified == `"wal"`)
  - `PRAGMA synchronous = NORMAL`
  - `PRAGMA foreign_keys = ON`
  - Deterministic custom SQL functions registered on every connection: `aim_topic_key(text)` and `aim_topic_loose(text)` backed by a bounded LRU cache (512 entries, addressing Known Low #5).
- **Exact schema v3 (`PRAGMA user_version = 3`):**
  - `works` table with identical 25 columns (v1's 23 columns + v2's `billing`, `billing_plan`), identical indexes (`works_started_at`, `works_status`, `works_ended_at`), no SQL `CHECK` constraints.
  - `notes` table (`id`, `work_id REFERENCES works(id) ON DELETE CASCADE`, `ts`, `kind`, `text`) + index `notes_work(work_id, id)`.
  - `meta` table (`key TEXT PRIMARY KEY`, `value TEXT`).
  - v3 migration normalizes legacy raw MCP `CLIENT_LABELS` in `works.agent` (plus `_normalizeAgents` on open, matching `store.py`).
- **Additive-only migration rule:**
  - Migrations run inside `BEGIN IMMEDIATE` with a re-check of `PRAGMA user_version` under the write lock.
  - If `user_version > 3`, open as-is and **never** downgrade or fail.
  - Never drop or rename columns. Any future schema v4+ must be purely additive and documented in `docs/SCHEMA.md`.
- **Cross-implementation semantic parity:**
  - **Live time:** `active_seconds + max(0, now - updated_at)` when `status == 'active'`; every write folds elapsed time in; pause freezes; resume resets `updated_at`.
  - **Unicode casefold:** Dart's `toLowerCase()` does not fold `ß` → `ss` or multi-char Unicode folds. We include a small generated full-Unicode CaseFolding table (`unicode_casefold.dart`, derived from Unicode `CaseFolding.txt` C+F mappings) and run a cross-compatibility test against Python's `store.topic_key()` to guarantee identical keys across both writers.
  - **Secure deletion:** `clearAll()`, `deleteTopic()`, and muted-topic deletion enable `PRAGMA secure_delete = ON` for the delete transaction, restore `OFF`, and run `PRAGMA wal_checkpoint(TRUNCATE)` (ignoring transient busy errors).
  - **Cross-read/write test:** M1 includes an integration test that creates/mutates a DB with the plugin's `scripts/store.py` (when present) and reads/mutates it with Dart `Store`, and vice versa.

### 2.4 How Connect & the MCP server coexist with the Omarchy plugin

Both UIs write the exact same server key (`"ai-monitor"`), the exact same rule markers (`<!-- ai-monitor:start -->` … `<!-- ai-monitor:end -->`) and `RULE_BODY`, the exact same backup suffix (`<file>.ai-monitor.bak`), and the exact same state/journal files (`connect-state.json`, `connect-undo.json`) in `~/.local/share/ai-monitor/`.

#### 1. Recognizing both MCP server binaries (preventing duplicate entries or false "foreign" errors)

In `omarchy-ai-monitor` v0.1.1, `connect.py` classifies an existing `ai-monitor` entry as `"current"` / `"older"` only if its argv is a single absolute path ending in `scripts/ai-monitor-mcp`; anything else is `"foreign"`. To coexist smoothly:

- **In Maprisma AI Monitor's `connect.dart`**, `_entryKind()` classifies an existing `ai-monitor` entry into four states:
  1. `current` — matches this app's `serverCommand()` (and not disabled in OpenCode).
  2. `older` — an older path of our own `maprisma-ai-monitor-mcp` binary or AppImage `mcp` entrypoint (or disabled in OpenCode).
  3. `plugin` — the Omarchy plugin's `.../scripts/ai-monitor-mcp` launcher (same wire protocol, same DB, same `config.json`).
  4. `foreign` — anything else (untouched; Connect refuses with a readable message).
- **Coexistence behavior in Maprisma AI Monitor:**
  - `detect()` treats both `current` and `plugin` as **`connected: true`** (plus a non-intrusive metadata field `serverSource: "app" | "plugin"` so the agent card can inform the user if an agent is currently connected via the Omarchy plugin).
  - `connect()` on an agent already connected via `plugin` does **not** add a second server entry and does **not** overwrite a working plugin entry unless the user explicitly disconnects first (or clicks an optional "Switch to app server" action). If the plugin's binary path no longer exists on disk (e.g. plugin was removed), `connect()` seamlessly updates the `ai-monitor` entry in place to the app's server!
  - `disconnect()` cleanly removes either `current`, `older`, or `plugin` entries (and the shared rule block, respecting `GEMINI.md` sharing between Antigravity and Gemini CLI) and journals the action so Undo works.
- **Recommended tiny follow-up in `omarchy-ai-monitor` (post-0.1.1):** Teach `omarchy-ai-monitor/scripts/connect.py` `_entry_kind()` to likewise recognize `maprisma-ai-monitor-mcp` (and `[<Maprisma-AI-Monitor*.AppImage>, "mcp"]`) as a compatible AI Monitor server, so the Omarchy plugin never flags an app-connected agent as `"foreign"`.

#### 2. Stable MCP server path across install methods (Tarball / AUR / AppImage)

An AppImage mounts at an ephemeral `/tmp/.mount_MaprisXXXXXX` directory that vanishes when the window closes — registering that mount path in `~/.claude.json` would break every agent as soon as the app exits.

- **Tarball / AUR / system install:** `serverCommand()` returns `["<resolved-install-dir>/bin/maprisma-ai-monitor-mcp"]` (e.g. `/usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp`).
- **AppImage:** `AppRun` routes `mcp` directly to `exec "$here/usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp"` (identical to `maprisma-dev-monitor`), and `serverCommand()` checks `Platform.environment['APPIMAGE']` (verified absolute, regular file, executable, own/root uid) and registers `["<APPIMAGE>", "mcp"]` — **never** a `/tmp/.mount_*` path. The Map guide/card notes that moving or renaming the AppImage requires re-connecting.
- **Alternative (Decision #3):** If Uwe instead prefers reusing a standalone Python server script, `connect.dart` still works identically because `serverCommand()` is isolated in one function. Our recommendation is the **app's own native Dart AOT server** (`maprisma-ai-monitor-mcp`) so the app has zero Python runtime dependency on minimal distros and shares 100% of `store.dart` / `sanitize.dart` / `config.dart` code.

#### 3. Identical wire protocol & opt-in enforcement

`maprisma-ai-monitor-mcp` speaks the exact same stdio JSON-RPC 2.0 MCP protocol (`2025-06-18`, `2025-03-26`, `2024-11-05`), tool names, JSON schemas, `instructions`, `READ_REFUSAL`, `NOT_RECORDED_TEXT`, `aimonitor://active|recent`, `finish_and_summarize`, `work_digest`, line/batch/payload caps, and per-request `agents_read_history` config check as `scripts/mcp_server.py`.

### 2.5 Cross-Desktop Compatibility (KDE Plasma, COSMIC, Hyprland)

Maprisma AI Monitor must behave like a native first-class Maprisma app on **COSMIC**, **KDE Plasma 6**, and **Hyprland (including Omarchy)**, with zero desktop-specific breakage:

1. **Accurate desktop detection (stale-env safe):**
   - Copy the family's byte-identical `linux/runner/desktop_session.h` (`maprisma_on_hyprland()`) and use `maprisma_core_kit/desktop.dart` (`detectDesktop()`): `XDG_CURRENT_DESKTOP` always takes precedence; `HYPRLAND_INSTANCE_SIGNATURE` only counts when `$XDG_RUNTIME_DIR/hypr/<sig>/.socket.sock` actually exists (preventing stale Hyprland env vars in `systemd --user` from misclassifying COSMIC or KDE sessions).
2. **Live desktop look, fonts, corners & titlebar:**
   - Read live palette, light/dark mode, accent, font, and corner radius via `maprisma_core_kit/desktop.dart` (`readDesktopLook()`):
     - **COSMIC:** COSMIC v1/v2 RON theme + accent + corner radius + GTK fonts.
     - **KDE Plasma:** `~/.config/kdeglobals` palette + accent + fonts.
     - **Hyprland / Omarchy:** Maprisma Shell `scheme.json` / Omarchy palette + `HyprRounding` + GTK fonts.
   - Sync the GTK header bar dark/light preference via `WindowChannel.titlebar(isDark)` (`gtk-application-prefer-dark-theme`) on all three desktops.
3. **See-through windows & blur (`~/.config/maprisma/windows.json`):**
   - Configure `linux/runner/my_application.cc` with `gdk_screen_get_rgba_visual`, `gtk_widget_set_app_paintable(TRUE)`, and `fl_view_set_background_color` alpha `0` (main window only; header bar stays solid).
   - Wrap `MaterialApp` in `WindowStyleWatcher` + `withWindowAlpha(theme, alpha)` so `Solid` (1.0), `Transparent` (0.9), `Glassy` (0.6), and `Follow the desktop` work everywhere:
     - **Omarchy/Hyprland:** follows `toggles/hypr/window-opaque.lua` / `window-glassy.lua`.
     - **KDE Plasma & COSMIC:** follows `theme_blur` (set by Maprisma Theme when KWin/COSMIC blur is active).
   - Never hardcode opaque page backgrounds; dialogs, menus, and dropdowns stay solid.
4. **Window sizing, placement & single-instance `--toggle`:**
   - Use `WindowChannel` + `WindowSizeKeeper` (+ `WindowPlaceKeeper` on Hyprland) with `resize_clamped` (min `420×320`, clamped to `gdk_monitor_get_workarea`).
   - Respect Hyprland's GDK state quirk in `window_geometry()`: on **Hyprland**, only `FULLSCREEN` blocks saving the size (Hyprland marks floating windows `MAXIMIZED | TILED` too); on **KDE Plasma** and **COSMIC**, `FULLSCREEN | MAXIMIZED | TILED` all prevent overwriting the user's restored floating size.
   - Single-instance `GApplication` (`com.maprisma.AiMonitor`) with `--toggle` action, `g_set_prgname(APPLICATION_ID)`, `gtk_window_set_icon_name(window, APPLICATION_ID)`, and matching `StartupWMClass=com.maprisma.AiMonitor` in the `.desktop` entry so taskbar/dock icons and window matching work cleanly on KDE, COSMIC, and Hyprland.
5. **Wayland & X11 clipboard without external tools:**
   - Use Flutter's `Clipboard.setData` directly — works on COSMIC, KDE Plasma, Hyprland, and X11 without requiring `wl-copy` to be installed.
6. **No Omarchy-only assumptions in core or UI:**
   - Core paths (`$XDG_DATA_HOME/ai-monitor`, `$XDG_CONFIG_HOME/ai-monitor`, `~/Documents/AI Monitor`) and MCP/Connect logic have zero dependency on Omarchy files or `hyprctl`.
   - If the optional `bar/` Rust applet/tray is added (Decision #5), verify COSMIC 1.12 compatibility (`cosmic-1.12-libcosmic-applets` advisory in Dev Monitor) and use `maprisma-kit-rs` `present` (KWin D-Bus script on KDE, `hyprctl` on Hyprland).

---

## 3. Milestones

Each milestone is small, independently testable, and finishes with scoped tests + cross-review (`docs/tasks/<nr>-<name>.md`) before moving to the next.

### M1 — Core store, sanitizing, config & reports (`packages/maprisma_ai_monitor_core`)
- **Scope:**
  - Scaffold `packages/maprisma_ai_monitor_core`, pin `maprisma_core_kit` (`v0.3.5` 40-char SHA), add `sqlite3: ^2.9.4`, `path`, `crypto`.
  - Implement `paths.dart`, `config.dart` (safe `O_NOFOLLOW`/uid/mode/64 KiB read + atomic `0600` write preserving unknown keys, never overwriting unusable config), `sanitize.dart` (control chars, length caps, all 12 secret patterns, `mdEscape`), `unicode_casefold.dart`, `topics.dart` (fixed-point `topicKey` with 512-entry LRU cache + `topicLoose`), `agents.dart`, `proc.dart` (`/proc/<pid>/stat` field 22, own uid only), `store.dart` (schema v3, additive migrations, CRUD, strict `owner_starttime` in `_resolve`, `autoCloseOwned`, `autoCloseOrphans`, `prune`, `clearAll`, `topicCounts`, `deleteTopic`), and `reports.dart` (`today`, `history`, `stats`, atomic Markdown export to `~/Documents/AI Monitor`).
  - Document schema compatibility in `docs/SCHEMA.md`.
- **Acceptance tests (ported from `tests/test_store.py` [100 cases] + `tests/test_reports.py` [24 cases] + config parts of `tests/test_monitor.py`):**
  - Sanitization & secret redaction (all 12 patterns, PEM, URL creds, Bearer, `sk-`, `ghp_`/`github_pat_`, `AIza`, `xox`, `AKIA`/`ASIA`, `hf_`, JWT, keyword tokens, password assignments, surrogates, bidi/control chars, length caps).
  - Topic keys: exact vs loose (`"Q&A"` ≠ `"QA"`), full Unicode casefold (`"Straße"` == `"STRASSE"`), fixed-point stability, LRU cache hit/eviction, muted topics drop on start/log/update/finish/auto-close with `secure_delete`.
  - Owner-only `_resolve` including strict `owner_starttime` (Known Low #3: missing `owner_starttime` never matches a row with a stored `owner_starttime`).
  - Schema v1→v2→v3 migrations, opening a synthetic schema v4 DB without downgrade, and cross-compatibility test reading/writing a DB alongside `omarchy-ai-monitor/scripts/store.py`.
  - `O_NOFOLLOW`, symlink, foreign-owner, group/other-writable refusal on data dir, DB, WAL/SHM, `config.json`, and export dir/file.
  - `today`, `history`, `stats` (7d/30d/all, >100 works rollup, `by_billing` per plan), and atomic Markdown export with escaping.

### M2 — Native MCP server (`bin/maprisma_ai_monitor_mcp.dart`)
- **Scope:**
  - Implement `mcp_server.dart` + `bin/maprisma_ai_monitor_mcp.dart` (compilable with `dart compile exe`).
  - Protocol versions `2025-06-18`, `2025-03-26`, `2024-11-05`; streaming 512 KiB line cap without buffering oversized lines; batch ≤ 32; structured payload cap 256 KiB; text cap 64 KiB; stdout protocol-only, sanitized stderr logs.
  - Write-only default (`work_start`, `work_update`, `work_finish`, `work_log`, prompt `finish_and_summarize`).
  - Per-request `agents_read_history` check gating `work_list`, `work_report`, `aimonitor://active`, `aimonitor://recent`, `work_digest`; fixed `READ_REFUSAL` before arg validation or store access when off.
  - Strip `billing` / `billing_plan` from write tool structured results (`_ownWork`).
  - Startup: `autoCloseOrphans()` + `prune()`. Shutdown (stdin EOF / SIGTERM): `autoCloseOwned(pid, ownStarttime)`.
- **Acceptance tests (ported from `tests/test_mcp_server.py` [66 cases]):**
  - Initialize, ping, unknown methods, malformed JSON, NaN/Infinity rejection, oversized lines (>512 KiB) discarded cleanly, batches (>32 rejected).
  - Write-only default: read tools/resources/prompts hidden from `*/list` and return exact `READ_REFUSAL` with zero data when called directly.
  - Live toggle of `agents_read_history` in `config.json` takes effect on the very next request (both turning on and turning off).
  - Cross-connection isolation: second server process cannot update/finish/mute-delete first process's work; unknown & foreign ids return identical error; write results omit `billing`/`billing_plan`.
  - Muted topic returns `isError: false` with `NOT_RECORDED_TEXT` and never lists muted topics.
  - Compiled AOT binary smoke test over real stdin/stdout pipes verifying EOF auto-close and exit code 0.

### M3 — Agent connector, JSON span editor & Undo (`connect.dart`, `json_span.dart`)
- **Scope:**
  - Implement `json_span.dart` (strict JSON parser + byte-preserving span insert/remove preserving formatting, indentation, colon spacing, key order; rejects comments, duplicate keys, non-object containers).
  - Implement `connect.dart` for all 8 agents (`claude`, `agy`, `gemini`, `opencode`, `copilot`, `lmstudio` auto; `codex`, `goose` manual):
    - `detect`, `connect`, `disconnect`, `undo`, `guide`, `serverCommand`.
    - Coexistence with `omarchy-ai-monitor` (`plugin` vs `current` vs `older` vs `foreign` detection, shared rule markers, shared `connect-state.json` & `connect-undo.json`).
    - Safe file checks (`O_NOFOLLOW`, regular file, own uid, non-group/other-writable, 8 MiB Claude / 1 MiB others, nearest-ancestor dir check), `.ai-monitor.bak` (write-once with cleanup on failure), busy check (inode/size/mtime re-check + 1 retry), shared `GEMINI.md` guard, `opencode.jsonc` detection.
    - AppImage `$APPIMAGE` resolution (never registers `/tmp/.mount_*`).
  - Also implement `model.dart` (pure view logic from `Model.js`).
- **Acceptance tests (ported from `tests/test_connect.py` [51 cases] + `tests/test_model.js` [65 assertions]):**
  - Byte-identical round-trip (connect → disconnect) for every auto agent's JSON formatting (minified, 2-space, 4-space, tabs, existing container, missing container, created file deleted on disconnect).
  - Backup creation once, busy-file retry and failure, symlink/foreign-owner/world-writable/oversized/duplicate-key/JSONC/damaged-rule-block refusals.
  - Shared `GEMINI.md` kept while the other Gemini/Antigravity agent is connected; removed when last disconnects.
  - Coexistence tests: detecting a plugin-connected agent as connected, disconnecting it cleanly, not duplicating entries, refusing truly foreign `ai-monitor` entries, and AppImage `$APPIMAGE` vs `/tmp/.mount_*` path guard.
  - Full `model.dart` test suite matching `test_model.js` (agent matching, colors, ring, `mapGeometry`, `dropAction`, `liveSeconds`, `clock`, `dayBlocks` 2-lane overlap, `dailyBars`, `collect`, `signature`).

### M4 — Flutter shell & core pages (`Map`, `Today`, `History`, `Stats`)
- **Scope:**
  - Scaffold `flutter_app/` pinned to `maprisma_ui` + `maprisma_core_kit` (`v0.3.5` SHA), configure Linux runner (`linux/runner/desktop_session.h` + `my_application.cc` with RGBA visual, single-instance `--toggle`, `g_set_prgname(APPLICATION_ID)`, Hyprland vs KDE/COSMIC `window_geometry()` state handling, `resize_clamped`), live `readDesktopLook()` (COSMIC RON / KDE `kdeglobals` / Hyprland `scheme.json`), `WindowChannel.titlebar(isDark)`, `WindowStyleWatcher` (`windows.json`), `WindowSizeKeeper` (+ `WindowPlaceKeeper` on Hyprland), `EscFallback`, F12 screenshot, and keyboard shortcuts (`1`–`4`, `?`, `Backspace`, `Esc`).
  - Build `AppState` (2 s DB/WAL/config mtime polling, 60 s orphan check while live works exist, 60 s `connect.detect()` **only while window is open**, background isolate offloading).
  - Build the 4 main pages with responsive 680 px two-column breakpoint:
    1. **Map:** interactive radial hub, drag-to-connect / pull-away-to-disconnect (plus click-to-select + Connect/Disconnect/× button), Undo bar, green activity glow + hover tooltip, Agent detail card (status, payment type editor with subscription plan, "What does this change?" / manual Codex & Goose copy guides with Copy buttons).
    2. **Today:** running tasks with live 1 s clock + finished today cards (expandable summary & highlights).
    3. **History:** time span / topic / agent filters, per-day 24h 2-lane overlap timeline with agent colours and tooltips, *Copy as text* (via `Clipboard.setData`), *Save* as Markdown to `~/Documents/AI Monitor`.
    4. **Stats:** 7d / 30d / all selector, KPI cards, 7d/30d stacked daily chart, breakdowns by agent, topic, and payment type (tokens & cost shown only when reported).
- **Acceptance tests (Flutter widget & state tests):**
  - Narrow (<680 px) and wide (≥680 px) layout tests without RenderFlex overflows.
  - Map drag-to-connect, pull-away-to-disconnect, spring-back, and Undo state transitions.
  - Plain-text rendering check: work titles/topics containing `<script>`, `<b>`, `&amp;`, and `"<>"` render literally and are never empty (Known Low #6).
  - Polling discipline test: `connect.detect()` is not called while window is inactive/hidden.
  - `window_style_test.dart` verifying Solid / Transparent / Glassy / Follow resolution.

### M5 — Settings, Topics, Read Opt-In, Help & 8-Language i18n
- **Scope:**
  - Create `tools/gen-translations` importing all 8 languages (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`) from `~/Projects/omarchy-plugin-i18n/strings/aim/*.py` plus app-specific deltas (removing Omarchy panel-position/pop-out strings, adding updated opt-in wording for Known Low #2) into `translations_generated.dart` using `MaprismaI18n`.
  - Build **Settings** page using `maprisma_ui/settings.dart`:
    - Language selector (System + 8 languages).
    - Keep history (`30`, `90`, `365` days, `Forever`; prunes immediately on shorten; shows readable warning and disables writes if `config.json` is damaged/unsafe).
    - **Topics:** list of kept + muted topics keyed by **hex UTF-8 ID** (never display text), *Recorded* switch per topic, and *"Also delete its N tasks…"* two-step confirm when muted with kept tasks.
    - **Assistants may read the history:** off by default, inline confirmation (*"Really allow reading?"*) before turning on, immediate save on turning off; hint clearly states that enabling counts immediately for new tool lists (Known Low #2).
    - **Clear all history…:** two-step confirmation; deletes finished works only.
    - **Confirm-state hygiene (Known Low #4):** switching pages, leaving Settings, toggling another topic, or receiving an external data update clears all open inline confirm prompts.
  - Build **Help** page in 8 languages: 3-step start, what is stored / privacy, billing disclaimer ("AI Monitor measures time, cannot check bills"), troubleshooting.
- **Acceptance tests (ported from `tests/test_monitor.py` [41 cases] + widget tests):**
  - Topics sent and matched by hex ID; `"Q&A"` and `"QA"` toggle/delete independently; markup-only topic `"<>"` displays as `"<>"` and can be muted/deleted.
  - Confirm prompts for Clear All, Delete Topic, and Read History require explicit second confirmation and are automatically cleared on navigation / view change / external refresh (Known Low #4).
  - Unusable `config.json` surfaces warning, blocks overwrites, keeps read opt-in off, skips pruning.
  - All 8 language catalogs load with zero missing keys (`tools/gen-translations` check) and contain no banned locality promises ("stays on this PC", "local only", "offline", "private").

### M6 — Packaging, README, Optional `bar/` Applet & Cross-Review
- **Scope:**
  - (If Decision #5 = v1) Add lightweight Rust `bar/` workspace (`bar/applet` for COSMIC panel + `bar/tray` for KDE/Hyprland SNI tray, pinned to `maprisma-kit-rs` `v0.2.0` `present` feature): green icon while any work is open (read-only SQLite poll), tooltip naming active task + agent, click launches/raises the Flutter window. Never reads agent config files.
  - Write `README.md` for normal users + developers, explicitly documenting **every field** exposed by the read opt-in (`title`, `topic`, `description`, `summary`, `highlights`, `tags`, `status`, `outcome`, `agent`, `model`, `client`, `language`, timestamps, `active_seconds`, tokens, `cost_usd`, `billing`, `billing_plan` — Known Low #1) and exact file read/write tables.
  - Add desktop entry (`com.maprisma.AiMonitor.desktop`), SVG icon, `tools/build-release.py` (tarball + SHA-256), `packaging/build-appimage.py` (pinned `appimagetool` + `AppRun` routing `mcp` subcommand), and `packaging/aur/PKGBUILD`.
  - Verify `flutter analyze`, `dart analyze`, all core + widget tests, and cross-desktop compatibility across **KDE Plasma, COSMIC, and Hyprland** (`readDesktopLook()` palettes/fonts/corners, `windows.json` styles including `theme_blur` on KDE/COSMIC and Omarchy toggles on Hyprland, single-instance `--toggle`, taskbar/dock icon matching, and `window_geometry()` save/restore).
  - Full Claude Code ↔ agy security & UX cross-review until CLEAN.
- **Acceptance checks:**
  - Clean `tools/build-release.py` + `packaging/build-appimage.py` build; AppImage launches both GUI and `AppImage mcp` stdio server; `connect.dart` refuses `/tmp/.mount_*` paths.
  - Manual README audit confirming Known Low #1 and zero banned locality claims.

---

## 4. Section 4 Security & Privacy Checklist

Every rule from `HANDOFF-agy.md` §4 (including all 6 Known Lows) is mapped to its concrete implementation and automated test:

| # | Rule (Section 4) | Implementation in Maprisma AI Monitor | Automated Test |
|---|---|---|---|
| 1 | **Write-only by default** (`work_start`, `work_update`, `work_finish`, `work_log`; read tools/resources/prompts gated by `agents_read_history: true`) | `mcp_server.dart` checks `config.agentsReadHistory()` on every `tools/list`, `tools/call`, `resources/list`, `resources/read`, `prompts/list`, `prompts/get`. Off by default; missing/unusable config = off. | `test/mcp_server_test.dart`: default off hides read items; toggle on/off takes effect immediately; damaged/symlinked config forces off. |
| 2 | **Fixed refusal with no data** when read opt-in is off | Checked before argument validation and store access; returns exact `READ_REFUSAL` (`isError: true`, no `structuredContent`) for `work_list`/`work_report`, `-32002` for resources, `-32602` for `work_digest`. | `test/mcp_server_test.dart`: calling read tools/resources/prompt while off with seeded works returns exact refusal and leaks zero work data. |
| 3 | **Owner-only writes** (`owner_pid` + `owner_starttime`), identical unknown/foreign error, no billing in write results | `store.dart` `_resolve()` requires matching `owner_pid` and strict `owner_starttime` match; unknown and foreign IDs raise identical `"That work was not started in this connection."`; `mcp_server.dart` `_ownWork()` strips `billing`/`billing_plan`. | `test/store_test.dart` & `test/mcp_server_test.dart`: cross-process update/finish/mute-delete refused with identical error; write result JSON lacks `billing`/`billing_plan`. |
| 4 | **Topic switch: exact fixed-point keys, hex ID in UI, loose filters only, muted stores nothing** | `topics.dart` `topicKey()` sanitizes, collapses spaces, full-Unicode casefolds, caps at 60, iterates up to 4× until fixed point; UI passes UTF-8 hex ID to mute/delete; `topicLoose()` used only in filter queries; muted topic aborts start/log and `secure_delete`s on update/finish/auto-close. | `test/topics_test.dart` & `test/store_test.dart`: `"Q&A"` ≠ `"QA"`, `"Straße"` == `"STRASSE"`, fixed-point idempotency, hex-ID mute/delete, muted work deleted on start/update/finish/orphan-close. |
| 5 | **Sanitizing & secret redaction before storage** | `sanitize.dart` strips surrogates/control/bidi chars, enforces per-field caps, and applies all 12 secret regexes (`pem_private_key`, `url_credentials`, `bearer`, `sk_key`, `github_token`, `google_api_key`, `slack_token`, `aws_access_key`, `huggingface_token`, `jwt`, `keyword_token`, `password_assignment`) before any SQLite insert/update. | `test/sanitize_test.dart`: unit tests for all 12 secret shapes, edge-near-cap redaction, control chars, multiline vs single-line, list caps. |
| 6 | **Files: `0700` dir, `0600` files, `O_NOFOLLOW`, owner/mode checks, atomic writes, never overwrite unsafe/damaged config** | Uses `maprisma_core_kit/files.dart` (`PrivateFolder`, `atomicPrivateWrite`, `readRegularNoFollow`, `statx` identity checks) for data dir, DB/`-wal`/`-shm`, `config.json`, `connect-*.json`, and export dir/files. `config.dart` refuses to overwrite unreadable/damaged/symlinked/foreign/writable `config.json`. | `test/store_test.dart`, `test/config_test.dart`, `test/reports_test.dart`: symlink, foreign-uid (mocked/stat check), group/world-writable, oversized (>64 KiB), corrupt JSON all refused without overwriting. |
| 7 | **Agent config files: touched only on Connect/Disconnect/Undo; in-place text splice; `.ai-monitor.bak`; safety checks; never read unless window is open** | `json_span.dart` edits exact spans; `connect.dart` enforces `O_NOFOLLOW`, own-uid, non-group/other-writable, 8 MiB/1 MiB caps, write-once `.ai-monitor.bak`, inode/size/mtime busy re-check; `AppState` invokes `connect.detect()` only while window is active/open. | `test/connect_test.dart` (round-trip byte identity, `.bak`, busy retry, symlink/mode/size/duplicate-key/JSONC refusals) + `flutter_app/test/app_state_test.dart` (no `detect()` when window inactive). |
| 8 | **Processes & network: zero network, argv-only (no shell), no private data in argv, clipboard without argv** | `maprisma_ai_monitor_core` does not import `dart:io` `HttpClient` or `maprisma_core_kit/net.dart`; zero shell invocations; Flutter `Clipboard.setData` writes clipboard in-process (never via argv). | Static grep check in CI/review (`HttpClient`, `Process.run` with `runInShell: true`, `sh -c`) + `test/no_network_check_test.dart`. |
| 9 | **UI text: plain text only** | All Flutter widgets use plain `Text(...)` / `SelectableText(...)` (never `Html`, `MarkdownBody` on untrusted data, or rich-text parsing of work fields). | `flutter_app/test/plain_text_test.dart`: renders payloads with HTML/Markdown/markup characters literally. |
| 10 | **Future AI summaries guard** | Not in v1. Recorded as an architectural invariant in `docs/plan.md` and `docs/SCHEMA.md`: if ever added, strictly loopback model server verified as owned by Uwe's uid, never a Pi/agent CLI helper. | N/A in v1 (enforced by zero-network invariant). |
| L1 | **Known Low #1: README lists every field exposed by read opt-in** | `README.md` privacy table explicitly enumerates `description`, `highlights`, `cost_usd`, `billing`, `billing_plan`, tags, model, client, language, timestamps, tokens. | M6 review checklist & `test/readme_contract_test.dart` verifying required field names appear in the read-opt-in section. |
| L2 | **Known Low #2: Opt-in hint states immediate effect for new tool lists** | Settings hint in all 8 languages states that switching on counts immediately for new tool lists (cached clients see it on restart) and switching off refuses at once. | `flutter_app/test/settings_page_test.dart` + translation key check across all 8 languages. |
| L3 | **Known Low #3: Strict missing `owner_starttime` in `_resolve`** | `_resolve()` requires `row.ownerPid == ownerPid && row.ownerStarttime == ownerStarttime` (strict equality; caller `null` never matches non-null row `owner_starttime`). | `test/store_test.dart`: caller with `owner_pid` and `owner_starttime: null` cannot resolve/update/finish a work that has a stored `owner_starttime`. |
| L4 | **Known Low #4: Clear stale confirm prompts across views / navigation** | Central confirm-state reset in `AppState` / `SettingsPage` on tab switch, Settings close, topic change, window hide, or external DB/config refresh. | `flutter_app/test/settings_page_test.dart`: open confirm prompt for Clear All / Delete Topic / Read Opt-In is cleared when switching tabs, closing Settings, or receiving a refresh event. |
| L5 | **Known Low #5: LRU cache for `topic_key` in SQL** | `topics.dart` wraps `topicKey` and `topicLoose` registered on SQLite in a bounded 512-entry LRU cache. | `test/topics_test.dart`: verifies cache hit equivalence, eviction bound (≤512 entries), and performance over repeated rows. |
| L6 | **Known Low #6: Markup-only topics must not display empty** | Because Flutter `Text` is inherently plain text, we do **not** strip `< > &` for display; `"Q&A"` shows as `"Q&A"` and `"<>"` shows as `"<>"` (never `""`). Empty after control-char stripping falls back to `"General"`. | `flutter_app/test/topics_display_test.dart` & `test/store_test.dart`: topic `"<>"` and `"&&&"` render non-empty in Today, History, Stats, and Settings → Topics and can be muted/deleted. |

---

## 5. Open Questions for Uwe

In addition to the 5 core decisions from `docs/HANDOFF-agy.md` §8 (summarized below with recommendations), there are 3 small scoping details to confirm before M1:

### Core decisions (from HANDOFF §8)
1. **Stack — Flutter or Rust?**  
   *Recommendation:* **Flutter + pure-Dart `maprisma_ai_monitor_core`** (with native AOT MCP binary, and optional Rust `bar/` applet/tray). Best fit for the draggable radial Map, 2-lane timelines, stacked charts, and `maprisma-kit` v0.3.5 (`windows.json`, `PrivateFolder`, 8-language i18n).
2. **Shared data with the Omarchy plugin?**  
   *Recommendation:* **Yes — one shared SQLite DB (`~/.local/share/ai-monitor/ai-monitor.sqlite3`) and `config.json` (`~/.config/ai-monitor/config.json`)** so Omarchy users can use the bar widget and desktop app side-by-side with identical diary data.
3. **MCP server — app's own compatible server or reuse plugin's Python server?**  
   *Recommendation:* **App's own compatible native AOT server (`maprisma-ai-monitor-mcp`)**, with Connect detecting an existing plugin entry as compatible (no duplicates) and an optional small follow-up in `omarchy-ai-monitor` so the plugin recognizes the app's binary too.
4. **Repo name and visibility:**  
   `maprisma/ai-monitor` — should it start **private** until M6 review is CLEAN, or **public** from the start?
5. **Tray / bar applet (`bar/applet` + `bar/tray`):**  
   Include in **v1 (M6)** or defer to **v0.2 (after the desktop app is reviewed and released)**? *(Recommendation: defer `bar/` to v0.2 so v1 ships cleanly and stays focused on the desktop app + MCP server, since Omarchy users already have the bar widget and COSMIC/KDE users can launch the app directly first — unless Uwe specifically wants the green running indicator in the COSMIC/KDE bar on day one.)*

### Additional clarifying questions
6. **AppImage MCP registration behaviour:** When launched from an AppImage, registering `[<APPIMAGE>, "mcp"]` works cleanly with zero extra files, but moving or renaming the AppImage breaks the agent's MCP path until re-connected. Is registering `[<APPIMAGE>, "mcp"]` (with a small note in the Map card) the right trade-off, or should the app offer a one-click install of the standalone MCP binary into `~/.local/bin/maprisma-ai-monitor-mcp`?
7. **Plugin coexistence PR:** Should we also schedule a tiny follow-up commit in `omarchy-ai-monitor` (post-0.1.1, after marketplace review `#17047` lands) so `omarchy-ai-monitor/scripts/connect.py` recognizes `maprisma-ai-monitor-mcp` instead of calling it `"foreign"`?
8. **Built-in Help & manual PDFs:** The plugin has an in-app Help page (in 8 languages) and no PDFs, whereas some Maprisma apps (`maprisma-price-watch`) also bundle 8 manual PDFs. Should v1 stick to the built-in 8-language Help page (matching the plugin) and skip PDFs?

PLAN READY FOR REVIEW
