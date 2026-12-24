// ClangNotchTerminalHelper <claude or agy> [args…]: owns the program's PTY and passes bytes. It reads no screen, opens
// no socket and allocates nothing; the side process does the rest and may die without harm.
#include "common.h"

static struct termios outer, raw;
static int tt = -1, wake[2] = {-1, -1};
static void onSignal(int s) {
    int e = errno;
    uint8_t c = s;
    (void)!write(wake[1], &c, 1);
    errno = e;
}
// Never waits for output to be shown: a terminal that stopped reading would hold this process.
static void giveBack(void) { tcsetattr(tt, TCSANOW, &outer); }
static void onCrash(int s) {
    giveBack();
    signal(s, SIG_DFL);
    raise(s);
}
static void run(char **av) {
    execv(av[1], av + 1);
    int e = errno;
    fprintf(stderr, "%s: %s\n", av[1], strerror(e));
    _exit(e == ENOENT ? 127 : 126);
}
static bool among(const char *word, const char *const *words) {
    for (; *words; words++)
        if (!strcmp(word, *words)) return true;
    return false;
}
/// `--flag=value` counts as the flag. Go's flags take one dash or two.
static bool agyPlain(int ac, char **av) {
    static const char *const commands[] = {"acp", "agent", "agents", "agentview", "changelog", "conversations", "help",
        "install", "login", "logout", "mcp", "mic-serve", "models", "plugin", "plugins", "remote-control", "server", "update",
        "usage", NULL};
    static const char *const flags[] = {"p", "print", "prompt", "input-format", "hub", "version", "h", "help", NULL};
    if (ac > 2 && among(av[2], commands)) return true;
    for (int i = 2; i < ac && strcmp(av[i], "--"); i++) {
        if (av[i][0] != '-') continue;
        char name[32];
        const char *from = av[i] + (av[i][1] == '-' ? 2 : 1);
        size_t n = strcspn(from, "=");
        if (n >= sizeof name) continue;
        memcpy(name, from, n);
        name[n] = 0;
        if (among(name, flags)) return true;
    }
    return false;
}
static bool plain(int ac, char **av) {
    if (!isatty(0) || !isatty(1)) return true;
    if (getenv("SSH_CONNECTION") || getenv("TMUX") || getenv("STY")) return true;
    if (isAgy(av[1])) return agyPlain(ac, av);
    // `claude mcp list` and the like are over at once.
    static const char *const commands[] = {"accept-program", "agents", "attach", "auth", "auto-mode", "config", "doctor",
        "gateway", "import", "install", "kill", "logs", "mcp", "plugin", "plugins", "purge", "respawn", "rm", "setup-token",
        "stop", "ultrareview", "update", "upgrade", NULL};
    if (ac > 2 && among(av[2], commands)) return true;
    for (int i = 2; i < ac && strcmp(av[i], "--"); i++)
        if (!strcmp(av[i], "-p") || !strcmp(av[i], "--print") || !strcmp(av[i], "-v") || !strcmp(av[i], "--version") ||
            !strcmp(av[i], "-h") || !strcmp(av[i], "--help"))
            return true;
    return false;
}

BUF(toKid, 1 << 20);
BUF(held, 1 << 20);
BUF(toTerm, 1 << 18);
BUF(toSide, 1 << 20);
BUF(fromSide, 1 << 19);
static int m = -1, side = -1;
static pid_t kid, sidePid;
static double born, sideSince;
static bool gap;
static int sides, sideEnd;
static char self[PROC_PIDPATHINFO_MAXSIZE], nonce[17], **program;
static int programCount;

/// Only what a terminal sends by itself, which no key does: its focus, the pointer moving with no button
/// down, and its answers to the program's questions. A cursor position is left out: F3 looks the same.
static bool isReport(const uint8_t *b, size_t n) {
    for (size_t i = 0; i < n;) {
        if (n - i < 3 || b[i] != 0x1B) return false;
        uint8_t kind = b[i + 1];
        i += 2;
        if (kind == 'P' || kind == '_' || kind == ']') { // up to ESC \, or for `]` a bell
            while (i < n && b[i] >= 0x20) i++;
            if (i < n && b[i] == 7 && kind == ']')
                i++;
            else if (n - i >= 2 && b[i] == 0x1B && b[i + 1] == '\\')
                i += 2;
            else
                return false;
            continue;
        }
        if (kind != '[') return false;
        const uint8_t *p = b + i;
        size_t len = 0;
        while (i + len < n && p[len] >= 0x20 && p[len] <= 0x3F) len++;
        if (i + len == n) return false;
        uint8_t end = p[len];
        i += len + 1;
        if (!len) {
            if (end != 'I' && end != 'O') return false;
        } else if (p[0] == '<') {
            int button = 0, parts = 1;
            for (size_t k = 1; k < len; k++)
                if (p[k] == ';')
                    parts++;
                else if (p[k] < '0' || p[k] > '9')
                    return false;
                else if (parts == 1 && button < 1000)
                    button = button * 10 + p[k] - '0';
            // 4, 8 and 16 are the modifier keys.
            if (end != 'M' || parts != 3 || (button & ~28) != 35) return false;
        } else if (p[0] == '?') {
            if (end != 'c' && end != 'n' && end != 'u' && !(end == 'y' && p[len - 1] == '$')) return false;
        } else if (!(p[0] == '>' && end == 'c') && end != 't')
            return false;
    }
    return true;
}

/// Its own session: closing the terminal or stopping this process doesn't reach it.
static void startSide(void) {
    int s[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, s)) return;
    char a[5][32];
    snprintf(a[0], 32, "%d", kid);
    snprintf(a[1], 32, "%.6f", born);
    snprintf(a[2], 32, "%d", getpid());
    snprintf(a[3], 32, "%d", getppid());
    snprintf(a[4], 32, "%d:%d", sides, sideEnd);
    sidePid = fork();
    if (!sidePid) {
        setsid();
        int link = fcntl(s[1], F_DUPFD, 20), master = fcntl(m, F_DUPFD, 20), null = open("/dev/null", O_RDWR);
        for (int i = 0; i < 3; i++) dup2(null, i);
        dup2(link, 3);
        dup2(master, 4);
        for (int i = 5; i < 64; i++) close(i);
        for (int i = 1; i < 32; i++) signal(i, SIG_DFL);
        char *v[256] = {self, "--side", a[0], a[1], a[2], a[3], nonce, a[4]};
        int n = 8;
        for (int i = 0; i < programCount && n < 255; i++) v[n++] = program[i];
        execv(self, v);
        _exit(127);
    }
    close(s[1]);
    if (sidePid < 0) {
        close(s[0]);
        return;
    }
    side = s[0];
    sides++;
    sideSince = now();
    nonblocking(side);
    int size = 1 << 18;
    setsockopt(side, SOL_SOCKET, SO_SNDBUF, &size, sizeof size);
    clear(&toSide);
    clear(&fromSide);
    gap = false;
}

static int own(bool child, uint64_t seq, struct winsize ws) {
    raw = outer;
    cfmakeraw(&raw);
    tcsetattr(tt, TCSANOW, &raw);
    struct sigaction sg = {.sa_handler = onSignal, .sa_flags = SA_RESTART};
    int sigs[] = {SIGWINCH, SIGCHLD, SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGCONT};
    for (size_t i = 0; i < sizeof sigs / sizeof *sigs; i++) sigaction(sigs[i], &sg, NULL);
    int bad[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP};
    for (size_t i = 0; i < 6; i++) signal(bad[i], onCrash);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTTOU, SIG_IGN);

    bool gone = false, exited = false, termOpen = true, asked = false;
    int status = 0;
    double deadline = 0, resumed = 0, lastKey = 0, lastOutput = 0, holdUntil = 0, holdFrom = 0, wiggled = 0, sideAgain = 0, sidePause = 1;
    static uint8_t buf[65536];
#define RESIZE()                                                                                                                 \
    do {                                                                                                                         \
        ioctl(m, TIOCSWINSZ, &ws);                                                                                               \
        uint16_t z[2] = {ws.ws_row, ws.ws_col};                                                                                  \
        if (side >= 0) frame(&toSide, 'Z', z, 4);                                                                                \
    } while (0)
// A size change and back makes the program draw everything again. The width: Claude Code draws nothing
// when the window only grows taller.
#define REDRAW()                                                                                                                 \
    do {                                                                                                                         \
        struct winsize w = ws;                                                                                                   \
        if (w.ws_col > 1) w.ws_col--;                                                                                            \
        ioctl(m, TIOCSWINSZ, &w);                                                                                                \
        wiggled = now();                                                                                                         \
    } while (0)
#define SIDE_LATER()                                                                                                             \
    do {                                                                                                                         \
        sideAgain = now() + sidePause;                                                                                           \
        sidePause = sidePause < 60 ? sidePause * 2 : 60;                                                                         \
    } while (0)
    if (child) {
        startSide();
        if (side < 0) SIDE_LATER();
        RESIZE();
    } else {
        uint16_t z[2] = {ws.ws_row, ws.ws_col};
        frame(&toSide, 'Z', z, 4);
        REDRAW();
    }
    while (true) {
        double t = now();
        if (exited && (!left(&toTerm) || t > deadline + 5) && (gone || t > deadline)) break;
        if (!termOpen && deadline && t > deadline) break;
        if (resumed) { // the shell sets the terminal its own way around `fg`
            struct termios o;
            if (!tcgetattr(tt, &o) && (o.c_lflag & ICANON)) tcsetattr(tt, TCSANOW, &raw);
            if (t - resumed > 0.3) {
                resumed = 0;
                REDRAW();
            }
        }
        // A program too busy to look in between would see no change at all.
        double unwiggle = wiggled ? wiggled + (lastOutput > wiggled ? 0.06 : 1) : 0;
        if (wiggled && t > unwiggle) {
            wiggled = 0;
            ioctl(m, TIOCSWINSZ, &ws);
        }
        if (holdUntil && t >= holdUntil) {
            holdUntil = 0;
            if (left(&held)) {
                bool isKey = !isReport(head(&held), left(&held));
                add(&toKid, head(&held), left(&held));
                clear(&held);
                if (isKey) {
                    seq++;
                    lastKey = t;
                    if (side >= 0) frame(&toSide, 'K', &seq, 8);
                }
            }
        }
        if (side < 0 && sideAgain && t >= sideAgain && !exited) {
            sideAgain = 0;
            startSide();
            if (side >= 0) {
                frame(&toSide, 'G', NULL, 0);
                frame(&toSide, 'K', &seq, 8);
                RESIZE();
                REDRAW();
            } else
                SIDE_LATER();
        }
        if (!child && !exited) {
            if (startOf(kid) != born) {
                exited = true;
                deadline = t + 0.3;
            } else if (isStopped(kid))
                kill(-kid, SIGCONT);
        }

        struct pollfd f[4] = {
            {termOpen && !resumed && room(&toKid) > left(&held) + sizeof buf && room(&held) > sizeof buf ? tt : -1,
                POLLIN | (left(&toTerm) ? POLLOUT : 0)},
            {gone ? -1 : m, (left(&toTerm) < 1 << 17 ? POLLIN : 0) | (left(&toKid) ? POLLOUT : 0)}, {wake[0], POLLIN},
            {side, POLLIN | (left(&toSide) ? POLLOUT : 0)}};
        if (f[0].fd < 0 && termOpen && left(&toTerm)) f[0] = (struct pollfd){tt, POLLOUT};
        double wait = -1;
#define BY(x)                                                                                                                    \
    do {                                                                                                                         \
        double d = (x) - t;                                                                                                      \
        if (d < 0) d = 0;                                                                                                        \
        if (wait < 0 || d < wait) wait = d;                                                                                      \
    } while (0)
        if (exited || deadline || resumed) BY(t + 0.05);
        if (wiggled) BY(unwiggle + 0.001);
        if (holdUntil) BY(holdUntil);
        if (sideAgain) BY(sideAgain);
        if (!child) BY(t + 1);
        if (poll(f, 4, wait < 0 ? -1 : (int)(wait * 1000) + 1) < 0) {
            if (errno != EINTR) break;
            for (int i = 0; i < 4; i++) f[i].revents = 0;
        }

        if (f[2].revents) {
            uint8_t c;
            while (read(wake[0], &c, 1) == 1) {
                if (c == SIGWINCH || c == SIGCONT) {
                    if (c == SIGCONT) resumed = now();
                    if (!ioctl(tt, TIOCGWINSZ, &ws)) RESIZE();
                } else if (c == SIGCHLD) {
                    int st;
                    while (child && waitpid(kid, &st, WNOHANG | WUNTRACED) == kid) {
                        if (WIFSTOPPED(st)) {
                            drain(tt, &toTerm);
                            giveBack();
                            // Both may have been stopped and continued from outside meanwhile: stopping now would last.
                            if (isStopped(kid)) kill(0, SIGSTOP); // with the script that waits for this
                            tcsetattr(tt, TCSANOW, &raw);
                            kill(-kid, SIGCONT);
                        } else {
                            exited = true;
                            status = st;
                            deadline = now() + 0.3;
                            clear(&toKid);
                            clear(&held);
                        }
                    }
                    if (sidePid > 0 && waitpid(sidePid, &st, WNOHANG) == sidePid) {
                        sidePid = 0;
                        sideEnd = st;
                    }
                } else if (!exited) {
                    kill(-kid, c);
                    asked = true;
                    if (c == SIGHUP || c == SIGTERM) {
                        termOpen = c != SIGHUP;
                        deadline = now() + 10;
                    }
                }
            }
        }
        struct termios mode;
        if (f[0].revents & POLLIN && !tcgetattr(tt, &mode) && (mode.c_lflag & ICANON)) resumed = now();
        if (f[0].revents & (POLLIN | POLLHUP | POLLNVAL) && !resumed) {
            ssize_t k = read(tt, buf, sizeof buf);
            if (k > 0 && !exited) {
                if (holdUntil)
                    add(&held, buf, k);
                else {
                    add(&toKid, buf, k);
                    if (!isReport(buf, k)) {
                        seq++;
                        lastKey = now();
                        if (side >= 0) frame(&toSide, 'K', &seq, 8);
                    }
                }
            } else if (k == 0 || (k < 0 && errno != EAGAIN && errno != EINTR)) {
                termOpen = false;
                if (!exited) {
                    kill(-kid, SIGHUP);
                    deadline = now() + 10;
                }
            }
        }
        if (f[1].revents & (POLLIN | POLLHUP)) {
            ssize_t k = read(m, buf, sizeof buf);
            if (k > 0) lastOutput = now();
            if (k > 0) {
                if (termOpen) add(&toTerm, buf, k);
                // A side that can't keep up misses some; the terminal never waits for it.
                if (side >= 0) {
                    if (gap && left(&toSide) < 1 << 16) gap = !frame(&toSide, 'G', NULL, 0);
                    if (!gap && (room(&toSide) < (1 << 16) + (size_t)k || !frame(&toSide, 'O', buf, k))) gap = true;
                }
            } else if (k == 0 || (errno != EAGAIN && errno != EINTR)) {
                gone = true;
                if (!child && !exited) {
                    exited = true;
                    deadline = now() + 0.3;
                }
            }
        }
        if (f[3].revents & (POLLIN | POLLHUP)) {
            ssize_t k = room(&fromSide) >= sizeof buf ? read(side, buf, sizeof buf) : -2;
            bool drop = k == 0 || (k == -1 && errno != EAGAIN && errno != EINTR);
            if (k > 0) add(&fromSide, buf, k);
            while (!drop && left(&fromSide) >= sizeof(Frame)) {
                Frame h;
                memcpy(&h, head(&fromSide), sizeof h);
                if (h.len > WRITE_MAX + sizeof(WriteHead)) {
                    drop = true;
                    break;
                }
                if (left(&fromSide) < sizeof h + h.len) break;
                uint8_t *p = head(&fromSide) + sizeof h;
                if (h.type == 'W' && h.len > sizeof(WriteHead)) {
                    WriteHead w;
                    memcpy(&w, p, sizeof w);
                    struct termios o;
                    size_t n = h.len - sizeof w;
                    Answer a = {w.id,
                        exited || gone                             ? ENDED
                        : tcgetattr(m, &o) || (o.c_lflag & ICANON) ? COOKED
                        : tcgetpgrp(m) != getpgid(kid)             ? FRONT
                        : left(&toKid)                             ? TYPING
                        : w.seq != seq                             ? CHANGED
                        : !holdUntil && now() - lastKey < (lastOutput < lastKey ? 2 : 0.25) ? RECENT // not yet on the screen
                        : room(&toKid) < n + left(&held)           ? FULL
                                                                   : WROTE,
                        0};
                    // The keyboard waits, briefly, until what was written is looked at and submitted.
                    if (a.code == WROTE) {
                        add(&toKid, p + sizeof w, n);
                        seq++;
                        double until = now() + (w.hold ? (w.hold > 2000 ? 2000 : w.hold) / 1000.0 : 0.03);
                        if (!holdUntil) holdFrom = now();
                        if (until > holdFrom + 6) until = holdFrom + 6;
                        if (w.hold || holdUntil) holdUntil = until;
                    }
                    a.seq = seq;
                    frame(&toSide, 'A', &a, sizeof a);
                } else if (h.type == 'U') {
                    if (holdUntil) holdUntil = now();
                } else if (h.type == 'R') {
                    if (!wiggled && !exited) REDRAW();
                }
                took(&fromSide, sizeof h + h.len);
            }
            if (drop) {
                close(side);
                side = -1;
                if (holdUntil) holdUntil = now();
                if (now() - sideSince >= 30) sidePause = 1;
                SIDE_LATER();
            }
        }
        if (left(&toKid) && !gone && drain(m, &toKid)) clear(&toKid);
        if (left(&toTerm) && (!termOpen || drain(tt, &toTerm))) clear(&toTerm);
        if (side >= 0 && left(&toSide)) drain(side, &toSide);
    }
    // Told how it ended: anything else means this process was lost.
    if (side >= 0) {
        int32_t end[2] = {status, termOpen && !asked};
        fcntl(side, F_SETFL, 0);
        struct timeval w = {1, 0};
        setsockopt(side, SOL_SOCKET, SO_SNDTIMEO, &w, sizeof w);
        clear(&fromSide);
        frame(&toSide, 'B', end, 8);
        drain(side, &toSide);
    }
    if (termOpen && exited && WIFSIGNALED(status)) {
        dprintf(tt, "\x1b[?1049l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?1004l\x1b[?2004l\x1b[?2026l\x1b[<9u\x1b[?"
                    "25h\x1b[0m\r\n");
    }
    tcflush(tt, TCIFLUSH);
    giveBack();
    if (!exited) return 129;
    if (WIFSIGNALED(status)) {
        signal(WTERMSIG(status), SIG_DFL);
        struct rlimit z = {0, 0};
        setrlimit(RLIMIT_CORE, &z);
        raise(WTERMSIG(status));
    }
    return WEXITSTATUS(status);
}

/// Its own open of the terminal: nonblocking there doesn't change the shell's.
static bool openTerminal(struct winsize *ws) {
    char *name = ttyname(0);
    if (!name || (tt = open(name, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)) < 0) return false;
    if (tcgetattr(tt, &outer) || ioctl(tt, TIOCGWINSZ, ws) || pipe(wake)) return false;
    if (!ws->ws_row || !ws->ws_col) {
        ws->ws_row = 24;
        ws->ws_col = 80;
    }
    nonblocking(wake[0]);
    nonblocking(wake[1]);
    return true;
}

/// Takes over a program whose owner was lost, from its side process.
static int attach(const char *path) {
    struct winsize ws;
    struct sockaddr_un sa = {.sun_family = AF_UNIX};
    if (!openTerminal(&ws) || strlen(path) >= sizeof sa.sun_path) return 1;
    sane(&outer);
    strcpy(sa.sun_path, path);
    side = socket(AF_UNIX, SOCK_STREAM, 0);
    struct timeval w = {3, 0};
    setsockopt(side, SOL_SOCKET, SO_RCVTIMEO, &w, sizeof w);
    char line[256];
    size_t n = 0;
    int wire;
    if (connect(side, (void *)&sa, sizeof sa)) return 1;
    while (n < 255 && read(side, line + n, 1) == 1 && line[n] != '\n') n++;
    line[n] = 0;
    if (sscanf(line, "HELLO %d ", &wire) != 1 || wire != WIRE) return 1;
    if (write(side, "ATTACH\n", 7) != 7) return 1;
    Handover h;
    struct iovec io = {&h, sizeof h};
    union {
        struct cmsghdr h;
        char b[CMSG_SPACE(sizeof(int))];
    } c;
    struct msghdr g = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof c};
    if (recvmsg(side, &g, 0) != sizeof h || !CMSG_FIRSTHDR(&g) || CMSG_FIRSTHDR(&g)->cmsg_type != SCM_RIGHTS) return 1;
    snprintf(nonce, sizeof nonce, "%.16s", strlen(path) > 21 ? path + strlen(path) - 21 : "");
    memcpy(&m, CMSG_DATA(CMSG_FIRSTHDR(&g)), sizeof m);
    kid = h.kid;
    born = h.born;
    sides = 1;
    nonblocking(m);
    struct termios quiet = outer;
    cfmakeraw(&quiet);
    tcsetattr(tt, TCSANOW, &quiet);
    fcntl(tt, F_SETFL, 0);
    for (uint32_t at = 0; at < h.paint;) {
        char b[8192];
        ssize_t k = read(side, b, h.paint - at < sizeof b ? h.paint - at : sizeof b);
        if (k <= 0) break;
        at += k;
        (void)!write(tt, b, k);
    }
    fcntl(tt, F_SETFL, O_NONBLOCK);
    nonblocking(side);
    return own(false, h.seq, ws);
}

#ifndef FUZZ
int main(int ac, char **av) {
    proc_pidpath(getpid(), self, sizeof self);
    if (ac == 2 && !strcmp(av[1], "--check")) return 0;
    if (ac > 2 && !strcmp(av[1], "--side")) return sideMain(ac, av);
    if (ac > 1 && !strcmp(av[1], "--recover")) return recoverMain(ac, av);
    if (ac == 3 && !strcmp(av[1], "--attach")) return attach(av[2]);
    if (ac < 2) {
        fprintf(stderr, "usage: ClangNotchTerminalHelper <claude or agy> [args]\n");
        return 64;
    }
    struct stat a, b;
    if (!stat(self, &a) && !stat(av[1], &b) && a.st_ino == b.st_ino && a.st_dev == b.st_dev) {
        fprintf(stderr, "ClangNotchTerminalHelper: not its own program\n");
        return 125;
    }
    if (plain(ac, av)) run(av);
    // Until the program is started, whatever fails here runs it directly instead.
    struct winsize ws = {0};
    int sl;
    if (!openTerminal(&ws) || openpty(&m, &sl, NULL, &outer, &ws)) run(av);
    nonblocking(m);
    program = av + 1;
    programCount = ac - 1;
    for (int i = 0; i < 2; i++) snprintf(nonce + i * 8, 9, "%08x", arc4random());
    int told[2];
    if (pipe(told)) run(av);
    for (int i = 0; i < 2; i++) fcntl(told[i], F_SETFD, FD_CLOEXEC);
    if ((kid = fork()) < 0) run(av);
    if (!kid) {
        login_tty(sl);
        setenv("CLANGNOTCH_TERMINAL", nonce, 1);
        execv(av[1], av + 1);
        int e = errno;
        (void)!write(told[1], &e, sizeof e);
        _exit(127);
    }
    close(told[1]);
    close(sl);
    int err = 0;
    if (read(told[0], &err, sizeof err) != sizeof err) err = 0;
    close(told[0]);
    if (err) {
        waitpid(kid, NULL, 0);
        fprintf(stderr, "%s: %s\n", av[1], strerror(err));
        return err == ENOENT ? 127 : 126;
    }
    born = startOf(kid);
    return own(true, 0, ws);
}
#endif
