# Task 04 — M4: Flutter Desktop Shell, KDE/COSMIC/Hyprland Compatibility & Main Pages

Status: **Implemented, ready for review** (2026-12-05, Antigravity / agy).

## Deliverables

- **Linux Runner with full KDE Plasma, COSMIC, and Hyprland compatibility:**
  - `flutter_app/linux/CMakeLists.txt` (`BINARY_NAME = "maprisma-ai-monitor"`, `APPLICATION_ID = "com.maprisma.AiMonitor"`).
  - `flutter_app/linux/runner/desktop_session.h` — byte-identical family copy (`maprisma_on_hyprland()`, checks `XDG_CURRENT_DESKTOP` first and verifies live `.socket.sock` before trusting `HYPRLAND_INSTANCE_SIGNATURE`).
  - `flutter_app/linux/runner/my_application.cc` — single-instance `GApplication` with `--toggle`, RGBA visual for `~/.config/maprisma/windows.json` transparency/blur, `g_set_prgname(APPLICATION_ID)`, `gtk_window_set_icon_name`, workarea-clamped `resize_clamped`, Hyprland vs. KDE/COSMIC `window_geometry()`, and `maprisma-ai-monitor/window` channel (`titlebar`, `hide`, `close`, `size`, `title`, `geometry`).
- **Desktop Look, Window Style, Shortcuts & State (`flutter_app/lib/`):**
  - `window.dart` — `AppWindow` wrapper + separate `$XDG_CONFIG_HOME/maprisma/ai-monitor.json` UI preferences (keeping shared `~/.config/ai-monitor/config.json` clean).
  - `theme.dart` — builds Material 3 theme from `readDesktopLook()` (COSMIC RON, KDE `kdeglobals`, Hyprland `scheme.json` + fonts + corner radius) and applies `withWindowAlpha()` (keeping dialogs solid).
  - `app_state.dart` — 2 s DB/WAL/config mtime polling, 60 s orphan check while live works exist, 60 s `detectAgents()` strictly gated by `windowActive`, 1 s live clock ticker, and central `clearConfirmPrompts()` (Known Low #4).
  - `app.dart` & `main.dart` — `WindowStyleWatcher`, `WindowSizeKeeper` (respecting `tiledByMaprismaTiling('com.maprisma.AiMonitor')` on KDE), `EscFallback` (Rule 5a), `1`–`4`/`?`/`Backspace` shortcuts, F12 private PNG screenshot (`PrivateFolder` `0700`/`0600`), and lifecycle-driven `windowActive` gating.
- **Four Main Pages (responsive 680 px two-column breakpoint, plain-text only):**
  - `pages/map_page.dart` — interactive radial Map (`computeMapGeometry` / `ringPoints` / `computeDropAction`), drag-to-connect / pull-away-to-disconnect, green active glow + tooltip, Undo banner, agent card with Omarchy plugin coexistence status, payment type editor + disclaimer, and *"What does this change?"* / manual Codex & Goose copy guides.
  - `pages/today_page.dart` — running tasks with live `H:MM:SS` clock + finished today expandable cards (`widgets/work_card.dart`, Known Low #6 non-empty markup-only topics).
  - `pages/history_page.dart` — 7d/30d/90d + topic/agent filters, per-day 24h 2-lane overlap timeline painter (`computeDayBlocks`), *Copy as text* via Flutter `Clipboard.setData`, and *Save* as Markdown.
  - `pages/stats_page.dart` — 7d/30d/all KPI cards (tokens & cost shown only when reported), stacked 7d/30d daily bar chart, and breakdowns by agent, topic, and payment type (with subscription plan).

## Verification

- `flutter analyze`: **0 issues**.
- `flutter test`: **5/5 tests passed** (`test/app_pages_test.dart`, `test/theme_and_window_style_test.dart` — wide/narrow overflow checks, plain-text `"<>"` rendering, Map connect/undo, inactive-window `detectAgents` gating, COSMIC/KDE/Hyprland theme & `windows.json` styles).
- `flutter build linux --debug`: **compiled cleanly with `-Wall -Werror`**, verifying `my_application.cc` and `desktop_session.h`.

## Next step

Proceed to **M5 (Settings, Topics mute/delete by hex ID, Read History opt-in, built-in Help, and 8-language i18n imported from `~/Projects/omarchy-plugin-i18n/strings/aim/*.py`)**.
