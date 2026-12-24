#!/usr/bin/env python3
"""Keeps one Claude session from committing what another edited in the same working tree.

  session-edits.py record   a PostToolUse hook for Edit, Write and NotebookEdit: notes the session and
                            the file in the git folder of the worktree the file is in
  session-edits.py check    run by tools/check.sh: prints the staged files that another session edited
                            since their last commit

Edits made through the shell are not noted. Subagents carry their parent's session id, so those of
one session are not told apart: give each a worktree of its own.
"""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

LOG = "claude-session-edits.log"


def git(*arguments, folder="."):
    done = subprocess.run(["git", "-C", str(folder), *arguments], capture_output=True, text=True)
    return done.stdout.rstrip("\n") if done.returncode == 0 else None


def repository(folder):
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir", folder=folder)
    return common and os.path.realpath(common)


def record():
    call = json.load(sys.stdin)
    told = call["tool_input"].get("file_path") or call["tool_input"].get("notebook_path")
    if not told:
        return
    file = Path(call["cwd"], told)
    home = repository(Path(__file__).resolve().parent)
    if home is None or repository(file.parent) != home:
        return
    # From git, as the path a tool was given can spell the folder's name in another case.
    path = git("rev-parse", "--show-prefix", folder=file.parent) + file.name
    line = json.dumps([time.time(), call["session_id"], path], ensure_ascii=False) + "\n"
    with open(Path(git("rev-parse", "--absolute-git-dir", folder=file.parent), LOG), "a") as log:
        log.write(line)


def check():
    session = os.environ.get("CLAUDE_CODE_SESSION_ID")
    log = Path(git("rev-parse", "--absolute-git-dir"), LOG)
    if not session or not log.exists() or os.environ.get("ALLOW_OTHER_EDITS") == "1":
        return
    others = {}
    for line in log.read_text().splitlines():
        at, by, path = json.loads(line)
        if by != session:
            others[path] = (at, by)
    for path in git("diff", "--cached", "--name-only", "--no-renames", "-z").split("\0"):
        if path not in others:
            continue
        at, by = others[path]
        committed = git("log", "-1", "--format=%ct", "--", path)
        if int(at) > int(committed or 0):
            print(f"{path}: session {by[:8]}, {time.strftime('%m-%d %H:%M', time.localtime(at))}")


{"record": record, "check": check}[sys.argv[1]]()
