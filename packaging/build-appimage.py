#!/usr/bin/env python3
"""Build the Maprisma AI Monitor AppImage from the release tarball
(tools/build-release.py):
  dist/Maprisma-AI-Monitor-<version>-x86_64.AppImage and its SHA-256.

AppRun routes `mcp` directly to the bundled native stdio MCP server binary
(`usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp`) with zero GUI
startup, and launches the Flutter desktop app for all other invocations.

Usage:
    packaging/build-appimage.py [--tool <appimagetool>] [--runtime <runtime-x86_64>]

The AppDir and the AppImage are made by packaging/appimage.py, a byte-identical copy of
maprisma-kit-rs tools/appimage.py (never edit it here: the kit's tools/check-appimage.py compares the
copies, `--write` refreshes them); this script only gives it the app's own values. The AppRun
stays here: its `case` dispatch (with PATH on usr/lib/maprisma-ai-monitor/bin) is not one the
shared apprun() writes.
"""

import argparse
import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.dont_write_bytecode = True  # no packaging/__pycache__ from the import below
import appimage  # noqa: E402  (packaging/appimage.py)

APP_ID = "com.maprisma.AiMonitor"
BINARY = "maprisma-ai-monitor"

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
    parser.add_argument("--tool", type=Path, help="appimagetool (default: the pinned, checked one)")
    parser.add_argument("--runtime", type=Path, help="type2 runtime (default: the pinned, checked one)")
    args = parser.parse_args()

    ver = version()
    dist = ROOT / "dist"
    archive = dist / f"{BINARY}-{ver}-x86_64.tar.gz"
    if not archive.is_file():
        sys.exit(f"{archive} is missing: run tools/build-release.py first")

    out = dist / f"Maprisma-AI-Monitor-{ver}-x86_64.AppImage"
    try:
        digest = appimage.from_tarball(
            archive, APP_ID, out, tool=args.tool, runtime=args.runtime, apprun_text=APPRUN
        )
    except appimage.AppImageError as error:
        sys.exit(f"Error: {error}")
    print(f"\n{out}\nsha256 {digest}")


if __name__ == "__main__":
    main()
