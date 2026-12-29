#!/usr/bin/env python3
"""Lays out the real notch without showing it and checks its texts: cut off, over each other, or
outside the notch. Nothing comes on screen and the installed app is left alone.

  run_layout_snapshot_checks.py             every scene, in Korean and English
  run_layout_snapshot_checks.py --out DIR   and keep the pictures there (problems in red boxes)

The app's own sources are compiled whole (about a minute), so whatever a view needs is the real
thing. `--demo` keeps the managers off this Mac's sessions, network and devices, and the home
folder is an empty one.
"""
import argparse
import os
import platform
import plistlib
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

root = Path(__file__).resolve().parent.parent
# The hint under a wing is always laid out and only its opacity hides it.
# A full-screen app on this Mac would otherwise hide the notch and nothing opens.
SETTINGS = {"enableAudioMixer": "YES", "enableKeyboardLock": "YES", "enableClaudeUsage": "YES", "wingOpenHint": "NO",
            "keepNotchInFullScreen": "YES"}
AGENT_PAGES = ("sessions", "history", "statistics")
SCENES = (*AGENT_PAGES, "tabs", "question", "permission", "done")
BUNDLE = "com.clangerror.ClangNotch.layout-check"


def build(folder):
    contents = folder / "LayoutCheck.app/Contents"
    binary = contents / "MacOS/LayoutCheck"
    resources = contents / "Resources"
    binary.parent.mkdir(parents=True)
    resources.mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": BUNDLE, "CFBundleExecutable": "LayoutCheck",
        "CFBundleShortVersionString": "0", "CFBundleVersion": "0", "LSUIElement": True}))
    subprocess.run(["xcrun", "actool", str(root / "ClangNotch/Assets.xcassets"), "--compile", str(resources),
                    "--platform", "macosx", "--minimum-deployment-target", "15.0"],
                   check=True, stdout=subprocess.DEVNULL)
    sources = [str(path) for path in sorted((root / "ClangNotch").rglob("*.swift")) if path.name != "ClangNotchApp.swift"]
    # Text.LayoutKey needs macOS 15; the app itself still runs on 14.
    subprocess.run(["xcrun", "swiftc", "-suppress-warnings", "-swift-version", "5", "-Onone", "-D", "DEBUG",
                    "-wmo", "-num-threads", str(os.cpu_count()),
                    "-module-name", "ClangNotch", "-target", f"{platform.machine()}-apple-macosx15.0", *sources,
                    str(root / "ClangNotchMobile/Sources/ActivityMetrics.swift"),
                    str(root / "tests/LayoutSnapshotChecks.swift"), "-o", str(binary)], check=True)
    return binary


def run(binary, scene, data, language, out):
    with tempfile.TemporaryDirectory(prefix="clangnotch-layout-home-") as home:
        # As launch arguments: the preferences daemon doesn't follow a moved home folder.
        values = {**SETTINGS, "settingsLanguage": language, "agentsTab": scene if scene in AGENT_PAGES else "sessions"}
        settings = [word for key, value in values.items() for word in (f"-{key}", value)]
        try:
            done = subprocess.run([str(binary), scene, data, str(out), "--demo", "--demo-scene", "idle", *settings],
                                  capture_output=True, text=True, timeout=120, env={**os.environ, "HOME": home, "CFFIXED_USER_HOME": home})
        except subprocess.TimeoutExpired:
            return [f"FAIL {scene}-{data}-{language}: no end after two minutes"]
    failures = [line for line in done.stdout.splitlines() if line.startswith("FAIL ")]
    if done.returncode and not failures:
        failures = [f"FAIL {scene}-{data}-{language}: ended with {done.returncode}\n{done.stderr[-2000:]}"]
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="clangnotch-layout-snapshots-") as temporary:
        folder = Path(temporary)
        out = (options.out or folder / "pictures").resolve()
        out.mkdir(parents=True, exist_ok=True)
        binary = build(folder)
        scenes = [(scene, data, language) for scene in SCENES
                  for data in ("plain", "long") for language in ("ko", "en")]
        scenes += [(scene, "empty", language) for scene in ("sessions", "tabs") for language in ("ko", "en")]
        with ThreadPoolExecutor(8) as pool:
            failures = [line for lines in pool.map(lambda each: run(binary, *each, out), scenes) for line in lines]
        subprocess.run(["defaults", "delete", BUNDLE], capture_output=True)
        print("\n".join(failures) if failures else f"PASS: {len(scenes)} scenes, no text cut off, covered or outside the notch")
        if options.out:
            print(f"Pictures: {out}")
        sys.exit(1 if failures else 0)
