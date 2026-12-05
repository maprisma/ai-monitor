# Handoff for Claude Code Cross-Review — Maprisma AI Monitor `v0.1.0`

**Repository:** `/mnt/Data/Projects/maprisma-ai-monitor` (`https://github.com/maprisma/ai-monitor`)  
**Source reference ported:** `/mnt/Data/Projects/omarchy-ai-monitor` v0.1.1 (commit `4c20824`)  
**Scope:** M1–M6 standalone Flutter/Dart Linux app + native stdio MCP binary + Rust COSMIC applet & KDE/Hyprland SNI tray (`bar/`) + tarball/AppImage packaging + `maprisma.com` listing.

---

## 1. Architecture Summary

- **`packages/maprisma_ai_monitor_core/`** (pure Dart, zero Flutter imports, pinned to `maprisma_core_kit` v0.3.5 SHA `852cb6d16ae954f802e02e5ba8a832f4dd3c1636`):
  - `lib/src/unicode_casefold.dart` — 297 Unicode casefold deltas matching Python `str.casefold()` byte-for-byte.
  - `lib/src/sanitize.dart` — control/bidi/lone-surrogate stripping preserving emoji, field caps, all 12 secret redaction regexes, `mdEscape`.
  - `lib/src/agents.dart`, `lib/src/topics.dart` — fixed-point `topicKey`, `topicLoose`, UTF-8 hex IDs, bounded 512-entry LRU cache.
  - `lib/src/paths.dart`, `lib/src/config.dart` — `$XDG_DATA_HOME/ai-monitor/ai-monitor.sqlite3` & `$XDG_CONFIG_HOME/ai-monitor/config.json` (`0700`/`0600`, `O_NOFOLLOW`, regular file/dir, own-UID, non-group/other-writable; never overwrites unsafe/damaged `config.json`).
  - `lib/src/store.dart` — SQLite WAL schema v3 shared with `omarchy-ai-monitor`, additive migrations v1→v2→v3, forward-compatible with v4+, strict `(owner_pid, owner_starttime)` ownership checks, `PRAGMA secure_delete = ON` + `wal_checkpoint(TRUNCATE)`.
  - `lib/src/reports.dart` — `todayReport`, `historyReport`, `statsReport`, atomic Markdown `exportReport`, and strictly read-only `barStatusSnapshot` (`openStoreReadOnly` with `PRAGMA query_only = ON`, no `chmod`/migrations/`UPDATE`, does not create missing DB, never reads agent configs).
  - `lib/src/mcp_server.dart` + `bin/maprisma_ai_monitor_mcp.dart` — JSON-RPC 2.0 stdio server (`dart compile exe`), write-only default, per-request `agents_read_history` check, fixed refusal before arg validation or DB access, 512 KiB streaming line cap, EOF/SIGTERM auto-close, and `--bar-status` read-only CLI mode.
  - `lib/src/json_span.dart`, `lib/src/connect.dart` — byte-preserving JSON span editor, 8 agents (6 one-click + Codex/Goose manual guides), Omarchy plugin coexistence (`server_source: 'plugin'`), AppImage `[APPIMAGE, 'mcp']` path guard, `.ai-monitor.bak` (`0600`), busy-file retry, LIFO undo journal.
  - `lib/src/model.dart` — pure port of `Model.js`.
- **`flutter_app/`** (Flutter Linux desktop app, pinned to `maprisma_core_kit` + `maprisma_ui` v0.3.5 SHA `852cb6d16ae954f802e02e5ba8a832f4dd3c1636`):
  - `linux/CMakeLists.txt` (`maprisma-ai-monitor`, `com.maprisma.AiMonitor`), `linux/runner/desktop_session.h`, `linux/runner/my_application.cc` (RGBA visual for `windows.json`, single-instance `--toggle`, `g_set_prgname(APPLICATION_ID)`, Hyprland vs. KDE/COSMIC `window_geometry()`, `resize_clamped`).
  - `lib/window.dart`, `lib/theme.dart` (`readDesktopLook()` + `withWindowAlpha()`), `lib/i18n.dart` + `lib/translations_generated.dart` (8 languages, 216 keys + 13 plurals generated via `tools/gen-translations`).
  - `lib/app_state.dart`, `lib/app.dart`, `lib/widgets/work_card.dart`, `lib/pages/{map,today,history,stats,settings,help}_page.dart`.
- **`bar/`** (Rust 2024 crate `maprisma-ai-monitor-bar`, `maprisma/libcosmic` rev `40d534c5d5a463cc473e0c9f01ad2da068b11bcd`, locked `bar/Cargo.lock`):
  - `maprisma-ai-monitor-tray` — KDE Plasma & Hyprland `org.kde.StatusNotifierItem` + `com.canonical.dbusmenu` (`zbus` 5 + `tokio`, single-instance `io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray`, auto-reregisters on watcher restart).
  - `maprisma-ai-monitor-applet` — COSMIC panel applet (`io.github.ubruckhaus.CosmicMaprismaAiMonitor`).
  - Both poll only DB/WAL/UI-prefs metadata (2 s tick, 60 s fallback) and call `maprisma-ai-monitor-mcp --bar-status` — **zero agent config reads, zero network calls**.
- **Packaging & Release:**
  - `tools/build-release.py` → `dist/maprisma-ai-monitor-0.1.0-x86_64.tar.gz` (+ `.sha256`, root-owned tar entries, bundles Flutter app + `bin/maprisma-ai-monitor-{mcp,applet,tray}` + desktop/autostart/icons).
  - `packaging/build-appimage.py` → `dist/Maprisma-AI-Monitor-0.1.0-x86_64.AppImage` (+ `.sha256`, pinned `appimagetool` + runtime SHA-256 verified, `AppRun` routes `mcp`, `tray`, `applet` directly without GUI startup).

---

## 2. Security, Privacy & Known-Low Audit Checklist

Please verify each invariant in your review:

1. **Zero network calls** across `packages/maprisma_ai_monitor_core/`, `flutter_app/`, and `bar/`.
2. **Zero banned locality promises** (`"stays on this PC"`, `"local only"`, `"never leaves"`, `"offline"`, `"private"`) in user-facing UI strings, `README.md`, `bar/src/i18n.rs`, and `/mnt/Data/Projects/Netcup/js/apps.js`.
3. **MCP read opt-in default-off & fail-closed:**
   - `config.json["agents_read_history"]` re-read on every tool/resource/prompt call (`mcp_server.dart`).
   - Refusal returned with a fixed string before argument validation or store access.
   - Missing, damaged, symlinked, foreign-owned, or group/other-writable `config.json` always evaluates as `false` and is never overwritten.
4. **Known Lows #1–#6 from `omarchy-ai-monitor` audit (all fixed upfront):**
   - **#1 (`README.md`):** Complete list of read-opt-in fields (`id` through `billing`/`billing_plan`) verified by `test/readme_contract_test.dart`.
   - **#2 (Translations):** Both `readHistoryHint` and `readHistoryConfirmHint` in all 8 languages explicitly list titles, topics, descriptions, summaries, highlights, tags, agent/model/client names, language, timestamps, duration, token counts, cost, payment type, and plan name (enforced by per-field test in `flutter_app/test/settings_help_i18n_test.dart`).
   - **#3 (Strict `owner_starttime`):** `store.dart` `_resolve()` checks both `owner_pid` and `owner_starttime` on `/proc/<pid>/stat`.
   - **#4 (Centralized confirmation reset):** `app_state.dart` `clearConfirmPrompts()` called on tab switch, settings/help toggle, and refresh.
   - **#5 (Bounded topic cache):** `topics.dart` caps topic key cache at 512 entries (LRU).
   - **#6 (Plain-text non-empty `<>`):** `work_card.dart` renders topics/titles/summaries via plain `Text()` widgets without markup stripping so `"<>"` renders verbatim.
5. **Agent config isolation:**
   - `app.dart` + `app_state.dart` gate `detectAgents()` on `AppLifecycleState.resumed` (never scans `~/.claude.json` etc. while hidden or unfocused).
   - `bar/` (`src/paths.rs`, `src/state.rs`) and `reports.dart` (`barStatusSnapshot` → `openStoreReadOnly`) never touch any agent config file.
   - `connect.dart` guards `$APPIMAGE` with `$APPDIR` containment and `ai-monitor` basename, requires absolute `PATH` hits, preserves Omarchy plugin coexistence (`server_source: 'plugin'`), skips symlinks/foreign-owned/writable/damaged/oversized configs, edits JSON as exact byte spans, and keeps `.ai-monitor.bak` (`0600`) + guarded LIFO undo journal with `prev_entry` restore.
6. **KDE Plasma / COSMIC / Hyprland compatibility:**
   - `desktop_session.h` + `my_application.cc`: RGBA visual, `g_set_prgname(APPLICATION_ID)`, single-instance `--toggle`, Hyprland `MAXIMIZED|TILED` floating guard in `window_geometry()`, workarea-clamped `resize_clamped()`.
   - `app.dart` + `theme.dart`: `WindowStyleWatcher`, `WindowSizeKeeper` (`tiledByMaprismaTiling`), `readDesktopLook()`, `withWindowAlpha()`, `EscFallback`.
   - `bar/`: COSMIC `X-CosmicApplet=true` desktop entry + KDE/Hyprland `OnlyShowIn=KDE;Hyprland;` SNI tray autostart entry + `-active-symbolic` icon naming.

---

## 3. Verification Commands

```sh
# 1. Pure-Dart core (71 tests, incl. live Python store.py parity & AOT MCP binary smoke test)
(cd /mnt/Data/Projects/maprisma-ai-monitor/packages/maprisma_ai_monitor_core && /mnt/Data/flutter/bin/dart analyze && /mnt/Data/flutter/bin/dart test)

# 2. Flutter UI, desktop theme/window-style & i18n (9 tests)
(cd /mnt/Data/Projects/maprisma-ai-monitor/flutter_app && /mnt/Data/flutter/bin/flutter analyze && /mnt/Data/flutter/bin/flutter test)

# 3. Rust bar crate (13 unit tests, offline)
(cd /mnt/Data/Projects/maprisma-ai-monitor/bar && cargo test --no-default-features --offline)

# 4. AppImage MCP & bar-status smoke tests
APPIMAGE_EXTRACT_AND_RUN=1 /mnt/Data/Projects/maprisma-ai-monitor/dist/Maprisma-AI-Monitor-0.1.0-x86_64.AppImage mcp --version
APPIMAGE_EXTRACT_AND_RUN=1 /mnt/Data/Projects/maprisma-ai-monitor/dist/Maprisma-AI-Monitor-0.1.0-x86_64.AppImage mcp --bar-status
```

---

## 4. Suggested Focus Areas for Review

1. **Cross-process SQLite & WAL safety (`store.dart` + `barStatusSnapshot`):** Verify read/write concurrency between `omarchy-ai-monitor` (Python), `maprisma-ai-monitor-mcp` (Dart AOT), `maprisma-ai-monitor` (Flutter), and `bar/` (`--bar-status`), including symlink/TOCTOU checks when DB is absent vs. present.
2. **Rust `bar/` crate (`bar/src/`):** Check `zbus` 5 SNI/DBusMenu property types, `icon_theme_path()` resolution for tarball vs. `~/.local` installs, `Poller` mtime/size change detection, and `Programs::find` bundle layout (`app/bin/` vs. `app/`).
3. **JSON span editor & agent coexistence (`json_span.dart`, `connect.dart`):** Double-check edge cases around UTF-8 multi-byte characters, escaped quotes, empty containers, and switching between Omarchy plugin and Maprisma standalone entries.
4. **Release & website packaging:** Verify `tools/build-release.py` (clean staging copy, root-owned tar entries, no `pubspec_overrides.yaml` leakage), `packaging/build-appimage.py` (`AppRun` routing), and `/mnt/Data/Projects/Netcup/js/apps.js` (no GDPR regressions or banned locality phrasing).
