#!/usr/bin/env python3
"""What the terminal helper (TerminalHelper/) does after a loss, with many sessions at once and with input
from two sides. Built from the sources; `claude`, the terminal app and the app's side are stand-ins, in a
folder of their own. Signals go only to processes whose program is the build in that folder.

  run_terminal_helper_recovery_checks.py [--folder SHORT_EMPTY_FOLDER] [--helper BUILT] [--only name,name]

Leaves result.json in the folder; with no --folder it uses a new one under /tmp and removes it when all pass."""
import argparse
import ctypes
import fcntl
import json
import os
import pty
import random
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--folder")
parser.add_argument("--helper", help="an earlier -DTESTING build, instead of building the sources")
parser.add_argument("--only", default="")
options = parser.parse_args()
root = Path(__file__).resolve().parent.parent
base = Path(options.folder or tempfile.mkdtemp(prefix="cn-th-", dir="/tmp")).resolve()
base.mkdir(parents=True, exist_ok=True)
if any(base.iterdir()):
    sys.exit(f"{base} is not empty")
helper, claude, terminal, home = base / "ClangNotchTerminalHelper", base / "claude", base / "t", base / "h"
libproc = ctypes.CDLL("/usr/lib/libproc.dylib")

# Clears and draws its rows after a change of size, but nothing when the window only grew taller, as Claude
# Code does. Writes down every byte it reads.
CLAUDE = f"""#!{sys.executable}
import fcntl, json, os, select, signal, struct, sys, termios, time, tty
home, me = os.environ["HOME"], os.getpid()
session = "0a1b2c3d-0000-4000-8000-%012d" % me
json.dump(dict(pid=me, sessionId=session), open(home + "/.claude/sessions/%d.json" % me, "w"), separators=(",", ":"))
old = termios.tcgetattr(0); tty.setraw(0)
log = open(os.environ["CHECK_LOG"], "ab", 0)
r, w = os.pipe(); os.set_blocking(w, False); signal.set_wakeup_fd(w); signal.signal(signal.SIGWINCH, lambda *_: None)
drawn = (999, 0)
def draw():
    global drawn
    rows, cols = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, b"\\0" * 8))[:2]
    grew, drawn = cols == drawn[1] and rows >= drawn[0], (rows, cols)
    if grew: return
    os.write(1, b"\\x1b[?2026h\\x1b[H" + b"\\r\\n".join("\\x1b[2K줄 {{}}".format(i).encode() for i in range(rows)) + b"\\x1b[?2026l")
os.write(1, b"\\x1b[>1u\\x1b[?2004h\\x1b[?1004h"); draw(); os.write(1, b"READY")
while True:
    ready = select.select([0, r], [], [])[0]
    if r in ready: time.sleep(float(os.environ.get("CHECK_DRAW", 0))); os.read(r, 99); draw()
    if 0 in ready:
        data = os.read(0, 65536)
        if data in (b"", b"\\x04"): termios.tcsetattr(0, termios.TCSADRAIN, old); os._exit(7)
        log.write(data); os.write(1, b"\\x1b[2;1H%d" % len(data))
        if data.endswith(b"@NAP"): time.sleep(0.6)
"""
# The order of the launcher the app writes.
SHELL = """h=$1; shift; "$h" "$@"; code=$?; tries=0
while [ $code -gt 128 ] && [ $tries -lt 20 ]; do
  tries=$((tries + 1)); "$h" --recover mine "$1" $code en; next=$?
  [ $next -eq 125 ] && break
  code=$next
done
exit $code"""
# Makes the first socketpair calls after the program started fail, as with no descriptors to spare.
FAILING = """#include <sys/socket.h>
#include <errno.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
static int fails(int d, int t, int p, int *s) {
    const char *f = getenv("CHECK_FAIL");
    if (f && !unlink(f)) { errno = EMFILE; return -1; }
    return socketpair(d, t, p, s);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } i = {(const void *)fails, (const void *)socketpair};
"""

lock, failures, result = threading.Lock(), [], {}


def check(passed, what, more=""):
    if not passed:
        with lock:
            failures.append(what)
            print("FAIL", what, more, flush=True)
    return passed


def pidpath(pid):
    buffer = ctypes.create_string_buffer(4096)
    return buffer.value.decode() if libproc.proc_pidpath(pid, buffer, len(buffer)) > 0 else ""


def until(what, seconds=8.0, step=0.005):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        found = what()
        if found:
            return found
        time.sleep(step)
    return what()


def spread(values):
    values = sorted(values)
    if not values:
        return None
    at = lambda q: round(values[min(len(values) - 1, int(q * len(values)))], 3)
    return dict(n=len(values), p50=at(.5), p95=at(.95), p99=at(.99), max=round(values[-1], 3))


def strike(pid, sign=signal.SIGKILL):
    if pidpath(pid) != str(helper):
        raise RuntimeError(f"not this check's helper: {pid}")
    os.kill(pid, sign)
    return time.monotonic()


class Link:
    """The app's connection, by the rules of TerminalLink and HelperPrompt."""

    def __init__(self, session, seconds=3):
        self.id, self.rest = session.id, b""
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(seconds)
        try:
            self.socket.connect(str(terminal / f"{session.id}.sock"))
            hello = self.line().split()
            self.side, self.owner = int(hello[3]), int(hello[6])
        except (OSError, IndexError):
            self.socket.close()
            raise ConnectionError

    def more(self):
        data = self.socket.recv(65536)
        if not data:
            raise ConnectionError
        self.rest += data

    def line(self):
        while b"\n" not in self.rest:
            self.more()
        line, self.rest = self.rest.split(b"\n", 1)
        return line.decode()

    def screen(self, what="SCREEN"):
        self.socket.sendall(what.encode() + b"\n")
        facts = dict(p.split("=") for p in self.line().split()[1:])
        while len(self.rest) < int(facts["len"]):
            self.more()
        facts["text"], self.rest = self.rest[:int(facts["len"])], self.rest[int(facts["len"]):]
        return facts

    def look(self):
        for _ in range(8):
            facts = self.screen()
            if facts["owned"] != "1":
                return None
            if facts["stale"] == "0" and facts["sync"] == "0":
                return facts
            time.sleep(0.02)
        return None

    def write(self, data, seq, hold=0, to=None):
        self.socket.sendall(b"WRITE %s %d %d %d\n" % ((to or self.id).encode(), int(seq), hold, len(data)) + data)
        return self.line()

    def release(self):
        self.socket.sendall(b"RELEASE\n")
        self.line()

    def close(self):
        self.socket.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


class Session:
    count = 0

    def __init__(self, *arguments, cwd=None, alone=False, **more):
        Session.count += 1
        self.log = base / f"in-{Session.count}"
        self.sent, self.out, self.id = b"", b"", None
        self.cwd = cwd or home
        environment = dict(HOME=str(home), TERM="xterm-256color", LANG="ko_KR.UTF-8", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
                           CLANGNOTCH_TERMINAL_DIR=str(terminal), CLANGNOTCH_TERMINAL_APP=pidpath(os.getpid()),
                           CHECK_LOG=str(self.log)) | more
        command = [str(helper), str(claude), *arguments]
        master, slave = os.openpty()
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
        self.fd = master
        self.process = subprocess.Popen(command if alone else ["/bin/sh", "-c", SHELL, "sh", *command], stdin=slave, stdout=slave, stderr=slave,
                                        env=environment, cwd=self.cwd, start_new_session=True,
                                        preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))
        os.close(slave)
        os.set_blocking(master, False)
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        while True:
            try:
                if select.select([self.fd], [], [], 0.2)[0]:
                    data = os.read(self.fd, 65536)
                    if not data:
                        return
                    self.out += data
            except BlockingIOError:
                continue
            except (OSError, ValueError):
                return

    def ready(self):
        """Its program runs and its record is there."""
        def found():
            for file in terminal.glob("*.rec"):
                facts = self.facts(file)
                if str(self.process.pid) in (facts.get("shell"), facts.get("owner")):
                    return file.stem
        self.id = until(found, 20)
        ok = check(self.id and until(lambda: b"READY" in self.out, 20), "a session starts")
        if ok:
            self.kid = int(self.facts()["kid"])
        return ok

    def facts(self, file=None):
        try:
            lines = (file or terminal / f"{self.id}.rec").read_text().splitlines()
        except OSError:
            return {}
        facts = dict(line.split("=", 1) for line in lines)
        facts["opts"] = [line[4:] for line in lines if line.startswith("opt=")]
        return facts

    def key(self, data):
        self.sent += data
        self.raw(data)

    def raw(self, data):
        while data:
            select.select([], [self.fd], [], 5)
            try:
                data = data[os.write(self.fd, data):]
            except BlockingIOError:
                pass

    def got(self):
        return self.log.read_bytes() if self.log.exists() else b""

    def whole(self, seconds=8):
        return until(lambda: self.got() == self.sent, seconds)

    def link(self, seconds=8, other_than=None):
        def reach():
            try:
                link = Link(self)
            except OSError:
                return None
            if link.side == other_than or not link.owner:
                link.close()
                return None
            return link
        return until(reach, seconds)

    def message(self, data, tries=30):
        """Which try went in, and what the others were told."""
        told = []
        for number in range(1, tries + 1):
            link = self.link(2)
            if not link:
                told.append("no link")
                continue
            with link:
                facts = link.look()
                answer = link.write(data, facts["seq"]) if facts else "not whole"
            if answer.startswith("OK"):
                self.sent += data
                return number, told
            told.append(answer)
            time.sleep(0.1)
        return 0, told

    def halves(self):
        with self.link() as link:
            return link.side, link.owner

    def lose_owner(self):
        old = self.halves()[1]
        at = strike(old)
        def new():
            try:
                with Link(self) as link:
                    return link.owner not in (0, old)
            except OSError:
                return False
        return time.monotonic() - at if check(until(new, 15, 0.002), "a lost owner is replaced") else None

    def lose_side(self, seconds):
        old = self.halves()[0]
        at = strike(old)
        link = self.link(seconds, other_than=old)
        if link:
            link.close()
            return time.monotonic() - at
        return None

    def end(self, name):
        same = self.whole()
        check(same, f"{name}: claude read exactly what was typed and sent", (len(self.got()), len(self.sent)))
        self.raw(b"\x04")
        try:
            self.process.wait(15)
        except subprocess.TimeoutExpired:
            check(False, f"{name}: it ends")
        check(until(lambda: not list(terminal.glob(f"{self.id}*"))), f"{name}: no record or socket is left")
        os.close(self.fd)


# MARK: The checks

def side_after_takeover():
    other = home / "other"
    other.mkdir()
    session = Session("--model", "haiku", "--disallowedTools", "Bash", "a secret prompt", cwd=other)
    if not session.ready():
        return
    until(lambda: session.facts().get("session"), 5)
    before, rows = session.facts(), []
    for number in range(3):
        taken = session.lose_owner()
        back = session.lose_side(12)
        if not check(back, f"side after takeover {number + 1}: it comes back"):
            rows.append(dict(taken=taken, side=None))
            break
        after = session.facts()
        kept = {k: after.get(k) == before.get(k) for k in ("opts", "left", "cwd", "session", "kid", "born")}
        check(all(kept.values()), f"side after takeover {number + 1}: the record keeps what it had", kept)
        tries, told = session.message(f"인계 뒤 메시지 {number} ".encode())
        check(tries, f"side after takeover {number + 1}: a message goes in", told)
        session.key("키보드 ".encode())
        check(session.whole(), f"side after takeover {number + 1}: typing works")
        rows.append(dict(taken=round(taken, 3), side=round(back, 3), tries=tries, told=told))
    # Twice in one owner's life.
    back = session.lose_side(12) if rows[-1]["side"] else None
    rows.append(dict(second_side=back and round(back, 3)))
    check(back, "side after takeover: a second one in the same owner comes back too")
    check("secret" not in (terminal / f"{session.id}.rec").read_text(), "the prompt is not written down")
    result["side after takeover"] = rows
    events = [json.loads(line) for line in (terminal / "diagnostics.jsonl").read_text().splitlines()]
    starts = sum(e["event"] == "session started" and e["id"] == session.id for e in events)
    check(starts == 1, "a replaced side is no new session in the diagnostics", starts)
    session.end("side after takeover")


def resumed_elsewhere():
    """All of it lost after a takeover and a new side: the shell still offers to go on, with its options."""
    session = Session("--model", "haiku")
    if not session.ready():
        return
    until(lambda: session.facts().get("session"), 5)
    want = session.facts()["session"]
    (home / ".claude/projects/p" / f"{want}.jsonl").write_text("{}\n")
    session.lose_owner()
    if check(session.lose_side(12), "all lost later: the side comes back"):
        side, owner = session.halves()
        strike(side)
        strike(owner)
        check(until(lambda: b"Resume the conversation?" in session.out, 12), "all lost later: the shell asks", session.facts())
    until(lambda: not pidpath(session.kid), 5)
    session.raw(b"n\r")
    try:
        session.process.wait(10)
    except subprocess.TimeoutExpired:
        session.process.kill()
    os.close(session.fd)


def first_message():
    """The moment a new side answers, by the app's own rule of eight looks 20 ms apart."""
    sessions, rows = [Session(CHECK_DRAW="0.15") for _ in range(5)], []  # drawn as slowly as a long conversation may be

    def body(session):
        if not session.ready():
            return
        for number in range(3):
            back = session.lose_side(20)
            at = time.monotonic()
            tries, told = session.message("보조가 바뀐 뒤 첫 메시지 ".encode())
            with lock:
                rows.append((back, tries, (time.monotonic() - at) * 1000, told))
        session.end("first message")
    each(body, sessions)
    first = sum(r[1] == 1 for r in rows)
    result["first message after a new side"] = dict(first_try=first, of=len(rows), ms=spread([r[2] for r in rows]), told=sorted({t for r in rows for t in r[3]}))
    check(first == len(rows) == 15, "first message after a new side: at once", result["first message after a new side"])


def crowded_socket():
    """A side too busy to accept: other sessions that start must not take its socket away."""
    session = Session()
    if not session.ready():
        return
    side = session.halves()[0]
    time.sleep(3.2)  # younger ones are left alone
    strike(side, signal.SIGSTOP)
    crowd = []
    for _ in range(40):
        one = socket.socket(socket.AF_UNIX)
        one.setblocking(False)
        try:
            one.connect(str(terminal / f"{session.id}.sock"))
        except OSError as error:
            crowd.append(error.errno)
            one.close()
            break
        crowd.append(one)
    others = [Session() for _ in range(2)]
    for other in others:
        other.ready()
    there = (terminal / f"{session.id}.sock").exists()
    result["crowded socket"] = dict(connections_before_refusal=len(crowd) - 1, kept=there)
    check(there, "a full socket is not taken for a dead one")
    for one in crowd:
        if isinstance(one, socket.socket):
            one.close()
    strike(side, signal.SIGCONT)
    if there:
        check(session.message(b"after the crowd ")[0], "and it takes messages afterwards")
    for one in [session, *others]:
        one.end("crowded socket")
    # One whose program is gone goes.
    stale = terminal / "00000000000000aa.sock"
    dead = socket.socket(socket.AF_UNIX)
    dead.bind(str(stale))
    dead.close()
    time.sleep(3.2)  # younger ones are left alone
    last = Session()
    last.ready()
    check(until(lambda: not stale.exists(), 3), "a dead socket is still cleared away")
    last.end("crowded socket")


def held_paste():
    """A large paste at the Mac while the keyboard waits for the app."""
    session = Session()
    if not session.ready():
        return
    time.sleep(0.4)
    with session.link() as link:
        seq = link.look()["seq"]
        answer = link.write(b"@NAP", seq, 2000)
        check(answer.startswith("OK"), "held paste: the first write goes in", answer)
        session.sent += b"@NAP"
        paste = ("붙여넣은 글 " * 60000).encode()[:900000]
        session.raw(paste)
        time.sleep(0.75)
        big = ("폰 " * 70000).encode()[:260000 - 4] + b"@NAP"
        second = link.write(big, answer.split()[1], 0)
        if second.startswith("OK"):
            session.sent += big
        session.sent += paste
        link.release()
        same = session.whole(15)
        check(same, "held paste: no key is lost", (len(session.got()), len(session.sent), second))
        result["held paste"] = dict(second_write=second.split()[0:2], typed=len(paste), missing=len(session.sent) - len(session.got()))
        session.sent = session.got()
    session.end("held paste")


def reports():
    """What a terminal sends by itself, against what a person does, between a look and a write."""
    session, rows = Session(), {}
    if not session.ready():
        return
    cases = {"focus out": (b"\x1b[O", True), "focus in": (b"\x1b[I", True), "pointer moved": (b"\x1b[<35;10;5M\x1b[<35;11;5M", True),
             "click": (b"\x1b[<0;10;5M", False), "drag": (b"\x1b[<32;10;5M", False), "wheel": (b"\x1b[<64;10;5M", False),
             "size and kind": (b"\x1b[6;16;8t\x1b[?62;22c", True), "name, keys and mode": (b"\x1bP>|rex 1.0.1\x1b\\\x1b[?0u\x1b[?2026;2$y", True),
             "colour": (b"\x1b]11;rgb:0000/0000/0000\x07", True), "size and key": (b"\x1b[6;16;8tx", False),
             "option-P": (b"\x1bP", False), "cut short": (b"\x1b]11;rgb:00", False), "ctrl-U as a sequence": (b"\x1b[117;5u", False),
             "F3": (b"\x1b[1;2R", False), "paste": (b"\x1b[200~\x1b[6;16;8t\x1b[201~", False),
             "arrow": (b"\x1b[A", False), "key": (b"x", False), "focus and key": (b"\x1b[Ix", False), "escape": (b"\x1b", False)}
    for name, (data, goes) in cases.items():
        time.sleep(2.2)
        with session.link() as link:
            seq = link.look()["seq"]
            session.key(data)
            session.whole()
            answer = link.write(b"(phone)", seq)
            if answer.startswith("OK"):
                session.sent += b"(phone)"
            rows[name] = answer.split()[0] + ("" if answer.startswith("OK") else " " + answer.split()[1])
            check(answer.startswith("OK") == goes, f"{name}: {'no key' if goes else 'counts as input'}", answer)
    result["between a look and a write"] = rows
    session.end("reports")


def side_not_started():
    """The side can't be started for a moment: at the start, and as a replacement."""
    source, library, flag = base / "failing.c", base / "failing.dylib", base / "fail"
    source.write_text(FAILING)
    subprocess.run(["xcrun", "clang", "-dynamiclib", "-o", library, source], check=True)
    more = dict(DYLD_INSERT_LIBRARIES=str(library), CHECK_FAIL=str(flag))
    flag.touch()
    session = Session(alone=True, **more)
    check(until(lambda: not flag.exists(), 5), "side not started: the failure was used")
    if session.ready():
        flag.touch()
        side = session.halves()[0]
        at = strike(side)
        link = session.link(15, other_than=side)
        check(not flag.exists() and link, "side not started: tried again as a replacement")
        result["side not started"] = dict(replacement_after=round(time.monotonic() - at, 3) if link else None)
        if link:
            link.close()
            session.message(b"after a failed start ")
        session.end("side not started")
    else:
        session.process.terminate()


def modes_after_both():
    """The side is lost, then the owner: the terminal keeps what the program asked for before."""
    session = Session()
    if not session.ready():
        return
    session.lose_side(12)
    session.message(b"looked at ")
    time.sleep(0.5)
    mark = len(session.out)
    session.lose_owner()
    time.sleep(0.5)
    after = session.out[mark:]
    lost = b"\x1b[<9u" in after and b"\x1b[>1u" not in after
    result["modes after both were lost"] = dict(keyboard_mode_kept=not lost)
    check(not lost, "side then owner lost: the keyboard mode stays")
    session.end("modes after both")


def each(body, sessions):
    def guarded(session):
        try:
            body(session)
        except Exception as error:
            check(False, f"{body.__name__}: {error!r}")
    threads = [threading.Thread(target=guarded, args=(s,)) for s in sessions]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()


def together():
    """Sixteen at once: typing at the Mac, long messages and reconnections, each marked with its session."""
    sessions = [Session() for _ in range(16)]
    keys, writes, connects, refused = [], [], [], {}
    crossed, started = [], time.monotonic()

    def body(session):
        if not session.ready():
            return
        mine, rng = session.id.encode(), random.Random(session.id)
        other = next(s for s in sessions if s is not session)
        until(lambda: other.id, 20)
        for number in range(25):
            word = b"<K" + mine + b">" + "한글 직접 입력".encode() + b"</K>"
            size = len(session.got())
            at = time.monotonic()
            session.key(word)
            if until(lambda: len(session.got()) >= size + len(word), 5, 0.0002):
                keys.append((time.monotonic() - at) * 1000)
            time.sleep(0.3)
            at = time.monotonic()
            link = session.link()
            connects.append((time.monotonic() - at) * 1000)
            with link:
                facts = link.look()
                if not facts:
                    refused["not whole"] = refused.get("not whole", 0) + 1
                    continue
                if number % 5 == 0:
                    answer = link.write(b"not for you", facts["seq"], to=other.id)
                    check(answer == "NO instance", "a message for another session is refused", answer)
                body_ = "긴 글입니다. " * rng.choice([1, 50, 700, 4500])
                data = b"<P" + mine + b">" + body_.encode() + b"</P>"
                size = len(session.got())
                at = time.monotonic()
                answer = link.write(data, facts["seq"], 300)
                if not answer.startswith("OK"):
                    refused[answer] = refused.get(answer, 0) + 1
                    continue
                session.sent += data
                typed = b"<K" + mine + b">" + "붙잡힌 동안".encode() + b"</K>"
                session.key(typed)  # the person types while the message goes in: it comes after, whole
                if until(lambda: len(session.got()) >= size + len(data), 5, 0.0005):
                    writes.append((len(data), (time.monotonic() - at) * 1000))
                link.release()
            session.whole()
        text = session.got()
        for one in sessions:
            if one is not session and one.id and one.id.encode() in text:
                crossed.append(one.id)
        session.end("together")
    each(body, sessions)
    check(not crossed, "nothing typed in one session reaches another")
    result["together"] = dict(sessions=16, seconds=round(time.monotonic() - started, 1), key_ms=spread(keys), connect_ms=spread(connects),
                              write_ms={f"{a}-{b}B": spread([m for n, m in writes if a <= n < b]) for a, b in ((0, 1000), (1000, 20000), (20000, 200000))},
                              refused=refused, crossed=len(crossed))
    check(sum(refused.values()) == 0, "together: no message was refused", refused)


for folder in (terminal, home, home / ".claude", home / ".claude/sessions", home / ".claude/projects", home / ".claude/projects/p"):
    folder.mkdir(mode=0o700)
claude.write_text(CLAUDE)
claude.chmod(0o755)
if options.helper:
    helper.write_bytes(Path(options.helper).read_bytes())
    helper.chmod(0o755)
else:
    subprocess.run(["sh", root / "TerminalHelper/build.sh", helper, "-DTESTING", '-DTEAM_ID="X"', "-Werror"], check=True)


def run(part):
    if options.only and part.__name__ not in options.only.split(","):
        return
    began = time.monotonic()
    try:
        part()
    except Exception as error:
        check(False, f"{part.__name__}: {error!r}")
    print(f"done {part.__name__} {time.monotonic() - began:.1f}s", flush=True)


# They don't touch each other's sessions. `together` is timed, so it has the machine to itself.
threads = [threading.Thread(target=run, args=(part,)) for part in
           (side_after_takeover, resumed_elsewhere, first_message, crowded_socket, held_paste, reports, side_not_started, modes_after_both)]
for thread in threads:
    thread.start()
for thread in threads:
    thread.join()
run(together)
time.sleep(1)
left = [int(p) for p in subprocess.run(["pgrep", "-f", str(base) + "/"], capture_output=True, text=True).stdout.split() if int(p) != os.getpid()]
left = [p for p in left if pidpath(p) == str(helper) or str(claude) in subprocess.run(["ps", "-o", "command=", "-p", str(p)], capture_output=True, text=True).stdout]
for pid in left:
    os.kill(pid, signal.SIGKILL)
check(not left, "no process is left", left)
(base / "result.json").write_text(json.dumps(dict(failures=failures, **result), ensure_ascii=False, indent=1))
print(json.dumps(result, ensure_ascii=False, indent=1))
print("Terminal helper recovery checks: " + ("passed" if not failures else f"{len(failures)} failed"))
if not options.folder and not failures:
    shutil.rmtree(base, ignore_errors=True)
sys.exit(bool(failures))
