#!/usr/bin/env python3
"""Build the Maprisma AI Monitor AppImage from the release tarball
(tools/build-release.py):
  dist/Maprisma-AI-Monitor-<version>-x86_64.AppImage and its SHA-256.

AppRun routes `mcp` directly to the bundled native stdio MCP server binary
(`usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp`) with zero GUI
startup, and launches the Flutter desktop app for all other invocations.

Usage:
    packaging/build-appimage.py [--tool <appimagetool>] [--runtime <runtime-x86_64>]
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ID = "com.maprisma.AiMonitor"
BINARY = "maprisma-ai-monitor"
TOOL = Path.home() / "Applications/appimagetool-1.9.1-x86_64.AppImage"
TOOL_SHA = "ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0"
RUNTIME = Path.home() / "Applications/appimage-runtime-20251108-x86_64"
RUNTIME_SHA = "2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"

APPRUN = """#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
export PATH="$here/usr/lib/maprisma-ai-monitor/bin:$PATH"
export XDG_DATA_DIRS="$here/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
case "${1:-}" in
  mcp)
    shift
    exec "$here/usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp" "$@"
    ;;
  tray)
    shift
    exec "$here/usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-tray" "$@"
    ;;
  applet)
    shift
    exec "$here/usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-applet" "$@"
    ;;
  *)
    exec "$here/usr/lib/maprisma-ai-monitor/maprisma-ai-monitor" "$@"
    ;;
esac
"""


def checked(path: Path, sha: str) -> Path:
    if not path.is_file():
        sys.exit(f"{path} is missing")
    if hashlib.sha256(path.read_bytes()).hexdigest() != sha:
        sys.exit(f"{path} is not the pinned file (SHA-256 differs)")
    return path


def version() -> str:
    spec = importlib.util.spec_from_file_location(
        "build_release", ROOT / "tools/build-release.py"
    )
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.version()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tool", type=Path, default=TOOL)
    parser.add_argument("--runtime", type=Path, default=RUNTIME)
    args = parser.parse_args()

    ver = version()
    tool = checked(args.tool, TOOL_SHA) if args.tool == TOOL else args.tool
    runtime = checked(args.runtime, RUNTIME_SHA) if args.runtime == RUNTIME else args.runtime

    dist = ROOT / "dist"
    archive = dist / f"{BINARY}-{ver}-x86_64.tar.gz"
    if not archive.is_file():
        sys.exit(f"{archive} is missing: run tools/build-release.py first")

    out = dist / f"Maprisma-AI-Monitor-{ver}-x86_64.AppImage"
    with tempfile.TemporaryDirectory(prefix="appimage-", dir=dist) as temp:
        with tarfile.open(archive) as tar:
            tar.extractall(temp, filter="data")
        top = Path(temp) / f"{BINARY}-{ver}"
        appdir = Path(temp) / "MaprismaAiMonitor.AppDir"
        shutil.copytree(top / "app", appdir / f"usr/lib/{BINARY}", symlinks=True)
        shutil.copytree(top / "share", appdir / "usr/share")
        shutil.copy2(top / "LICENSE", appdir / "usr/share/LICENSE")
        shutil.copy2(
            appdir / f"usr/share/applications/{APP_ID}.desktop",
            appdir / f"{APP_ID}.desktop",
        )
        icon = appdir / f"usr/share/icons/hicolor/scalable/apps/{APP_ID}.svg"
        shutil.copy2(icon, appdir / f"{APP_ID}.svg")
        (appdir / ".DirIcon").symlink_to(f"{APP_ID}.svg")
        apprun = appdir / "AppRun"
        apprun.write_text(APPRUN, encoding="utf-8")
        apprun.chmod(0o755)

        out.unlink(missing_ok=True)
        env = {**os.environ, "ARCH": "x86_64", "APPIMAGE_EXTRACT_AND_RUN": "1"}
        subprocess.run(
            [str(tool), "--runtime-file", str(runtime), str(appdir), str(out)],
            env=env,
            check=True,
        )

    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    (dist / f"{out.name}.sha256").write_text(f"{digest}  {out.name}\n", encoding="utf-8")
    print(f"\n{out}\nsha256 {digest}")


if __name__ == "__main__":
    main()
