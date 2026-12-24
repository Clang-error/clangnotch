#!/usr/bin/env python3
"""The terminal helper (TerminalHelper/) with the app's side of it, in a real zsh: a made-up home and a
stand-in for claude. No model, no setting of the person's own and no installed app is touched."""
import glob
import json
import os
import pty
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

root = Path(__file__).resolve().parent.parent
home = Path(os.path.realpath(tempfile.mkdtemp(prefix="cnth-", dir="/private/tmp")))
terminal = home / "Library/Application Support/ClangNotch/Terminal"
work = home / "secret-project"
app = home / "ClangNotch.app"
built, driver = home / "ClangNotchTerminalHelper", home / "driver"
failures = 0

CLAUDE = f"""#!{sys.executable}
import json, os, signal, sys, time, tty, termios
home, arguments = os.environ["HOME"], sys.argv[1:]
conversation = arguments[arguments.index("--resume") + 1] if "--resume" in arguments else "0a1b2c3d-0000-4000-8000-%012d" % os.getpid()
json.dump(dict(pid=os.getpid(), sessionId=conversation, startedAt=int(time.time() * 1000), status="idle"),
          open(home + "/.claude/sessions/%d.json" % os.getpid(), "w"), separators=(",", ":"))
open(home + "/.claude/projects/p/" + conversation + ".jsonl", "a").write("{{}}\\n")
open(home + "/runs", "a").write(json.dumps([os.getpid(), arguments, os.environ["PATH"], "CLANGNOTCH_TERMINAL" in os.environ]) + "\\n")
if not os.isatty(0): print("PLAIN", sys.stdin.read()); sys.exit(3)
old = termios.tcgetattr(0); tty.setraw(0); os.write(1, b"READY%d " % os.getpid())
while True:
    got = os.read(0, 65536)
    if got in (b"\\x04", b""): termios.tcsetattr(0, termios.TCSADRAIN, old); sys.exit(7)
    if got == b"\\x1a":
        termios.tcsetattr(0, termios.TCSADRAIN, old); os.kill(os.getpid(), signal.SIGSTOP); tty.setraw(0); os.write(1, b"BACK"); continue
    os.write(1, got)
"""

# Antigravity CLI's stand-in: no record in ~/.claude, and it says what it was given.
AGY = f"""#!{sys.executable}
import json, os, sys, tty, termios
open(os.environ["HOME"] + "/runs", "a").write(json.dumps([os.getpid(), sys.argv[1:], os.environ["PATH"], "CLANGNOTCH_TERMINAL" in os.environ]) + "\\n")
old = termios.tcgetattr(0); tty.setraw(0); os.write(1, b"READY%d " % os.getpid())
while True:
    got = os.read(0, 65536)
    if got in (b"\\x04", b""): termios.tcsetattr(0, termios.TCSADRAIN, old); sys.exit(7)
    os.write(1, got)
"""


def until(what, seconds=6.0):
    end = time.time() + seconds
    while time.time() < end:
        found = what()
        if found:
            return found
        time.sleep(0.03)
    return what()


def check(passed, name, note=""):
    global failures
    failures += not passed
    if not passed:
        print("FAIL", name, note)


def drive(*arguments):
    environment = dict(os.environ, CLANGNOTCH_TERMINAL_DIR=str(terminal), CLANGNOTCH_TERMINAL_ANY="1")
    return subprocess.run([driver, *map(str, arguments)], capture_output=True, text=True, env=environment).stdout.strip()


def sync(on, helper=built):
    return drive("sync", "on" if on else "off", helper, app, home / ".zshrc")


def runs():
    file = home / "runs"
    return [json.loads(line) for line in file.read_text().splitlines()] if file.exists() else []


def alive(pid):
    found = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(found) and not found.startswith("Z")


class Shell:
    """zsh in a terminal of its own."""

    def __init__(self, **more):
        self.out = b""
        environment = dict(HOME=str(home), ZDOTDIR=str(home), TERM="xterm-256color", LANG="ko_KR.UTF-8", USER="nobody", SHELL="/bin/zsh",
                           PATH=f"{home}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", CLANGNOTCH_TERMINAL_DIR=str(terminal),
                           CLANGNOTCH_TERMINAL_APP=str(driver)) | more
        self.pid, self.fd = pty.fork()
        if not self.pid:
            os.chdir(work)
            os.execve("/bin/zsh", ["zsh", "-i"], environment)
        threading.Thread(target=self.read, daemon=True).start()
        self.line("echo UP$((1+1))")
        until(lambda: b"UP2" in self.out)

    def read(self):
        while True:
            try:
                if select.select([self.fd], [], [], 0.1)[0]:
                    self.out += os.read(self.fd, 65536)
            except (OSError, ValueError):
                return

    def key(self, keys):
        os.write(self.fd, keys if isinstance(keys, bytes) else keys.encode())

    def line(self, text):
        self.key(text + "\r")

    def shows(self, text, seconds=6.0):
        return bool(until(lambda: text.encode() in self.out, seconds))

    def claude(self, line="claude"):
        """Its pid, once it runs."""
        count = len(runs())
        self.line(line)
        until(lambda: len(runs()) > count)
        run = runs()[-1]
        self.shows(f"READY{run[0]}")
        return run

    def code(self):
        """What the last command ended with, asked of the shell: it has the terminal back."""
        until(lambda: os.tcgetpgrp(self.fd) == self.pid)
        time.sleep(0.2)
        mark = b"CODE%d=" % len(self.out)
        self.line(f"echo {mark.decode()}$?")
        return until(lambda: re.search(re.escape(mark) + rb"(\d+)\r?\n", self.out)) and int(re.search(re.escape(mark) + rb"(\d+)", self.out)[1])

    def close(self):
        os.close(self.fd)
        until(lambda: os.waitpid(self.pid, os.WNOHANG)[0], 3)


def record(claude):
    found = until(lambda: next((f for f in glob.glob(f"{terminal}/*.rec") if f"\nkid={claude}\n" in Path(f).read_text()), None))
    return Path(found), dict(line.split("=", 1) for line in Path(found).read_text().splitlines()) if found else (None, {})


def records():
    return glob.glob(f"{terminal}/*.rec") + glob.glob(f"{terminal}/*.sock")


def setup():
    for folder in (work, app, home / ".local/bin", home / ".claude/sessions", home / ".claude/projects/p"):
        folder.mkdir(parents=True)
    claude = home / ".local/bin/claude"
    claude.write_text(CLAUDE)
    claude.chmod(0o755)
    test = ["-DTESTING", '-DTEAM_ID="X"']
    helper = subprocess.Popen(["sh", root / "TerminalHelper/build.sh", built, *test])
    sources = ["Core/Terminal/TerminalHelper.swift", "Core/Terminal/TerminalDiagnostics.swift", "Core/Terminal/TerminalLink.swift",
               "Core/Helpers/ProcessArguments.swift", "Shared/Hooks/HookSocket.swift", "Shared/Gemini/AgyProgram.swift"]
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-D", "TESTING", *[root / "ClangNotch" / s for s in sources],
                    root / "tests/TerminalHelperChecks.swift", "-o", driver], check=True)
    if helper.wait():
        sys.exit("the helper does not build")


def shell_file():
    real, link = home / "dotfiles-zshrc", home / ".zshrc"
    before = b"PROMPT='> '\n# caf\xe9 \xed\x95\x9c\xea\xb8\x80\nalias x=y"
    real.write_bytes(before)
    real.chmod(0o600)
    link.symlink_to(real)
    check(sync(False) == "done" and real.read_bytes() == before, "never on: nothing is touched")
    check(sync(True) == "done" and sync(True) == "done", "turned on, twice", sync(True))
    text = real.read_bytes()
    check(text.startswith(before + b"\n") and text.count(b"# ClangNotch") == 1, "one line is added", text)
    check(link.is_symlink() and real.stat().st_mode & 0o777 == 0o600, "the file's link and permissions stay")
    check(sync(False) == "done" and real.read_bytes() == before + b"\n", "turned off: the line is gone", real.read_bytes())
    line = text[len(before) + 1:]
    for name, file, left in (("CRLF, our line last with no newline", b"alias a=b\r\nexport K=1\r\n" + line.rstrip(), b"alias a=b\r\nexport K=1\r\n"),
                             ("our line in CRLF too", b"alias a=b\r\n" + line.rstrip() + b"\r\nexport K=1\r\n", b"alias a=b\r\nexport K=1\r\n")):
        real.write_bytes(file)
        sync(True)
        check(real.read_bytes() == left + line, name + ": kept once", real.read_bytes())
        sync(False)
        check(real.read_bytes() == left, name + ": the rest stays", real.read_bytes())
    real.write_bytes(before)
    check(sync(True, home / "missing").startswith("failed") and b"ClangNotch" not in real.read_bytes(), "no helper in the app: nothing is added")
    link.unlink()
    link.write_text("PROMPT='> '\n")
    sync(True)


def everyday():
    shell = Shell()
    pid, arguments, path, under = shell.claude("claude --model haiku 'a secret prompt'")
    check(under and arguments == ["--model", "haiku", "a secret prompt"], "claude runs under the helper with its arguments")
    check("ClangNotch" not in path, "its own PATH is the person's", path)
    file, facts = record(pid)
    check(drive("record", pid).split() == [file.stem, facts["owner"]], "the app finds its record")
    until(lambda: "session=0" in file.read_text())
    check("secret prompt" not in file.read_text(), "the prompt is not written down")
    time.sleep(0.4)
    answer = drive("write", pid, "from the phone").split("\n")
    check(answer == ["wrote", "shown"], "a phone's message goes in", answer)
    check(shell.shows("from the phone"), "and shows in the terminal")
    time.sleep(0.3)
    answer = drive("write", pid, "one", "two").split("\n")
    check(answer[1].startswith("refused"), "nothing goes in after other input", answer)
    refused = subprocess.run(["/usr/bin/nc", "-U", "-w", "1", str(file)[:-4] + ".sock"], input=b"SCREEN\n", capture_output=True)
    check(refused.stdout == b"", "another program gets nothing")
    shell.key(b"\x1a")
    check(shell.shows("suspended"), "ctrl-Z gives the shell back")
    shell.line("fg")
    check(shell.shows("BACK"), "fg goes on")
    time.sleep(0.5)
    shell.key(b"\x04")
    check(shell.code() == 7 and until(lambda: not records()), "it ends as always, with nothing left", records())
    count = len(runs())
    shell.line("echo piped | claude -p; echo END$?")
    check(shell.shows("END3") and len(runs()) == count + 1 and not runs()[-1][3], "in a pipe it runs alone")
    shell.close()

    # The person's own function, as for Rex: it gives the tab to claude.
    own = home / ".zshrc"
    kept = own.read_text()
    own.write_text("""claude() { [[ $ZSH_EVAL_CONTEXT == toplevel:shfunc ]] && exec /bin/sh -c '"$0" "$@"; s=$?\n exit $s' "$commands[claude]" "$@"; }\n""" + kept)
    shell = Shell(TERM_PROGRAM="rex")
    pid, _, _, under = shell.claude()
    check(under, "a claude function of one's own goes through the helper too, in Rex as well")
    shell.key(b"\x04")
    check(until(lambda: not alive(pid)) and until(lambda: os.waitpid(shell.pid, os.WNOHANG)[0], 4), "and still closes its tab")
    own.write_text(kept)
    shell = Shell(HOME=str(home) + "/")
    count = len(runs())
    run = shell.claude()
    time.sleep(0.5)
    check(run[3] and len(runs()) == count + 1 and "ClangNotch" not in run[2], "a home with a slash behind it: the launcher doesn't find itself", run)
    shell.key(b"\x04")
    shell.close()
    for name, more in (("SSH", dict(SSH_CONNECTION="x")), ("tmux", dict(TMUX="x"))):
        shell = Shell(**more)
        check(not shell.claude()[3], f"over {name} it runs alone")
        shell.key(b"\x04")
        shell.close()


def agy():
    place = home / ".local/bin/agy"
    place.write_text(AGY)
    place.chmod(0o755)
    shell = Shell()
    # Over at once, or with no screen of its own.
    count = len(runs())
    for line in ("agy models", "agy mcp list", "agy -p hello", "agy --print=hello", "agy --prompt hello", "agy --hub", "agy -version", "agy --help"):
        run = shell.claude(line)
        check(not run[3], f"{line} runs alone", run)
        shell.key(b"\x04")
        check(shell.code() == 7, f"{line}: ends as always")
    check(len(runs()) == count + 8, "each once", len(runs()) - count)
    # The words of a prompt or another option's value are no command.
    pid, arguments, path, under = shell.claude("agy --model gemini-secret -i 'help with models'")
    check(under and arguments == ["--model", "gemini-secret", "-i", "help with models"] and "ClangNotch" not in path, "agy runs under the helper with its arguments", arguments)
    file, facts = record(pid)
    text = file.read_text()
    check(drive("record", pid).split() == [file.stem, facts["owner"]] and facts.get("agent") == "agy", "the app finds its record", text)
    check("gemini-secret" not in text and "opt=" not in text and not facts.get("session"), "with none of its options, and no conversation of Claude's", text)
    time.sleep(0.4)
    check(drive("write", pid, "from the phone").split("\n") == ["wrote", "shown"], "a phone's message goes in")
    os.kill(int(facts["owner"]), signal.SIGKILL)
    check(until(lambda: drive("record", pid).split()[1:] not in ([], [facts["owner"]])) and alive(pid), "the same agy, taken over")
    file, facts = record(pid)
    check(until(lambda: "agent=agy" in file.read_text()), "still known for agy", file.read_text())
    time.sleep(0.6)
    shell.out = b""
    for half in ("side", "owner"):
        os.kill(int(facts[half]), signal.SIGKILL)
    check(isinstance(shell.code(), int) and not alive(pid) and b"Resume" not in shell.out and b"Claude" not in shell.out, "all of it lost: no conversation of Claude's is offered", shell.out[-400:])
    check(b"\x1b[?1049l" in shell.out, "and the terminal is put right")
    until(lambda: not records())
    shell.close()
    shell = Shell()
    # Never without the stand-in there: the places after it hold this Mac's own agy.
    run = shell.claude("path=(${path:#$HOME/.local/bin}); agy")
    check(run[3], "found where its installer puts it, with none in the path")
    shell.key(b"\x04")
    check(shell.code() == 7 and until(lambda: not records()), "and ends as always", records())
    shell.close()


def losses():
    shell = Shell()
    pid = shell.claude("claude --model haiku --disallowedTools Bash")[0]
    for name in ("SIGKILL", "SIGSEGV"):
        file, facts = record(pid)
        os.kill(int(facts["owner"]), getattr(signal, name))
        check(until(lambda: drive("record", pid).split()[1:] not in ([], [facts["owner"]])) and alive(pid), f"{name}: the same claude, taken over")
        time.sleep(0.6)
        shell.key("still" + name)
        check(shell.shows("still" + name), "and typing works")
    time.sleep(0.4)
    check(drive("write", pid, "again").startswith("wrote"), "so do messages")
    answer = drive("replaced", pid, record(pid)[1]["side"], "first")
    check(answer == "wrote", "the first message after the socket's half is replaced goes in", answer)
    file, facts = record(pid)
    until(lambda: re.search(r"session=0a", file.read_text()), 8)
    conversation = record(pid)[1]["session"]
    os.kill(int(facts["side"]), signal.SIGKILL)
    os.kill(int(facts["owner"]), signal.SIGKILL)
    check(shell.shows("Resume the conversation?", 10) and not alive(pid), "all of it lost: the shell asks")
    count = len(runs())
    time.sleep(0.2)
    shell.line("y")
    until(lambda: len(runs()) > count)
    check(runs()[-1][1] == ["--resume", conversation, "--model", "haiku"] and runs()[-1][3], "resumed by its id", runs()[-1][1])
    check(b"left out" in shell.out, "and it says that an option is missing")
    pid = runs()[-1][0]
    shell.shows(f"READY{pid}")
    # Told to end, with the record settled late: no question.
    owner = int(record(pid)[1]["owner"])
    shell.out = b""
    os.kill(owner, signal.SIGTERM)
    check(isinstance(shell.code(), int) and b"Resume" not in shell.out and until(lambda: not records()), "told to end: not asked about", (b"Resume" in shell.out, records(), [Path(f).read_text() for f in records() if f.endswith("rec")]))
    # The whole terminal goes while the helper is lost.
    pid = shell.claude()[0]
    file, facts = record(pid)
    os.kill(int(facts["shell"]), signal.SIGKILL)
    os.kill(int(facts["owner"]), signal.SIGKILL)
    check(until(lambda: not alive(pid)) and until(lambda: not records()), "helper and terminal gone: claude doesn't stay behind", records())
    shell.close()


def broken():
    helper = Path(glob.glob(f"{terminal}/helper/*/*")[0])
    good = helper.read_bytes()

    def alone(name):
        shell = Shell()
        run = shell.claude()
        check(not run[3], f"{name}: claude runs alone")
        shell.key(b"\x04")
        check(shell.code() == 7, f"{name}: once")
        shell.close()

    helper.write_bytes(b"\xcf\xfa\xed\xfe" + b"x" * 5000)
    alone("a damaged helper")
    helper.unlink()
    alone("no helper")
    sync(True)
    check(helper.read_bytes() == good, "put back at the next start")
    app.rename(home / "Trash.app")
    alone("the app deleted")
    (home / "Trash.app").rename(app)

    # Damaged under a running session: macOS kills it again and again.
    shell = Shell()
    pid = shell.claude()[0]
    owner = int(record(pid)[1]["owner"])
    helper.unlink()
    helper.write_text("#!/bin/sh\nkill -9 $$\n")
    helper.chmod(0o755)
    os.kill(owner, signal.SIGKILL)
    check(shell.code() == 137, "a helper that only dies gives the shell back")
    os.kill(pid, signal.SIGKILL)
    shell.close()
    sync(True)

    # An update while a session runs.
    shell = Shell()
    pid = shell.claude()[0]
    newer = home / "newer/ClangNotchTerminalHelper"
    newer.parent.mkdir()
    subprocess.run(["sh", root / "TerminalHelper/build.sh", newer, "-DTESTING", '-DTEAM_ID="Y"'], check=True)
    sync(True, newer)
    check(helper.exists() and len(glob.glob(f"{terminal}/helper/*")) == 2, "an update leaves the running helper's own copy")
    os.kill(int(record(pid)[1]["side"]), signal.SIGKILL)
    time.sleep(1.5)
    check(until(lambda: drive("write", pid, "updated").startswith("wrote")), "and that session still takes messages")
    sync(False)
    check(alive(pid) and drive("write", pid, "off now").startswith("wrote"), "turning it off leaves a running session")
    shell.key(b"\x04")
    check(shell.code() == 7, "which ends as always")
    check(not shell.claude()[3], "an open shell runs claude alone from then on")
    shell.key(b"\x04")
    shell.close()
    sync(True, newer)
    check(not helper.exists(), "the old copy goes once nothing uses it")


SCREEN = """#include "screen.h"
int main(void) {
    static Screen s;
    static uint8_t in[4096];
    size_t n = fread(in, 1, sizeof in, stdin), len;
    s.autowrap = true;
    screenSize(&s, 2, 40);
    feed(&s, in, n);
    char *o = dump(&s, &len);
    fwrite(o, 1, len, stdout);
}
"""


def screen():
    """What a program prints goes on to a terminal again at a repaint."""
    (home / "screen.c").write_text(SCREEN)
    subprocess.run(["cc", "-w", "-I", root / "TerminalHelper", home / "screen.c", "-o", home / "screen"], check=True)
    lost = "\ufffd".encode()
    for name, given, shown in (
            ("a C1 control", b"\xc2\x9b", b""), ("a C1 control, overlong", b"\xe0\x82\x9b", lost),
            ("an escape in two bytes", b"\xc0\x9b", lost), ("in three", b"\xe0\x80\x9b", lost), ("in four", b"\xf0\x80\x80\x9b", lost),
            ("a surrogate", b"\xed\xa0\x80", lost), ("past the last character", b"\xf4\x90\x80\x80", lost),
            *((text, text.encode(), text.encode()) for text in ("\u00a0", "é", "한글", "\ud7a3", "\ue000", "👍🏽", "👨‍👩‍👧", "\U0010ffff"))):
        out = subprocess.run([home / "screen"], input=b"a" + given + b"[2Jb", capture_output=True, check=True).stdout
        check(out.split(b"\n")[0].rstrip(b" ") == b"a" + shown + b"[2Jb", "the screen keeps " + ascii(name), out[:40])


def diagnostics():
    drive("note")
    file = terminal / "diagnostics.jsonl"
    text = file.read_text()
    events = {json.loads(line)["event"] for line in text.splitlines()}
    wanted = {"session started", "session ended", "helper lost", "taken over", "resumed", "screen helper replaced", "terminal gone",
              "connection refused", "connected", "message"}
    check(wanted <= events, "every kind of loss is noted", wanted - events)
    leaks = [word for word in ("secret", "phone", "0a1b2c3d", str(home), "haiku") if word in text]
    check(not leaks and file.stat().st_mode & 0o777 == 0o600, "with no text, folder or conversation in it", leaks)


try:
    setup()
    for part in (screen, shell_file, everyday, agy, losses, broken, diagnostics):
        part()
finally:
    left = subprocess.run(["pgrep", "-f", str(home)], capture_output=True, text=True).stdout.split()
    for pid in left:
        os.kill(int(pid), signal.SIGKILL)
    shutil.rmtree(home, ignore_errors=True)
check(not left, "no process is left", left)
print("Terminal helper checks: " + ("passed" if not failures else f"{failures} failed"))
sys.exit(bool(failures))
