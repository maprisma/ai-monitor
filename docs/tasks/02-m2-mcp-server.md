# Task 02 — M2: Native Stdio MCP Server

Status: **Implemented, ready for review** (2026-12-05, Antigravity / agy).

## Deliverables

- `packages/maprisma_ai_monitor_core/lib/src/mcp_server.dart`:
  - Full newline-delimited JSON-RPC 2.0 stdio MCP server (`McpServer`) with protocol negotiation (`2025-06-18`, `2025-03-26`, `2024-11-05`).
  - Streaming line reader enforcing the 512 KiB line cap without buffering oversized lines (`-32700`), batch cap (<= 32), text cap (64 KiB), and structured payload cap (256 KiB).
  - **Write-only by default:** only `work_start`, `work_update`, `work_finish`, `work_log`, and prompt `finish_and_summarize` are exposed unless `config.json["agents_read_history"]` is literal JSON `true`.
  - **Per-request opt-in check:** `work_list`, `work_report`, `aimonitor://active`, `aimonitor://recent`, and `work_digest` re-check `agentsReadHistory()` on every request; calling them while off returns exact `mcpReadRefusal` before argument validation or store access (zero data leaked).
  - **Owner isolation & privacy:** passes process `(ownerPid, ownerStarttime)` into `Store`, strips `billing`/`billing_plan` from write tool structured results (`_ownWork`), maps `TopicMuted` to non-error `mcpNotRecordedText`, auto-closes orphans + prunes on startup, and auto-closes owned open works on stdin EOF / SIGTERM / broken pipe.
- `packages/maprisma_ai_monitor_core/bin/maprisma_ai_monitor_mcp.dart`:
  - Standalone native AOT entrypoint (`dart compile exe`, registered under `executables: maprisma-ai-monitor-mcp`). Zero Flutter/GUI or network dependencies.
- `packages/maprisma_ai_monitor_core/test/mcp_server_test.dart`:
  - 11 test suites covering handshake/negotiation, JSON-RPC validation & batches, write-only default, fixed read refusals, live opt-in toggle & failing switch reader, write tools & billing redaction, cross-server isolation, muted topics, oversized streaming lines, EOF auto-close, and a compiled native AOT binary smoke test over real stdin/stdout pipes.

## Verification

- `dart analyze`: **0 issues**.
- `dart test test/mcp_server_test.dart`: **11/11 tests passed** (including `dart compile exe` native AOT smoke test).

## Next step

Proceed to **M3 (Agent connector, byte-preserving JSON span editor, Undo, and pure view model `model.dart`)**.
