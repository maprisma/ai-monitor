# Handoff: Token Reporting, Session Importer, ACP Bridge & Topic Token UI

## Summary of Changes

Implemented end-to-end token/cost collection and per-topic display across **Maprisma AI Journal** (`maprisma-ai-monitor`) and **AI Agents Map** (`omarchy-ai-agents-map`):

1. **Store token attachment & external usage recording** ([store.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/packages/maprisma_ai_monitor_core/lib/src/store.dart)):
   - `Store.attachUsageByWindow(...)`: Matches overlapping works by `agent` and `[startSec, endSec]` (±120 s tolerance), preferring rows with missing tokens; idempotent unless `overwrite: true`.
   - `Store.recordExternalUsage(...)`: Attaches to an overlapping work or logs a new completed entry via `Store.log(...)` when `createIfMissing: true`.

2. **Local session-log importer** ([session_importer.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/packages/maprisma_ai_monitor_core/lib/src/session_importer.dart)):
   - `importLocalSessionUsage(store, homeDir: ...)`: Symlink-safe, bounded (20 MiB/file, 2,000 files max) scanner for Pi (`~/.pi/agent/sessions/**/*.jsonl`) and Claude Code (`~/.claude/projects/**/*.jsonl`) session logs.
   - Wired into `AppState._reloadWorkData` in [app_state.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/flutter_app/lib/app_state.dart) with a 60-second cooldown (or immediate on manual refresh).

3. **CLI flags on `maprisma-ai-monitor-mcp`** ([maprisma_ai_monitor_mcp.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/packages/maprisma_ai_monitor_core/bin/maprisma_ai_monitor_mcp.dart)):
   - `--import-sessions`: Runs `importLocalSessionUsage` and prints JSON counts.
   - `--record-usage`: Reads a JSON payload (max 64 KiB) from `stdin` and calls `store.recordExternalUsage(...)`.

4. **Per-topic token display in Stats UI**:
   - [reports.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/packages/maprisma_ai_monitor_core/lib/src/reports.dart): Copies `input_tokens` and `output_tokens` onto `by_topic` rows.
   - [stats_page.dart](file:///mnt/Data/Projects/maprisma-ai-monitor/flutter_app/lib/pages/stats_page.dart): Displays compact token totals (`1.5k tok`, etc.) on **By topic** rows, cluster headers, and expanded sub-rows when **Developer mode** is enabled.

5. **ACP usage forwarding in `omarchy-ai-agents-map`**:
   - [project_usage.py](file:///mnt/Data/Projects/omarchy-ai-agents-map/project_usage.py): Added `forward_usage_to_ai_journal(...)` (no shell, 5 s timeout, JSON via `stdin` to `maprisma-ai-monitor-mcp --record-usage`).
   - [project_center.py](file:///mnt/Data/Projects/omarchy-ai-agents-map/project_center.py): Spawns a daemon thread to forward ACP/structured usage deltas on step completion.

## Verification Status

- `packages/maprisma_ai_monitor_core`: `dart test` (162/162 passed, including `test/session_importer_test.dart`) and `dart analyze` (0 issues).
- `flutter_app`: `flutter test` (46/46 passed, including `test/stats_topic_tokens_test.dart`) and `dart analyze` (0 issues after fixing lint).
- `omarchy-ai-agents-map`: `python3 -m unittest tests/test_project_usage.py` (2/2 passed).

## Next Steps for the Next Session

1. **Rebuild & install binaries** into `~/.local/opt/maprisma-ai-monitor/` (so `/home/uwe/.local/bin/maprisma-ai-monitor-mcp` has `--record-usage` and `--import-sessions`, and the desktop app has the updated Stats UI).
2. **Smoke-test live:**
   - Run `maprisma-ai-monitor-mcp --import-sessions` to backfill any matching Pi/Claude Code sessions.
   - Run an ACP task in `omarchy-ai-agents-map` and verify the resulting work + tokens appear in AI Journal Stats (Developer mode).
3. **Review & commit:** Run `pi-review` on both repos if desired, then commit/push.
