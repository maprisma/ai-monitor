# Task 01 — M1: Core Store, Sanitizing, Config & Reports

Status: **Implemented, ready for review** (2026-12-05, Antigravity / agy).

## Deliverables

- `docs/SCHEMA.md` — shared SQLite WAL schema v3 contract and additive migration rules.
- `packages/maprisma_ai_monitor_core/` — pure-Dart core package (zero Flutter/UI deps, zero network imports, pinned to `maprisma_core_kit` v0.3.5 commit `852cb6d16ae954f802e02e5ba8a832f4dd3c1636`):
  - `lib/src/unicode_casefold.dart` — full Unicode casefolding table matching Python `str.casefold()` across all Unicode code points.
  - `lib/src/sanitize.dart` — control-character/bidi/lone-surrogate stripping (preserving valid emoji), field length caps, all 12 secret redaction patterns, list merging, and single `mdEscape`.
  - `lib/src/agents.dart` — `agentAliases`, `clientLabels`, `labelPatterns`, `billingTypes`, `agentKey()`, `agentLabel()`.
  - `lib/src/topics.dart` — exact fixed-point `topicKey()`, filter-only `topicLoose()`, UTF-8 hex ID helpers (`topicKeyToHex` / `topicHexToKey`), and bounded 512-entry LRU cache `TopicKeyCache` (Known Low #5).
  - `lib/src/proc.dart` — bounded (`<= 4096 B`) `O_NOFOLLOW` `/proc/<pid>/stat` field-22 reader (`readProcStat`, `readStarttime`, `ownStarttime`, `isOwnerAlive`), own UID only, never sends signals.
  - `lib/src/paths.dart` — XDG path helpers + `0700`/`0600` folder/DB validation built on `maprisma_core_kit/files.dart`.
  - `lib/src/config.dart` — safe bounded `O_NOFOLLOW` `config.json` reader & atomic `0600` writer preserving unknown keys and refusing to overwrite unsafe/damaged config files.
  - `lib/src/store.dart` — SQLite WAL store (schema v3, additive migrations, forward-compatible with v4+, CRUD, strict `owner_starttime` isolation in `_resolve` [Known Low #3], `autoCloseOwned`, `autoCloseOrphans`, `prune`, `clearAll` with `secure_delete` + `wal_checkpoint(TRUNCATE)`, `topicCounts`, `deleteTopic`, `report`, `reportMarkdown`).
  - `lib/src/reports.dart` — `todayReport`, `historyReport`, `statsReport` (7d/30d/all + >100 works daily rollup + `by_billing` per plan), and atomic `0700`/`0600` Markdown `exportReport`.

## Verification

- `dart analyze`: **0 issues**.
- `dart test`: **43/43 tests passed** across:
  - `test/sanitize_and_topics_test.dart`
  - `test/config_test.dart`
  - `test/store_test.dart` (includes live Python ↔ Dart cross-compatibility test against `/mnt/Data/Projects/omarchy-ai-monitor/scripts/store.py`, confirming identical schema v3 read/write and byte-identical `topic_key()` output)
  - `test/reports_test.dart`
- Static hygiene check: zero network APIs (`HttpClient`, `maprisma_core_kit/net.dart`) and zero shell/process spawns in `lib/`.

## Next step

Proceed to **M2 (Native stdio MCP server `bin/maprisma_ai_monitor_mcp.dart`)** or review M1 first.
