"""Compiles the root helper's awake part with a stand-in for pmset and runs its checks."""
import os
import subprocess
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    pmset = folder / "pmset"
    pmset.write_text(f'#!/bin/sh\necho "$@" > "{folder}/state"\n')
    pmset.chmod(0o755)
    binary = folder / "checks"
    subprocess.run(["xcrun", "clang", "-Wall", "-Wno-unused-function", str(here / "energy_helper_checks.c"),
                    "-framework", "IOKit", "-framework", "CoreFoundation", "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True,
                   env={**os.environ, "FAKE_PMSET": str(pmset), "FAKE_STATE": str(folder / "state"), "FAKE_MARK": str(folder / "mark")})
