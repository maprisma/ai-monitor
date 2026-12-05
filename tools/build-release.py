#!/usr/bin/env python3
"""Build a Maprisma AI Monitor release tarball:
dist/maprisma-ai-monitor-<version>-x86_64.tar.gz and its SHA-256.

Builds the Flutter Linux release bundle, the native AOT stdio MCP binary
(`bin/maprisma-ai-monitor-mcp`), and the bar icons (`bin/maprisma-ai-monitor-applet`
for COSMIC and `bin/maprisma-ai-monitor-tray` for KDE Plasma and Hyprland) from
a clean staging copy, checks app identity, and packs:
  maprisma-ai-monitor-<version>/
    app/                        Flutter bundle + bin/maprisma-ai-monitor-{mcp,applet,tray}
    share/applications/         com.maprisma.AiMonitor.desktop + COSMIC applet desktop
    share/autostart/            io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray.desktop
    share/icons/hicolor/        app icon, symbolic icon, and bar symbolic icons
    LICENSE

Usage:
    tools/build-release.py
"""
from __future__ import annotations

import hashlib
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ID = "com.maprisma.AiMonitor"
APPLET_ID = "io.github.ubruckhaus.CosmicMaprismaAiMonitor"
BINARY = "maprisma-ai-monitor"
MCP_BINARY = "maprisma-ai-monitor-mcp"
SKIP = shutil.ignore_patterns(
    "build",
    ".dart_tool",
    "ephemeral",
    ".flutter-plugins*",
    "pubspec_overrides.yaml",
    "target",
)


def version() -> str:
    text = (ROOT / "flutter_app/pubspec.yaml").read_text(encoding="utf-8")
    found = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)", text, re.M)
    if not found:
        sys.exit("no version in flutter_app/pubspec.yaml")
    return found.group(1)


def check_identity(stage: Path) -> None:
    cmake = (stage / "linux/CMakeLists.txt").read_text(encoding="utf-8")
    if f'set(APPLICATION_ID "{APP_ID}")' not in cmake or f'set(BINARY_NAME "{BINARY}")' not in cmake:
        sys.exit("Unexpected APPLICATION_ID or BINARY_NAME in linux/CMakeLists.txt")


def put(source: Path, target: Path) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)


def main() -> None:
    ver = version()
    flutter_bin = os.environ.get("FLUTTER", "/mnt/Data/flutter/bin")
    build_env = {**os.environ, "PATH": f"{flutter_bin}:{os.environ.get('PATH', '')}"}

    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="release-", dir=dist) as temp:
        tmp = Path(temp)
        stage = tmp / "flutter_app"
        shutil.copytree(ROOT / "flutter_app", stage, ignore=SKIP)
        shutil.copytree(ROOT / "packages", tmp / "packages", ignore=SKIP)
        shutil.copytree(ROOT / "bar", tmp / "bar", ignore=SKIP)
        check_identity(stage)

        flutter_cmd = ["flutter", "--suppress-analytics", "--no-version-check"]
        subprocess.run(
            [*flutter_cmd, "pub", "get", "--enforce-lockfile"],
            cwd=stage,
            env=build_env,
            check=True,
        )
        subprocess.run(
            [*flutter_cmd, "build", "linux", "--release", "--no-pub"],
            cwd=stage,
            env=build_env,
            check=True,
        )

        bundle = stage / "build/linux/x64/release/bundle"
        if not (bundle / BINARY).is_file():
            sys.exit(f"missing {BINARY} in {bundle}")

        (bundle / "bin").mkdir(exist_ok=True)
        core = tmp / "packages/maprisma_ai_monitor_core"
        subprocess.run(
            ["dart", "pub", "get", "--enforce-lockfile"],
            cwd=core,
            env=build_env,
            check=True,
        )
        subprocess.run(
            [
                "dart",
                "compile",
                "exe",
                "bin/maprisma_ai_monitor_mcp.dart",
                "-o",
                str(bundle / f"bin/{MCP_BINARY}"),
            ],
            cwd=core,
            env=build_env,
            check=True,
        )

        cargo_env = {**build_env, "CARGO_TARGET_DIR": str(ROOT / "bar/target")}
        subprocess.run(
            ["cargo", "build", "--release", "--locked", "--offline"],
            cwd=tmp / "bar",
            env=cargo_env,
            check=True,
        )
        for part in ("applet", "tray"):
            shutil.copy2(ROOT / f"bar/target/release/{BINARY}-{part}", bundle / "bin")

        put(ROOT / "LICENSE", bundle / f"share/{BINARY}/LICENSE")

        top = tmp / f"{BINARY}-{ver}"
        shutil.copytree(bundle, top / "app", symlinks=True)
        put(
            ROOT / f"packaging/{APP_ID}.desktop",
            top / f"share/applications/{APP_ID}.desktop",
        )
        put(
            ROOT / f"packaging/bar/{APPLET_ID}.desktop",
            top / f"share/applications/{APPLET_ID}.desktop",
        )
        put(
            ROOT / f"packaging/bar/{APPLET_ID}.Tray.desktop",
            top / f"share/autostart/{APPLET_ID}.Tray.desktop",
        )
        put(
            ROOT / f"packaging/{APP_ID}.svg",
            top / f"share/icons/hicolor/scalable/apps/{APP_ID}.svg",
        )
        put(
            ROOT / f"packaging/{APP_ID}-symbolic.svg",
            top / f"share/icons/hicolor/symbolic/apps/{APP_ID}-symbolic.svg",
        )
        for icon in sorted((ROOT / "packaging/bar").glob("*.svg")):
            put(icon, top / f"share/icons/hicolor/scalable/apps/{icon.name}")
        for script_name in ("install.sh", "uninstall.sh"):
            dest = top / script_name
            put(ROOT / f"packaging/{script_name}", dest)
            dest.chmod(0o755)
        put(ROOT / "LICENSE", top / "LICENSE")

        archive = dist / f"{BINARY}-{ver}-x86_64.tar.gz"
        archive.unlink(missing_ok=True)

        def owned(info: tarfile.TarInfo) -> tarfile.TarInfo:
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            return info

        with tarfile.open(archive, "w:gz") as tar:
            tar.add(top, arcname=top.name, filter=owned)

    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (dist / f"{archive.name}.sha256").write_text(
        f"{digest}  {archive.name}\n", encoding="utf-8"
    )
    print(f"\n{archive}\nsha256 {digest}")


if __name__ == "__main__":
    main()
