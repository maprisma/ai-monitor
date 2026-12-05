# Task 03 — M3: Agent Connector, JSON Span Editor, Undo & View Model

Status: **Implemented, ready for review** (2026-12-05, Antigravity / agy).

## Deliverables

- `packages/maprisma_ai_monitor_core/lib/src/json_span.dart`:
  - Strict RFC 8259 JSON object span scanner and byte-preserving editor (`JsonConfigDoc`, `jsonInsertMember`, `jsonRemoveMember`, `jsonFormatValue`).
  - Rejects comments, duplicate container/entry keys, and non-object containers; keeps Connect → Disconnect byte-identical.
- `packages/maprisma_ai_monitor_core/lib/src/connect.dart`:
  - Full port of `connect.py` for all 8 agents (`claude`, `agy`, `gemini`, `opencode`, `copilot`, `lmstudio` auto; `codex`, `goose` manual): `detectAgents`, `connectAgent`, `disconnectAgent`, `undoAgentChange`, `agentGuide`, `resolveServerCommand`.
  - **Omarchy plugin coexistence:** recognizes `scripts/ai-monitor-mcp` as `server_source: 'plugin'` (`connected: true`), avoids duplicate entries, upgrades seamlessly if the plugin binary was removed, and disconnects either server cleanly while refusing truly foreign `ai-monitor` entries.
  - **AppImage path stability:** resolves `[APPIMAGE, 'mcp']` when launched from an AppImage and refuses ephemeral `/tmp/.mount_*` paths.
  - **File safety:** `O_NOFOLLOW`, regular-file/own-UID/non-group-or-other-writable checks, nearest-ancestor dir check, 8 MiB/1 MiB bounded reads, write-once `0600` `<file>.ai-monitor.bak`, `(inode, size, mtime)` busy check with 1 retry, preserved file modes, shared `GEMINI.md` guard, `opencode.jsonc` detection, shared `connect-undo.json` (last 20) & `connect-state.json` (v1), and `warning` on partial rule removal during Disconnect.
- `packages/maprisma_ai_monitor_core/lib/src/model.dart`:
  - Pure view logic ported from `Model.js` (agent colors/initials, `ringPoints`, `computeMapGeometry`, `computeDropAction`, `liveWorkSeconds`, `formatClock`, `splitHm`, `computeDayBlocks` 2-lane overlap layout, `computeDailyBars`, `collectFilterValues`, `snapshotSignature`).
- `packages/maprisma_ai_monitor_core/test/connect_test.dart` & `test/model_test.dart`:
  - 15 test suites covering detection, manual TOML/YAML parsing, byte-identical round-trips, entry shapes, shared `GEMINI.md`, plugin coexistence, AppImage path stability, security refusals, busy retries, LIFO undo, guides, and pure view model math.

## Verification

- `dart analyze`: **0 issues**.
- `dart test test/connect_test.dart test/model_test.dart`: **15/15 tests passed**.

## Next step

Proceed to **M4 (Flutter desktop shell with KDE/COSMIC/Hyprland compatibility + Map, Today, History, and Stats pages)**.
