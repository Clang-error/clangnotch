// The side process: keeps the screen, answers the app, writes down how to go on after a crash.
// It holds the PTY too, so losing the owner doesn't end the program: a new owner can take it over.
#include "common.h"
#include "screen.h"
#include <dirent.h>

typedef struct {
    uint8_t *b;
    size_t n, off, cap;
} Grow;
static bool put(Grow *q, const void *p, size_t n) {
    if (q->off && q->off == q->n) q->off = q->n = 0;
    if (q->n + n > q->cap) {
        if (q->off) {
            memmove(q->b, q->b + q->off, q->n - q->off);
            q->n -= q->off;
            q->off = 0;
        }
        size_t want = q->cap ? q->cap : 4096;
        while (q->n + n > want) want *= 2;
        if (want != q->cap) {
            uint8_t *b = realloc(q->b, want);
            if (!b) return false;
            q->b = b;
            q->cap = want;
        }
    }
    memcpy(q->b + q->n, p, n);
    q->n += n;
    return true;
}
static size_t has(const Grow *q) { return q->n - q->off; }
static int push(int fd, Grow *q) {
    while (has(q)) {
        ssize_t k = write(fd, q->b + q->off, has(q));
        if (k > 0)
            q->off += k;
        else if (k < 0 && errno == EINTR)
            continue;
        else
            return k < 0 && errno == EAGAIN ? 0 : -1;
    }
    return 0;
}

typedef struct {
    int fd;
    Grow in, out;
    unsigned tag;
    int who;
    bool waits;
} Peer;
#define PEERS 16
static Peer peer[PEERS];
static unsigned tags;
static void say(Peer *p, const char *f, ...) {
    char l[1024];
    va_list a;
    va_start(a, f);
    int n = vsnprintf(l, sizeof l, f, a);
    va_end(a);
    put(&p->out, l, n);
}

// MARK: The record

static struct {
    char dir[512], base[600], nonce[17], session[64], cwd[PATH_MAX];
    pid_t kid, owner, shell;
    double born, shellBorn;
    char **program;
    int count;
    bool left, agy;
    time_t active;
    const char *end;
} rec;
static void line(FILE *f, const char *k, const char *v) {
    fprintf(f, "%s=", k);
    for (; *v; v++)
        if (*v == '\n')
            fputs("\\n", f);
        else if (*v == '\\')
            fputs("\\\\", f);
        else
            fputc(*v, f);
    fputc('\n', f);
}
static void save(void) {
    char tmp[620], path[620];
    snprintf(tmp, sizeof tmp, "%s.new", rec.base);
    snprintf(path, sizeof path, "%s.rec", rec.base);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return;
    FILE *f = fdopen(fd, "w");
    if (!f) {
        close(fd);
        return;
    }
    fprintf(f, "v=%d\nkid=%d\nborn=%.6f\nowner=%d\nside=%d\nshell=%d\nshellBorn=%.6f\nactive=%ld\n", WIRE, rec.kid, rec.born,
        rec.owner, getpid(), rec.shell, rec.shellBorn, (long)rec.active);
    line(f, "cwd", rec.cwd);
    line(f, "session", rec.session);
    line(f, "end", rec.end ? rec.end : "");
    if (rec.agy) fprintf(f, "agent=agy\n");
    if (rec.left) fprintf(f, "left=1\n");
    // Only what is safe to give again. A prompt given on the command line is never written down.
    for (int i = 1; !rec.agy && i < rec.count; i++) {
        const char *a = rec.program[i], *v = i + 1 < rec.count ? rec.program[i + 1] : NULL;
        if ((!strcmp(a, "--model") || !strcmp(a, "--effort")) && v) {
            line(f, "opt", a);
            line(f, "opt", v);
            i++;
        } else if (!strcmp(a, "--permission-mode") && v) {
            if (!strcmp(v, "default") || !strcmp(v, "plan")) {
                line(f, "opt", a);
                line(f, "opt", v);
            } else
                fprintf(f, "left=1\n");
            i++;
        } else if (a[0] == '-' && strcmp(a, "--resume") && strcmp(a, "-r") && strcmp(a, "--continue") && strcmp(a, "-c"))
            fprintf(f, "left=1\n");
    }
    bool ok = !fflush(f) && !fsync(fd);
    fclose(f);
    if (ok)
        rename(tmp, path);
    else
        unlink(tmp);
}
static void forget(void) {
    char path[620];
    snprintf(path, sizeof path, "%s.rec", rec.base);
    unlink(path);
}
static double lasted(void) {
    struct timeval t;
    gettimeofday(&t, NULL);
    return t.tv_sec + t.tv_usec / 1e6 - rec.born;
}
/// The conversation the program is on now, by its own record. It changes with /clear.
static void readSession(void) {
    if (rec.agy) return;
    char p[PATH_MAX], b[8192];
    snprintf(p, sizeof p, "%s/.claude/sessions/%d.json", getenv("HOME") ? getenv("HOME") : "", rec.kid);
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t n = read(fd, b, sizeof b - 1);
    close(fd);
    if (n <= 0) return;
    b[n] = 0;
    char *s = strstr(b, "\"sessionId\":\"");
    if (!s) return;
    s += 13;
    char *e = strchr(s, '"');
    if (!e || e - s != 36 || strspn(s, "0123456789abcdef-") != 36) return;
    memcpy(rec.session, s, 36);
    rec.session[36] = 0;
}
/// What earlier crashes left: sockets nobody listens on, and records no shell is there to ask about.
static void sweep(const char *dir) {
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return;
    char *names[512];
    int n = 0;
    DIR *d = fdopendir(fd);
    struct dirent *e;
    while (d && (e = readdir(d)) && n < 512) {
        size_t l = strlen(e->d_name);
        if (l > 5 && (!strcmp(e->d_name + l - 5, ".sock") || !strcmp(e->d_name + l - 4, ".rec"))) names[n++] = strdup(e->d_name);
    }
    if (d) closedir(d);
    for (int i = 0; i < n; i++) {
        struct sockaddr_un a = {.sun_family = AF_UNIX};
        struct stat st;
        int s;
        if (!strcmp(names[i] + strlen(names[i]) - 4, ".rec")) {
            char path[PATH_MAX];
            if (snprintf(path, sizeof path, "%s/%s", dir, names[i]) < (int)sizeof path && abandoned(path)) unlink(path);
        } else if (snprintf(a.sun_path, sizeof a.sun_path, "%s/%s", dir, names[i]) < (int)sizeof a.sun_path &&
                   !lstat(a.sun_path, &st) && S_ISSOCK(st.st_mode) && st.st_uid == getuid() && time(NULL) - st.st_mtime > 2 &&
                   (s = socket(AF_UNIX, SOCK_STREAM, 0)) >= 0) {
            // A side with too many waiting to connect refuses as well.
            char path[PATH_MAX];
            snprintf(path, sizeof path, "%s/%.*s.rec", dir, (int)strlen(names[i]) - 5, names[i]);
            Rec r;
            if (connect(s, (void *)&a, sizeof a) && errno == ECONNREFUSED && !(load(path, &r) && startOf(r.kid) == r.born))
                unlink(a.sun_path);
            close(s);
        }
        free(names[i]);
    }
}

/// What the side before this one wrote down. An owner that took over doesn't know the program's options.
static void goOn(void) {
    static Rec was;
    static char *program[17] = {""};
    char path[620];
    snprintf(path, sizeof path, "%s.rec", rec.base);
    if (!load(path, &was) || was.kid != rec.kid || was.born != rec.born) return;
    strcpy(rec.session, was.session);
    strcpy(rec.cwd, was.cwd);
    if (rec.count) return;
    rec.agy = was.agy;
    rec.program = program;
    rec.count = was.opts + 1;
    rec.left = was.left;
    for (int i = 0; i < was.opts; i++) program[i + 1] = was.opt[i];
}

int sideMain(int ac, char **av) {
    int link = 3, m = 4, ls = -1;
    if (ac < 8 || strlen(av[6]) != 16) return 64;
    signal(SIGPIPE, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    rec.kid = atoi(av[2]);
    rec.born = atof(av[3]);
    rec.owner = atoi(av[4]);
    rec.shell = atoi(av[5]);
    rec.shellBorn = startOf(rec.shell);
    rec.program = av + 8;
    rec.count = ac - 8;
    rec.agy = rec.count && isAgy(av[8]);
    strcpy(rec.nonce, av[6]);
    rec.active = time(NULL);
    if (!getcwd(rec.cwd, sizeof rec.cwd)) rec.cwd[0] = 0;
    char dir[PATH_MAX];
    struct stat d;
    if (!folder(dir, sizeof dir)) return 1;
    mkdir(dir, 0700);
    if (lstat(dir, &d) || !S_ISDIR(d.st_mode) || d.st_uid != getuid() || (d.st_mode & 077) || strlen(dir) > 480) return 1;
    sweep(dir);
    snprintf(rec.base, sizeof rec.base, "%s/%s", dir, rec.nonce);
    struct sockaddr_un sa = {.sun_family = AF_UNIX};
    if (snprintf(sa.sun_path, sizeof sa.sun_path, "%s.sock", rec.base) >= (int)sizeof sa.sun_path ||
        (ls = socket(AF_UNIX, SOCK_STREAM, 0)) < 0)
        return 1;
    unlink(sa.sun_path); // an earlier side of the same program, lost
    mode_t o = umask(0177);
    bool bound = !bind(ls, (void *)&sa, sizeof sa) && !listen(ls, 16);
    umask(o);
    if (!bound) return 1;
    nonblocking(ls);
    nonblocking(link);
    fcntl(m, F_SETFD, FD_CLOEXEC);
    int size = 1 << 20;
    setsockopt(link, SOL_SOCKET, SO_RCVBUF, &size, sizeof size);

    static Screen scr = {.autowrap = true};
    if (!screenSize(&scr, 24, 80)) return 1;
    setMode(&scr, 25, true);
    setMode(&scr, 7, true);
    for (int i = 0; i < PEERS; i++) peer[i].fd = -1;
    static uint8_t buf[1 << 17];
    Grow in = {0}, out = {0};
    uint64_t seq = 0;
    uint32_t writes = 0;
    static struct {
        uint32_t id;
        int i;
        unsigned tag;
    } asked[64];
    int before = 0, how = 0;
    sscanf(av[7], "%d:%d", &before, &how);
    // One that replaces another answers once the program has drawn its screen again, or after a second.
    double lastOut = 0, check = now() + 1.5, orphan = 0, redrawn = 0, settle = before ? now() + 1 : 0;
    bool missed = false;
    int holder = -1;
    unsigned holderTag = 0;
    if (before) goOn();
    save();
    if (before)
        note("screen helper replaced", "\"id\":\"%s\",\"times\":%d,\"signal\":%d,\"code\":%d", rec.nonce, before,
            WIFSIGNALED(how) ? WTERMSIG(how) : 0, WIFEXITED(how) ? WEXITSTATUS(how) : 0);
    else
        note("session started", "\"id\":\"%s\"", rec.nonce);
    while (true) {
        struct pollfd f[3 + PEERS];
        int nf = 3;
        double t = now();
        f[0] = (struct pollfd){link, POLLIN | (has(&out) ? POLLOUT : 0), 0};
        if (settle && (orphan || t >= settle || (missed && !isStale(&scr) && !scr.sync))) settle = 0;
        f[1] = (struct pollfd){settle ? -1 : ls, POLLIN, 0};
        f[2] = (struct pollfd){orphan ? m : -1, POLLIN, 0};
        for (int i = 0; i < PEERS; i++) f[nf++] = (struct pollfd){peer[i].fd, POLLIN | (has(&peer[i].out) ? POLLOUT : 0), 0};
        double wait = orphan ? 1 : -1;
        if (settle && (wait < 0 || settle - t < wait)) wait = settle - t;
        if (check) {
            double w = check - t;
            if (w < 0) w = 0;
            if (wait < 0 || w < wait) wait = w;
        }
        if (poll(f, nf, wait < 0 ? -1 : (int)(wait * 1000) + 1) < 0) {
            if (errno != EINTR) return 1;
            continue;
        }
        t = now();
        if (check && t >= check) {
            check = 0;
            char was[64];
            strcpy(was, rec.session);
            time_t a = rec.active;
            readSession();
            if (lastOut) rec.active = time(NULL) - (time_t)(t - lastOut);
            if (strcmp(was, rec.session) || a != rec.active) save();
        }

        if (f[0].revents & (POLLIN | POLLHUP)) {
            ssize_t k = read(link, buf, sizeof buf);
            bool lost = k == 0 || (k < 0 && errno != EAGAIN && errno != EINTR);
            if (k > 0) put(&in, buf, k);
            while (has(&in) >= sizeof(Frame)) {
                Frame h;
                memcpy(&h, in.b + in.off, sizeof h);
                if (has(&in) < sizeof h + h.len) break;
                uint8_t *p = in.b + in.off + sizeof h;
                if (h.type == 'O') {
                    feed(&scr, p, h.len);
                    lastOut = t;
                    if (!check) check = t + 5;
                } else if (h.type == 'Z') {
                    uint16_t z[2];
                    memcpy(z, p, 4);
                    if (z[0] != scr.rows || z[1] != scr.cols) screenSize(&scr, z[0], z[1]);
                    if (!lastOut && !missed) memset(scr.old, 0, sizeof scr.old);
                } else if (h.type == 'K')
                    memcpy(&seq, p, 8);
                else if (h.type == 'G') {
                    missed = true;
                    scr.state = scr.need = 0;
                    for (int r = 0; r < scr.rows; r++) scr.old[r] = true;
                } else if (h.type == 'A') {
                    Answer a;
                    memcpy(&a, p, sizeof a);
                    static const char *why[] = WHYS;
                    seq = a.seq;
                    for (int i = 0; i < 64; i++)
                        if (asked[i].id == a.id) {
                            Peer *q = &peer[asked[i].i];
                            if (q->fd >= 0 && q->tag == asked[i].tag) {
                                q->waits = false;
                                if (a.code == WROTE)
                                    say(q, "OK %llu\n", a.seq);
                                else
                                    say(q, "NO %s\n", why[a.code]);
                            }
                            asked[i].id = 0;
                        }
                } else if (h.type == 'B') {
                    int32_t e[2];
                    memcpy(e, p, 8);
                    note("session ended", "\"id\":\"%s\",\"seconds\":%.0f,\"signal\":%d,\"asked\":%s", rec.nonce, lasted(),
                        WIFSIGNALED(e[0]) ? WTERMSIG(e[0]) : 0, e[1] ? "false" : "true");
                    // Killed by a signal while its terminal stood: worth offering to go on.
                    if (WIFSIGNALED(e[0]) && e[1]) {
                        char s[32];
                        snprintf(s, sizeof s, "signal %d", WTERMSIG(e[0]));
                        rec.end = s;
                        readSession();
                        save();
                    } else
                        forget();
                    // Last: whoever looks for this process by its socket finds the record settled.
                    unlink(sa.sun_path);
                    return 0;
                }
                in.off += sizeof h + h.len;
            }
            if (lost) { // the owner went without a word
                close(link);
                link = -1;
                in.off = in.n = out.off = out.n = 0;
                orphan = t;
                note("helper lost", "\"id\":\"%s\",\"seconds\":%.0f", rec.nonce, lasted());
                rec.end = "helper lost";
                readSession();
                save();
                for (int i = 0; i < 64; i++)
                    if (asked[i].id) {
                        Peer *q = &peer[asked[i].i];
                        if (q->fd >= 0 && q->tag == asked[i].tag) {
                            q->waits = false;
                            say(q, "NO lost\n");
                        }
                        asked[i].id = 0;
                    }
            }
        }
        if (orphan) {
            if (f[2].revents) {
                ssize_t k = read(m, buf, sizeof buf);
                if (k > 0) {
                    feed(&scr, buf, k);
                    lastOut = t;
                    if (!check) check = t + 5;
                }
            }
            if (startOf(rec.kid) != rec.born) {
                rec.end = "helper lost, then the program";
                save();
                note("program lost with helper", "\"id\":\"%s\",\"after\":%.1f", rec.nonce, t - orphan);
                unlink(sa.sun_path);
                return 0;
            }
            // Without the shell its terminal is gone too, and the program ends as it does there without
            // this. With it, the new owner comes at once or not at all.
            bool closed = startOf(rec.shell) != rec.shellBorn;
            if (closed || t - orphan > 30) {
                kill(-rec.kid, SIGHUP);
                for (int i = 0; i < 100 && startOf(rec.kid) == rec.born; i++) {
                    usleep(100000);
                    while (read(m, buf, sizeof buf) > 0) {}
                }
                note(closed ? "terminal gone" : "not taken over", "\"id\":\"%s\"", rec.nonce);
                rec.end = "nobody took it over";
                if (closed)
                    forget();
                else
                    save();
                unlink(sa.sun_path);
                return 0;
            }
        }
        if (f[1].revents) {
            int c = accept(ls, NULL, NULL), i = 0, who;
            while (i < PEERS && peer[i].fd >= 0) i++;
            if (c >= 0) {
                if (i == PEERS || !(who = trusted(c))) {
                    char byte;
                    bool left = recv(c, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0; // `sweep` of another session
                    close(c);
                    if (i < PEERS && !left) note("connection refused", "\"id\":\"%s\"", rec.nonce);
                } else {
                    nonblocking(c);
                    peer[i].fd = c;
                    peer[i].who = who;
                    peer[i].in.n = peer[i].in.off = peer[i].out.n = peer[i].out.off = 0;
                    peer[i].tag = ++tags;
                    peer[i].waits = false;
                    say(&peer[i], "HELLO %d %s %d %d %.6f %d\n", WIRE, rec.nonce, getpid(), rec.kid, rec.born,
                        link >= 0 ? rec.owner : 0);
                }
            }
        }
        for (int i = 0; i < PEERS; i++) {
            Peer *p = &peer[i];
            if (p->fd < 0) continue;
            bool drop = false;
            if (f[3 + i].fd == p->fd && f[3 + i].revents & (POLLIN | POLLHUP)) {
                ssize_t k = read(p->fd, buf, sizeof buf);
                if (k > 0)
                    drop = !put(&p->in, buf, k);
                else if (k == 0 || (errno != EAGAIN && errno != EINTR))
                    drop = true;
            }
            while (!drop && has(&p->in) && !p->waits) {
                char *l = (char *)p->in.b + p->in.off, *e = memchr(l, '\n', has(&p->in));
                if (!e) {
                    drop = has(&p->in) > 4096;
                    break;
                }
                size_t len, used = e - l + 1;
                char want[32];
                unsigned long long at_;
                unsigned hold;
                *e = 0;
                // One that doesn't read what it asked for gets no more of it.
                if (has(&p->out) > 4 << 20) {
                    drop = true;
                    break;
                }
                if (!strcmp(l, "STATE") || !strcmp(l, "SCREEN")) {
                    struct termios x;
                    bool rawNow = !tcgetattr(m, &x) && !(x.c_lflag & ICANON);
                    char *b = NULL;
                    size_t n = 0;
                    if (l[1] == 'C') b = dump(&scr, &n);
                    if (isStale(&scr) && link >= 0 && t - redrawn > 1) {
                        redrawn = t;
                        Frame h = {'R', 0};
                        put(&out, &h, sizeof h);
                    }
                    say(p,
                        "STATE seq=%llu rows=%d cols=%d alive=%d owned=%d raw=%d fg=%d sync=%d stale=%d alt=%d missed=%d "
                        "outage=%.3f len=%zu\n",
                        seq, scr.rows, scr.cols, startOf(rec.kid) == rec.born, link >= 0, rawNow,
                        tcgetpgrp(m) == getpgid(rec.kid), scr.sync || scr.state || scr.need, isStale(&scr), scr.alt, missed,
                        lastOut ? t - lastOut : -1, n);
                    if (b) {
                        put(&p->out, b, n);
                        free(b);
                    }
                } else if (sscanf(l, "WRITE %31s %llu %u %zu", want, &at_, &hold, &len) == 4 && len > 0 && len <= WRITE_MAX &&
                           hold <= 2000) {
                    if (has(&p->in) < used + len) {
                        *e = '\n';
                        break;
                    }
                    int k = 0;
                    while (k < 64 && asked[k].id) k++;
                    if (link < 0)
                        say(p, "NO lost\n");
                    else if (strcmp(want, rec.nonce))
                        say(p, "NO instance\n");
                    else if (k == 64)
                        say(p, "NO full\n");
                    else {
                        WriteHead w = {++writes, at_, (uint16_t)hold};
                        Frame h = {'W', (uint32_t)(sizeof w + len)};
                        put(&out, &h, sizeof h);
                        put(&out, &w, sizeof w);
                        put(&out, l + used, len);
                        asked[k].id = w.id;
                        asked[k].i = i;
                        asked[k].tag = p->tag;
                        p->waits = true;
                        if (hold) {
                            holder = i;
                            holderTag = p->tag;
                        }
                    }
                    used += len;
                } else if (!strcmp(l, "RELEASE")) {
                    if (link >= 0) {
                        Frame h = {'U', 0};
                        put(&out, &h, sizeof h);
                    }
                    say(p, "OK %llu\n", seq);
                } else if (!strcmp(l, "ATTACH") && p->who == HELPER && link < 0) {
                    char *b = NULL;
                    size_t bn = 0;
                    if (!isStale(&scr)) b = paint(&scr, !missed, &bn);
                    Handover h = {rec.kid, rec.born, seq, (uint32_t)bn};
                    struct iovec io = {&h, sizeof h};
                    union {
                        struct cmsghdr h;
                        char b[CMSG_SPACE(sizeof(int))];
                    } c;
                    memset(&c, 0, sizeof c);
                    c.h.cmsg_len = CMSG_LEN(sizeof(int));
                    c.h.cmsg_level = SOL_SOCKET;
                    c.h.cmsg_type = SCM_RIGHTS;
                    memcpy(CMSG_DATA(&c.h), &m, sizeof m);
                    struct msghdr g = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof c};
                    pid_t who = 0;
                    socklen_t n = sizeof who;
                    getsockopt(p->fd, SOL_LOCAL, LOCAL_PEERPID, &who, &n);
                    if (sendmsg(p->fd, &g, 0) == sizeof h) {
                        if (bn) put(&p->out, b, bn);
                        link = p->fd;
                        p->fd = -1;
                        note("taken over", "\"id\":\"%s\",\"after\":%.2f", rec.nonce, t - orphan);
                        orphan = 0;
                        if (has(&p->out)) put(&out, p->out.b + p->out.off, has(&p->out));
                        p->out.n = p->out.off = 0;
                        rec.owner = who;
                        rec.end = NULL;
                        struct proc_bsdinfo b;
                        if (proc_pidinfo(who, PROC_PIDTBSDINFO, 0, &b, sizeof b) == sizeof b) {
                            rec.shell = b.pbi_ppid;
                            rec.shellBorn = startOf(rec.shell);
                        }
                        save();
                    } else
                        drop = true;
                    free(b);
                    break;
                } else
                    drop = true;
                p->in.off += used;
            }
            if (p->fd < 0) continue;
            if (!drop && has(&p->out)) drop = push(p->fd, &p->out);
            if (drop) {
                if (holder == i && holderTag == p->tag && link >= 0) {
                    Frame h = {'U', 0};
                    put(&out, &h, sizeof h);
                    holder = -1;
                }
                close(p->fd);
                p->fd = -1;
                free(p->in.b);
                free(p->out.b);
                memset(&p->in, 0, sizeof p->in);
                memset(&p->out, 0, sizeof p->out);
            }
        }
        if (link >= 0 && has(&out)) push(link, &out);
    }
}
