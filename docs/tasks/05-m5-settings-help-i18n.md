# Task 05 — M5: Settings, Topics, Read History Opt-In, Built-In Help & 8-Language i18n

Status: **Implemented, ready for review** (2026-12-05, Antigravity / agy).

## Deliverables

- **8-language translation pipeline:**
  - `tools/gen-translations` — imports all 8 languages (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`) from `~/Projects/omarchy-plugin-i18n/strings/aim/*.py`, applies desktop overrides (including **Known Low #2** updated `readHistoryHint` across all 8 languages stating that switching on counts immediately for new tool lists), verifies zero missing keys, and generates `flutter_app/lib/translations_generated.dart` (216 keys + 13 plural keys per language).
  - `flutter_app/lib/i18n.dart` — `AiMonitorI18n` with `'auto'` (desktop system language) + all 8 built-in languages, plural helper `trn()`, and live language switching persisted in `$XDG_CONFIG_HOME/maprisma/ai-monitor.json`.
- **Settings page (`flutter_app/lib/pages/settings_page.dart`)** built with `maprisma_ui/settings.dart` (`SettingsPage`, `SettingsSection`, `SettingsItem`, `SettingsToggle`, `SettingsChoice`):
  - **Language:** System + 8 languages.
  - **Keep history:** 30, 90, 365 days, or Forever (prunes immediately and reports deleted count).
  - **Assistants may read the history:** off by default, inline confirmation (*"Really allow reading?"*) before turning ON, immediate save on turning OFF, updated **Known Low #2** hint in all 8 languages.
  - **Clear all history:** two-step confirmation; deletes finished works only, preserves open works.
  - **Topics:** merges kept finished topics + muted topics, sends strictly UTF-8 **hex IDs** (never displayed text) to mute/delete, displays markup-only topics like `"<>"` non-empty (**Known Low #6**), and offers two-step *"Also delete its N tasks…"* when muted with kept works.
  - **Damaged/unsafe `config.json`:** displays readable error banner, disables config writes, never overwrites the file.
  - **Confirm-state hygiene (Known Low #4):** `clearConfirmPrompts()` clears all open inline confirm prompts on tab switch, Settings close, Help open, topic toggle, window hide, or external DB/config refresh.
- **Built-in Help page (`flutter_app/lib/pages/help_page.dart`):**
  - Full 8-language non-technical guide: What AI Monitor does, 3-step start, What is recorded / privacy / topics / read-back, Time/tokens/costs & billing disclaimer, Reading the pages, Manual agents (Codex & Goose), Disconnecting & Undo, Troubleshooting.
- **Tests (`flutter_app/test/settings_help_i18n_test.dart`):**
  - Verifies all 8 languages have complete keys, Known Low #2 wording, and zero banned locality claims; tests Topics hex-ID mute/delete isolation (`Q&A` vs `QA` vs `<>`), Read History two-step enable / immediate disable, Clear All keeping open works, Known Low #4 confirm clearing across navigation, damaged config protection, and live German Help rendering.

## Verification

- `flutter analyze`: **0 issues**.
- `flutter test test/settings_help_i18n_test.dart test/app_pages_test.dart`: **7/7 tests passed**.

## Next step

Proceed to **M6 (Packaging — tarball, AppImage with `AppRun` `mcp` subcommand, AUR `PKGBUILD`, desktop entry + SVG icon, `README.md` with Known Low #1 read-opt-in field list, and final cross-review check)**.
