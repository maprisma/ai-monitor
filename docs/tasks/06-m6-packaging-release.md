# Task 06 — M6: Packaging, README, AppImage Verification & GitHub Publication

Status: **Implemented and verified** (2026-12-05, Antigravity / agy).

## Deliverables

- `LICENSE` — MIT License (2026 Uwe Bruckhaus).
- `README.md` — user and developer documentation with complete **Known Low #1** enumeration of every field exposed by the `agents_read_history` opt-in (`description`, `highlights`, `cost_usd`, `billing`, `billing_plan`, tags, model, client, language, timestamps, tokens), **Known Low #2** immediate-effect note, file read/write tables, and zero banned locality claims.
- `packaging/com.maprisma.AiMonitor.desktop` — 8-language FreeDesktop entry (`StartupWMClass=com.maprisma.AiMonitor`, single main category `Utility`).
- `packaging/com.maprisma.AiMonitor.svg` — Maprisma family icon (`#1a2234` frame + `#4dd6c8` radial hub/nodes).
- `tools/build-release.py` — builds clean release tarball (`dist/maprisma-ai-monitor-<ver>-x86_64.tar.gz` + `.sha256`) bundling the Flutter Linux release app and the native AOT `bin/maprisma-ai-monitor-mcp` binary against the pinned `maprisma-kit` v0.3.5 commit SHA.
- `packaging/build-appimage.py` — builds `dist/Maprisma-AI-Monitor-<ver>-x86_64.AppImage` (+ `.sha256`) with pinned `appimagetool` & runtime and an `AppRun` that routes `mcp` directly to `bin/maprisma-ai-monitor-mcp`.
- `packages/maprisma_ai_monitor_core/test/readme_contract_test.dart` — automated contract test enforcing Known Low #1, Known Low #2, and zero banned locality claims in `README.md`.
- Public GitHub repository `https://github.com/maprisma/ai-monitor` (AUR skipped per Uwe's instruction).

## Verification

- `dart test test/readme_contract_test.dart`: **passed**.
- `tools/build-release.py` + `packaging/build-appimage.py`: **both built cleanly** (11.35 MB AppImage, zero `pubspec_overrides.yaml` used in clean staging).
- Live AppImage smoke test (`APPIMAGE_EXTRACT_AND_RUN=1 Maprisma-AI-Monitor-0.1.0-x86_64.AppImage mcp`): verified JSON-RPC `initialize`, write-only `tools/list` (4 tools), and `work_start` + EOF auto-close in a temporary `HOME`.
