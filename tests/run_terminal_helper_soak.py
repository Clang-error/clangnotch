#!/usr/bin/env python3
"""A soak of the terminal helper: TerminalHelper/ and the app's own way into it (ClaudePromptTyper,
HelperPrompt, TerminalLink), built from the sources, with many sessions at once for --minutes.

Stand-ins: `claude` (it draws a prompt box and writes down every byte it reads), the terminal app, and
the peer check by path that -DTESTING allows. No model, setting or installed app is touched.

  run_terminal_helper_soak.py --folder SHORT_EMPTY_FOLDER [--minutes 17]

Leaves metrics.csv and result.json in the folder."""
import argparse
import csv
import ctypes
import fcntl
import glob
import json
import os
import pty
import random
import re
import select
import signal
import socket
import struct
import subprocess
import sys
import termios
import threading
import time
import traceback
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--folder", required=True)
parser.add_argument("--minutes", type=float, default=17)
options = parser.parse_args()
root = Path(__file__).resolve().parent.parent
base = Path(options.folder).absolute()
base.mkdir(parents=True, exist_ok=True)
if any(base.iterdir()):
    sys.exit(f"{base} is not empty")
# The sockets' folder is short; the home's own name for it, which the shell's line uses, leads there.
terminal, home = base / "t", base / "h"
work, app = home / "work", home / "ClangNotch.app"
built, driver = base / "ClangNotchTerminalHelper", base / "driver"
logs = base / "logs"

CLAUDE = f"""#!{sys.executable}
import codecs, fcntl, json, os, select, signal, struct, sys, termios, time, tty, unicodedata
home, me = os.environ["HOME"], os.getpid()
kind, logs = os.environ["SOAK_KIND"], os.environ["SOAK_LOGS"] + "/%d" % me
conversation = "0a1b2c3d-0000-4000-8000-%012d" % me
json.dump(dict(pid=me, sessionId=conversation, startedAt=int(time.time() * 1000)), open(home + "/.claude/sessions/%d.json" % me, "w"), separators=(",", ":"))
open(home + "/.claude/projects/p/" + conversation + ".jsonl", "w").write("x")
os.makedirs(logs)
got, shown = open(logs + "/in", "wb", 0), open(logs + "/out", "wb", 0)
def out(data):
    shown.write(data)
    while data: data = data[os.write(1, data):]
def width(c):
    n = ord(c)
    if unicodedata.combining(c) or 0x1160 <= n <= 0x11FF: return 0
    return 2 if unicodedata.east_asian_width(c) in "WF" else 1
def wide(text): return sum(map(width, text))
def wrap(text, most):
    rows = []
    for line in text.split("\\n"):
        row, used = "", 0
        for i, word in enumerate(line.split(" ")):
            size = wide(word)
            if i and used + 1 + size <= most: row += " " + word; used += 1 + size
            elif not i: row, used = word, size
            else: rows.append(row); row, used = word, size
        rows.append(row)
    return rows
text, pasted, sent, tick, rest, winch = "", None, 0, 0, b"", False
decoder = codecs.getincrementaldecoder("utf-8")("strict")
def draw(anew=False):
    height, columns = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, b" " * 8))[:2]
    content = text if pasted is None else "[Pasted text #1" + (" +%d lines" % pasted.count("\\n") if "\\n" in pasted else "") + "]"
    rows = wrap(content, columns - 4)
    most = max(3, height // 2 - 5)
    hidden = max(0, len(rows) - most)
    start = "\\u2500\\u2500\\u2500 \\u2191 %d more " % hidden if hidden else ""
    lines = ["\\u25cf 작업 중 %d %s" % (tick, "한글 출력 확인 " * (i % 5)) for i in range(max(0, height - len(rows) + hidden - 3))]
    lines = [l[:columns // 2 - 1] for l in lines]
    lines.append(start + "\\u2500" * (columns - len(start)))
    lines += [("\\u276f\\u00a0" if i == 0 and not hidden else "  ") + r for i, r in enumerate(rows[hidden:])]
    at = len(lines)
    lines += ["\\u2500" * columns, "  \\u23f5\\u23f5 auto mode on (shift+tab to cycle)"]
    out(("\\x1b[?2026h" + ("\\x1b[2J" if anew else "") + "\\x1b[H" + "\\r\\n".join(l + "\\x1b[K" for l in lines) + "\\x1b[%d;3H\\x1b[?2026l" % at).encode())
def resized(*_):
    global winch
    winch = True
signal.signal(signal.SIGWINCH, resized)
old = termios.tcgetattr(0); tty.setraw(0)
out(b"\\x1b]0;S%d\\x07\\x1b[2J" % me); draw()
last = time.time()
while True:
    ready = select.select([0], [], [], 5 if kind == "idle" else 0.25)[0]
    # After a change of size Claude Code clears the screen and draws all of it; the helper waits for that.
    change = anew = winch; winch = False
    if ready:
        data = os.read(0, 65536)
        if not data: sys.exit(9)
        got.write(data); rest += data
        while rest:
            if rest.startswith(b"\\x1b[200~"):
                end = rest.find(b"\\x1b[201~")
                if end < 0: break
                pasted = rest[6:end].decode(); rest = rest[end + 6:]; change = True
            elif rest[0] == 0x18:
                if len(rest) < 2: break
                if rest[1] == 13 and (text or pasted):
                    with open(logs + "/new", "wb") as f: f.write((text if pasted is None else pasted).encode())
                    os.rename(logs + "/new", logs + "/sent%d" % sent); sent += 1; text, pasted = "", None
                rest = rest[2:]; change = True
            elif rest[0] == 0x15: text, pasted, rest, change = "", None, rest[1:], True
            elif rest[0] == 4:
                out(b"\\x1b]0;E%d\\x07" % me); termios.tcsetattr(0, termios.TCSADRAIN, old); os._exit(7)
            elif rest[0] == 0x1a:
                rest = rest[1:]; termios.tcsetattr(0, termios.TCSADRAIN, old); os.kill(me, signal.SIGSTOP); tty.setraw(0); change = True
            elif rest[0] < 32 and rest[0] != 10: rest = rest[1:]
            else:
                end = next((i for i, b in enumerate(rest) if b < 32 and b != 10), len(rest))
                # Keys of the person at the Mac are of the first syllables; they are written down, not shown.
                text += "".join(c for c in decoder.decode(rest[:end]) if not "\\uac00" <= c < "\\ub200"); rest = rest[end:]; change = True
    if kind != "idle" and time.time() - last > 0.25: tick += 1; change = True; last = time.time()
    if kind == "burst" and change and tick % 8 == 0: out(("한글 폭주 출력 %d " % tick * 4000 + "\\r\\n").encode())
    if change: draw(anew)
"""

# MARK: What a process holds

libproc = ctypes.CDLL("/usr/lib/libproc.dylib")


def held(pid):
    """Open descriptors, memory (what Activity Monitor shows) and seconds of CPU; None once it is gone."""
    table = ctypes.create_string_buffer(8 * 4096)
    size = libproc.proc_pidinfo(pid, 1, ctypes.c_uint64(0), table, len(table))
    usage = ctypes.create_string_buffer(512)
    if size <= 0 or libproc.proc_pid_rusage(pid, 0, usage):
        return None
    user, system, _, _, _, _, _, footprint = struct.unpack_from("8Q", usage, 16)
    return size // 8, footprint, (user + system) * 125 / 3 / 1e9


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return held(pid) is not None


def until(what, seconds=20.0):
    end = time.time() + seconds
    while time.time() < end:
        found = what()
        if found:
            return found
        time.sleep(0.02)
    return what()


# MARK: Results

lock = threading.Lock()
failures, counts, timings = [], {}, {}
began = time.time()
deadline = 0.0


def check(passed, name, note=""):
    with lock:
        entry = counts.setdefault(name, [0, 0])
        entry[0 if passed else 1] += 1
        if not passed:
            failures.append(dict(at=round(time.time() - began, 1), check=name, note=str(note)[:300]))
            print(f"FAIL {time.time() - began:.0f}s {name} {str(note)[:300]}", flush=True)
    return passed


def count(name, by=1):
    with lock:
        entry = counts.setdefault(name, [0, 0])
        entry[0] += by


def timed(name, milliseconds):
    with lock:
        timings.setdefault(name, []).append(milliseconds)


# MARK: Text

def syllables(rng, first, last, bytes_):
    return "".join(chr(rng.randrange(first, last)) for _ in range(max(1, bytes_ // 3)))


def keys(rng, bytes_):
    """What the person types: 가 to 뇿, told apart from a message in the log of what was read."""
    return syllables(rng, 0xAC00, 0xB200, bytes_)


def message(rng, bytes_, lines=False):
    out, size = [], 0
    while size < bytes_:
        word = syllables(rng, 0xB200, 0xD7A4, 3 * rng.randrange(1, 8)) if rng.random() < 0.9 else rng.choice(["ClangNotch", "a\\b", "2026-12-23", "\u1103\u1161\u1105\u1161\u11b7"])
        out.append(word + ("\n" if lines and rng.random() < 0.08 else " "))
        size += len(out[-1].encode())
    return re.sub(r" +(\n|$)", r"\1", "".join(out)).strip()


# MARK: Sessions

class App:
    """The one process that stands for ClangNotch."""

    def __init__(self):
        self.process = subprocess.Popen([driver], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=environment())
        self.waiting, self.next, self.lock = {}, 0, threading.Lock()
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.process.stdout:
            reply = json.loads(line)
            slot = self.waiting.pop(reply["id"])
            slot[1] = reply
            slot[0].set()

    def ask(self, what, pid, text=None, **more):
        with self.lock:
            self.next += 1
            slot = self.waiting[self.next] = [threading.Event(), {"outcome": "no answer", "ms": 0}]
            request = dict(id=self.next, do=what, pid=pid) | more
            if text is not None:
                file = base / "messages" / str(self.next)
                file.write_bytes(text.encode())
                request["file"] = str(file)
            self.process.stdin.write(json.dumps(request).encode() + b"\n")
            self.process.stdin.flush()
        slot[0].wait(120)
        if text is not None:
            file.unlink()
        return slot[1]


def environment(**more):
    return dict(HOME=str(home), ZDOTDIR=str(home), TERM="xterm-256color", LANG="ko_KR.UTF-8", USER="nobody", SHELL="/bin/zsh",
                PATH=f"{home}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", CLANGNOTCH_TERMINAL_DIR=str(terminal),
                CLANGNOTCH_TERMINAL_APP=str(driver), CLANGNOTCH_TERMINAL_ANY="1", SOAK_LOGS=str(logs)) | more


opening = threading.Lock()


class Session:
    """zsh in a terminal of its own, with `claude` typed into it."""

    def __init__(self, name, kind="tick"):
        self.name, self.paused, self.typed, self.sent, self.closed = name, False, [], 0, False
        self.tail = b""
        self.rng = random.Random(name)
        self.record_file = open(logs / f"{name}.outer", "wb", 0)
        with opening:  # a fork beside another thread's open terminal would hold that one too
            self.shell, self.fd = pty.fork()
            if not self.shell:
                os.closerange(3, 256)
                os.chdir(work)
                os.execve("/bin/zsh", ["zsh", "-i"], environment(SOAK_KIND=kind))
            fcntl.fcntl(self.fd, fcntl.F_SETFD, fcntl.FD_CLOEXEC)
        self.size(50, 100)
        threading.Thread(target=self.read, daemon=True).start()
        self.key("echo UP$((1+1))\r")
        until(lambda: b"UP2" in self.tail)
        self.key("claude\r")
        until(lambda: re.search(rb"\x1b\]0;S(\d+)\x07", self.tail), 30)
        self.claude = int(re.search(rb"\x1b\]0;S(\d+)\x07", self.tail)[1])
        self.folder = logs / str(self.claude)
        self.id = until(self.find)
        self.first = self.facts()

    def find(self):
        return next((Path(f).stem for f in glob.glob(f"{terminal}/*.rec") if f"\nkid={self.claude}\n" in Path(f).read_text()), None)

    def facts(self):
        try:
            return dict(line.split("=", 1) for line in (terminal / f"{self.id}.rec").read_text().splitlines())
        except (OSError, ValueError):
            return {}

    def pid(self, half):
        return int(self.facts().get(half, 0))

    def size(self, rows, columns):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    def read(self):
        while not self.closed:
            try:
                if self.paused:
                    time.sleep(0.05)
                elif select.select([self.fd], [], [], 0.1)[0]:
                    data = os.read(self.fd, 65536)
                    if not data:
                        return
                    self.record_file.write(data)
                    self.tail = (self.tail + data)[-300_000:]
            except (OSError, ValueError):
                return

    def key(self, data):
        data = data if isinstance(data, bytes) else data.encode()
        while data:
            data = data[os.write(self.fd, data[:512]):]

    def type(self, text):
        self.typed.append(text)
        self.key(text)

    def came(self):
        """The person's keys in the order `claude` read them; it also proves that every byte is whole UTF-8."""
        return "".join(c for c in (self.folder / "in").read_bytes().decode("utf-8", "strict") if "\uac00" <= c < "\ub200")

    def keys_came(self, name, seconds=30):
        want = "".join(self.typed)

        def there():
            try:
                return (self.folder / "in").stat().st_size >= len(want.encode()) and self.came() == want
            except UnicodeDecodeError:  # read in the middle of a character; one that stays so fails below
                return False
        passed = until(there, seconds)
        try:
            return check(passed, name, "" if passed else f"typed {len(want)}, read {len(self.came())}")
        except UnicodeDecodeError as error:
            return check(False, name, error)

    def send(self, text):
        """A message through the app's whole path; what `claude` took must be it, to the byte."""
        landed = self.folder / f"sent{self.sent}"
        reply = ios.ask("send", self.claude, text, landed=str(landed))
        if landed.exists():
            self.sent += 1
            check(landed.read_bytes() == text.encode(), "message: bytes equal", f"{self.name} {len(text.encode())}")
            count("message bytes", len(text.encode()))
        else:
            check(reply["outcome"] != "sent", "message: never said to be sent when it wasn't", reply)
        return reply

    def deliver(self, text, name):
        """As a person would: once more after a refusal, or after taking back what was left in the box. How
        often that was needed is counted by itself; bytes that changed fail in `send`."""
        end = time.time() + 60
        attempt = 0
        while True:
            reply = self.send(text)
            attempt += 1
            if reply["outcome"] == "sent":
                break
            why = " ".join(filter(None, (reply["outcome"], reply.get("reason"), reply.get("refusal"), re.sub(r"^\d+/\d+ ", "", reply.get("stop") or ""))))
            count(f"again after: {why}")
            if time.time() > end:
                break
            time.sleep(0.5)
            if reply["outcome"] in ("typed", "unknown"):
                self.key(b"\x15")
                time.sleep(2.2)
        count(f"{name}, at the first attempt", attempt == 1)
        check(reply["outcome"] == "sent", name, reply)
        return reply

    def screen_equal(self, name):
        """Every byte `claude` wrote came to the terminal, and nothing else."""
        self.record_file.flush()
        want = (self.folder / "out").read_bytes()
        got = (logs / f"{self.name}.outer").read_bytes()
        got = got[got.index(b"\x1b]0;S%d\x07" % self.claude):]
        same = got[:len(want)] == want
        count("output bytes compared", len(want))
        where = next((i for i in range(0, len(want), 4096) if got[i:i + 4096] != want[i:i + 4096]), 0) if not same else 0
        check(same, name, f"{self.name} from {where} of {len(want)}, {len(got)} came")

    def whole(self):
        """The same halves from beginning to end: none was lost on the way."""
        now = self.facts()
        check((now.get("owner"), now.get("side")) == (self.first["owner"], self.first["side"]), "undisturbed: the same helper to the end", self.name)

    def quit(self):
        owner, side = self.pid("owner"), self.pid("side")
        self.key(b"\x04")
        gone = until(lambda: not any(map(alive, (self.claude, owner, side))) and not glob.glob(f"{terminal}/{self.id}*"), 20)
        check(gone, "ended: processes, record and socket gone", f"{self.name} {[alive(p) for p in (self.claude, owner, side)]} {glob.glob(f'{terminal}/{self.id}*')}")

    def close(self):
        self.closed = True
        time.sleep(0.15)
        try:
            os.close(self.fd)
        except OSError:
            pass
        if not until(lambda: os.waitpid(self.shell, os.WNOHANG)[0], 5):
            os.kill(self.shell, signal.SIGKILL)
            os.waitpid(self.shell, 0)


def going(margin=0.0):
    return time.time() < deadline - margin


def rest(seconds):
    time.sleep(max(0, min(seconds, deadline - time.time())))


# MARK: What each session goes through

SIZES = [(60, False), (900, True), (3_000, True), (12_000, False), (30_000, True), (60_000, True), (66_000, False)]


def quiet(s):
    """No keys while a message goes in: every one arrives. Long keys in between."""
    turn = 0
    while going(30):
        size, lines = SIZES[turn % len(SIZES)]
        reply = s.deliver(message(s.rng, size, lines), "quiet: message sent")
        timed(f"message {size} B", reply["ms"])
        s.type(keys(s.rng, [300, 4_000, 64_000][turn % 3]))
        s.keys_came("quiet: long Korean keys, bytes equal")
        if turn % 5 == 0:
            # The most a single write takes.
            text = keys(s.rng, 256 << 10)
            reply = ios.ask("raw", s.claude, text)
            if check(reply["outcome"] == "wrote", "quiet: a write of 262,143 bytes goes in", reply):
                s.typed.append(text)
                s.keys_came("quiet: 262,143 bytes equal")
        turn += 1
        rest(3)


def busy(s):
    """Someone types on the Mac all the while: a message arrives whole or not at all."""
    done = threading.Event()

    def typing():
        while not done.is_set():
            for _ in range(s.rng.randrange(3, 30)):
                s.type(keys(s.rng, 3 * s.rng.randrange(1, 4)))
                time.sleep(s.rng.uniform(0.03, 0.25))
            done.wait(s.rng.uniform(1, 6))

    typist = threading.Thread(target=typing)
    typist.start()
    rng = random.Random("busy")
    while going(40):
        reply = s.send(message(rng, rng.choice([60, 900, 3_000]), True))
        count(f"busy: {reply['outcome']} {reply.get('reason', '')}".strip())
        if reply["outcome"] in ("typed", "unknown"):
            time.sleep(0.5)
            s.key(b"\x15")
            time.sleep(0.5)
        time.sleep(rng.uniform(0.3, 2))
    done.set()
    typist.join()
    s.keys_came("busy: every key arrives, in order")


def flood(s):
    """The terminal stops reading for a while, as with ctrl-S: the app is still answered."""
    while going(45):
        s.paused = True
        stop = time.time() + 20
        while time.time() < stop:
            reply = ios.ask("look", s.claude)
            check(reply["outcome"] in ("whole", "partial"), "flood: the app is answered while the terminal is stuck", reply)
            timed("answer, terminal stuck", reply["ms"])
            time.sleep(1)
        s.paused = False
        rest(20)


def owner_loss(s):
    """The launcher takes over at most 20 times."""
    lost = 0
    while going(40) and lost < 18:
        rest(45)
        owner = s.pid("owner")
        start = time.time()
        os.kill(owner, signal.SIGKILL)
        back = until(lambda: s.pid("owner") not in (0, owner) and not s.facts().get("end"), 30)
        lost += 1
        if not check(back and alive(s.claude), "owner killed: the same claude, taken over", s.facts()):
            return
        timed("owner taken over", (time.time() - start) * 1000)
        time.sleep(1)
        s.type(keys(s.rng, 6_000))
        s.keys_came("owner killed: keys go on, bytes equal")
        time.sleep(0.5)
        s.deliver(message(s.rng, 3_000, True), "owner killed: messages go on")


def side_loss(s):
    while going(75):
        side = s.pid("side")
        start = time.time()
        os.kill(side, signal.SIGKILL)
        s.type(keys(s.rng, 6_000))
        s.keys_came("side killed: keys don't notice")
        check(until(lambda: s.pid("side") not in (0, side), 70), "side killed: another comes", s.facts())
        timed("side replaced", (time.time() - start) * 1000)
        time.sleep(2.5)
        s.deliver(message(s.rng, 900, True), "side killed: messages go on")
        rest(5)


def churn(s):
    """Clients that come and go, some in the middle of a write, some that never read, some not trusted."""
    path = str(terminal / f"{s.id}.sock")
    turn = 0
    while going(20):
        turn += 1
        seen = subprocess.run([driver, "look", str(s.claude)], capture_output=True, text=True, env=environment()).stdout.strip()
        check(seen == "seen", "churn: a new client is answered", seen)
        for _ in range(3):
            stranger = socket.socket(socket.AF_UNIX)
            stranger.settimeout(15)
            try:
                stranger.connect(path)
                stranger.sendall(b"SCREEN\n")
                check(stranger.recv(100) == b"", "churn: a stranger gets nothing")
            except (BrokenPipeError, ConnectionResetError):
                count("churn: a stranger gets nothing")
            except OSError as error:
                check(False, "churn: a stranger gets nothing", error)
            stranger.close()
        if turn % 10 == 0:
            text = keys(s.rng, 30)
            time.sleep(2.2)
            client = subprocess.Popen([driver, "hold", str(s.claude), text], stdout=subprocess.PIPE, text=True, env=environment())
            answer = client.stdout.readline().strip()
            client.kill()
            client.wait()
            client.stdout.close()
            if check(answer == "wrote", "churn: a client writes, then dies", answer):
                s.typed.append(text)
            start = time.time()
            s.type(keys(s.rng, 30))
            s.keys_came("churn: the keyboard comes back", 5)
            timed("keyboard back after a client died", (time.time() - start) * 1000)
        time.sleep(0.1)


def reshaped(s):
    """ctrl-Z and fg, and a window that changes size."""
    turn = 0
    while going(25):
        turn += 1
        for _ in range(8):
            s.size(s.rng.randrange(20, 70), s.rng.randrange(60, 200))
            time.sleep(s.rng.uniform(0.01, 0.6))
        s.size(50, 100)
        s.tail = b""
        s.key(b"\x1a")
        if not check(until(lambda: b"suspended" in s.tail), "ctrl-Z gives the shell back", s.tail[-200:]):
            return
        time.sleep(0.5)
        s.key("fg\r")
        check(until(lambda: "작업 중".encode() in s.tail.split(b"suspended")[-1]), "fg goes on")
        time.sleep(1)
        s.type(keys(s.rng, 3_000))
        s.keys_came("ctrl-Z, fg and sizes: keys go on, bytes equal")
        time.sleep(0.5)
        if turn % 3 == 0:
            s.deliver(message(s.rng, 900, True), "ctrl-Z, fg and sizes: messages go on")
        rest(5)


def idle(s):
    """Nothing in or out until the end."""
    rest(max(0, deadline - time.time() - 20))
    s.deliver(message(s.rng, 3_000, True), "idle: a message goes in after all that time")
    s.type(keys(s.rng, 6_000))
    s.keys_came("idle: so do keys")


def cycles():
    """Sessions that begin and end: nothing stays behind."""
    turn = 0
    while going(35):
        how = ["ctrl-D", "terminal closed", "claude killed", "helper told to end"][turn % 4]
        turn += 1
        s = Session("cycle", "tick")
        owner, side = s.pid("owner"), s.pid("side")
        time.sleep(0.3)
        if how == "ctrl-D":
            s.key(b"\x04")
        elif how == "terminal closed":
            s.close()
        elif how == "claude killed":
            os.kill(s.claude, signal.SIGKILL)
            if check(until(lambda: b"Resume the conversation?" in s.tail), "claude killed: the shell asks", s.tail[-200:]):
                time.sleep(0.2)
                s.key("n\r")
        else:
            os.kill(owner, signal.SIGTERM)
        gone = until(lambda: not any(map(alive, (s.claude, owner, side))) and not glob.glob(f"{terminal}/{s.id}*"), 25)
        check(gone, f"{how}: processes, record and socket gone", f"{[alive(p) for p in (s.claude, owner, side)]} {glob.glob(f'{terminal}/{s.id}*')}")
        if how != "terminal closed":
            s.close()
        s.record_file.close()
        rest(1)


# MARK: The run

def measure(sessions, stop):
    with open(base / "metrics.csv", "w") as file:
        table = csv.writer(file)
        table.writerow(["second", "session", "part", "pid", "descriptors", "footprint", "cpu", "load"])
        while not stop.is_set():
            at, load = round(time.time() - began, 1), round(os.getloadavg()[0], 1)
            for s in sessions:
                for half in ("owner", "side"):
                    pid = s.pid(half)
                    now = held(pid) if pid else None
                    if now:
                        table.writerow([at, s.name, half, pid, *now, load])
            now = held(ios.process.pid)
            if now:
                table.writerow([at, "app stand-in", "driver", ios.process.pid, *now, load])
            file.flush()
            stop.wait(5)


def trends():
    """Each process that lived three minutes: its first minute left out, where it began, ended and peaked."""
    lives = {}
    for row in csv.DictReader(open(base / "metrics.csv")):
        lives.setdefault((row["session"], row["part"], row["pid"]), []).append(row)
    out = []
    for (name, part, pid), rows in lives.items():
        start = float(rows[0]["second"])
        rows = [r for r in rows if float(r["second"]) >= start + 60]
        if len(rows) < 3 or float(rows[-1]["second"]) - start < 180:
            continue
        x, y = [float(r["second"]) for r in rows], [int(r["footprint"]) / 1024 for r in rows]
        mx, my = sum(x) / len(x), sum(y) / len(y)
        slope = sum((a - mx) * (b - my) for a, b in zip(x, y)) / sum((a - mx) ** 2 for a in x)
        fds = [int(r["descriptors"]) for r in rows]
        out.append(dict(session=name, part=part, minutes=round((float(rows[-1]["second"]) - start) / 60, 1), fd_first=fds[0], fd_last=fds[-1],
                        fd_most=max(fds), kb_first=round(y[0]), kb_last=round(y[-1]), kb_most=round(max(y)), kb_per_hour=round(slope * 3600),
                        cpu_seconds=round(float(rows[-1]["cpu"]), 2)))
    return out


def setup():
    for folder in (terminal, work, app, logs, base / "messages", home / ".local/bin", home / ".claude/sessions", home / ".claude/projects/p",
                   home / "Library/Application Support/ClangNotch"):
        folder.mkdir(parents=True)
    terminal.chmod(0o700)
    (home / "Library/Application Support/ClangNotch/Terminal").symlink_to(terminal)
    claude = home / ".local/bin/claude"
    claude.write_text(CLAUDE)
    claude.chmod(0o755)
    helper = subprocess.Popen(["sh", root / "TerminalHelper/build.sh", built, "-DTESTING", '-DTEAM_ID="X"'])
    sources = ["Core/Terminal/TerminalHelper.swift", "Core/Terminal/TerminalDiagnostics.swift", "Core/Terminal/TerminalLink.swift",
               "Core/Terminal/HelperPrompt.swift", "Core/Mobile/PromptText.swift", "Core/Mobile/ClaudePromptTyper.swift",
               "Core/Mobile/MobileWire.swift", "Core/Helpers/ProcessArguments.swift", "Shared/Hooks/HookSocket.swift", "Shared/Gemini/AgyProgram.swift"]
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library", "-D", "TESTING", *[root / "ClangNotch" / s for s in sources],
                    root / "tests/TerminalHelperSoak.swift", "-o", driver], check=True)
    if helper.wait():
        sys.exit("the helper does not build")
    (home / ".zshrc").write_text("PROMPT='> '\n")
    done = subprocess.run([driver, "sync", built, app, home / ".zshrc"], capture_output=True, text=True, env=environment()).stdout.strip()
    if done != "done":
        sys.exit(f"not set up: {done}")


def crashes():
    return set(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/ClangNotchTerminalHelper*")))


def guarded(body, *arguments):
    try:
        body(*arguments)
    except Exception:
        check(False, f"the soak itself: {body.__name__}", traceback.format_exc()[-280:])


before = crashes()
left = []
setup()
ios = App()
try:
    plan = [("quiet", quiet, "tick"), ("busy", busy, "tick"), ("flood", flood, "burst"), ("owner loss", owner_loss, "tick"),
            ("side loss", side_loss, "tick"), ("churn", churn, "tick"), ("reshaped", reshaped, "tick"), ("idle", idle, "idle")]
    sessions = {name: Session(name.replace(" ", "-"), kind) for name, _, kind in plan}
    began = time.time()
    deadline = began + options.minutes * 60
    stop = threading.Event()
    meter = threading.Thread(target=measure, args=(list(sessions.values()), stop))
    meter.start()
    workers = [threading.Thread(target=guarded, args=(body, sessions[name])) for name, body, _ in plan] + [threading.Thread(target=guarded, args=(cycles,))]
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
    time.sleep(3)
    ran = time.time() - began
    stop.set()
    meter.join()
    for name in ("quiet", "busy", "flood", "idle", "churn"):
        sessions[name].whole()
    quitting = [threading.Thread(target=guarded, args=(s.quit,)) for s in sessions.values()]
    for thread in quitting:
        thread.start()
    for thread in quitting:
        thread.join()
    time.sleep(1)
    for name in ("quiet", "busy", "flood", "side loss", "churn", "idle"):
        guarded(sessions[name].screen_equal, "output: every byte came, none besides")
    for s in sessions.values():
        s.close()
    check(not glob.glob(f"{terminal}/*.rec") + glob.glob(f"{terminal}/*.sock"), "at the end: no record or socket", os.listdir(terminal))
    events = {}
    for file in glob.glob(f"{terminal}/diagnostics.jsonl*"):
        for line in Path(file).read_text().splitlines():
            event = json.loads(line)["event"]
            events[event] = events.get(event, 0) + 1
    check(crashes() == before, "no crash report of the helper", crashes() - before)
finally:
    ios.process.kill()
    left = [int(p) for p in subprocess.run(["pgrep", "-f", str(base) + "/"], capture_output=True, text=True).stdout.split() if int(p) != os.getpid()]
    names = [subprocess.run(["ps", "-o", "command=", "-p", str(p)], capture_output=True, text=True).stdout.strip()[-160:] for p in left]
    for pid in left:
        os.kill(pid, signal.SIGKILL)
check(not left, "at the end: no process is left", names)

summary = {name: dict(times=len(v), median=round(sorted(v)[len(v) // 2], 1), most=round(max(v), 1)) for name, v in timings.items()}
result = dict(minutes=round(ran / 60, 2), sessions=len(sessions), session_minutes=round(ran / 60 * len(sessions), 1), counts=counts,
              failures=failures, milliseconds=summary, trends=trends(), helper_events=events, load=os.getloadavg())
(base / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=1))
print(json.dumps(result, ensure_ascii=False, indent=1))
print("Terminal helper soak: " + ("passed" if not failures else f"{len(failures)} failed"))
sys.exit(bool(failures))
