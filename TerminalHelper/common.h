// Shared by the two halves of the helper.
#pragma once
#include <bsm/libbsm.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/proc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/ucred.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <sys/ttydefaults.h>
#include <time.h>
#include <unistd.h>
#include <util.h>
int proc_pidpath_audittoken(audit_token_t *token, void *buffer, uint32_t size);

// A queue in memory of a fixed size: it never allocates, so it never fails to.
typedef struct {
    uint8_t *b;
    size_t cap, off, end;
} Buf;
#define BUF(name, size)                                                                                                          \
    static uint8_t name##_b[size];                                                                                               \
    static Buf name = {name##_b, size, 0, 0}
static inline size_t left(const Buf *q) { return q->end - q->off; }
static inline size_t room(const Buf *q) { return q->cap - left(q); }
static inline void clear(Buf *q) { q->off = q->end = 0; }
static inline uint8_t *head(Buf *q) { return q->b + q->off; }
static inline void took(Buf *q, size_t n) {
    q->off += n;
    if (q->off == q->end) clear(q);
}
static inline bool add(Buf *q, const void *p, size_t n) {
    if (n > room(q)) return false;
    if (n > q->cap - q->end) {
        memmove(q->b, head(q), left(q));
        q->end -= q->off;
        q->off = 0;
    }
    memcpy(q->b + q->end, p, n);
    q->end += n;
    return true;
}
// 0: written or nothing more fits now; -1: the other end is gone.
static inline int drain(int fd, Buf *q) {
    while (left(q)) {
        ssize_t k = write(fd, head(q), left(q));
        if (k > 0)
            took(q, k);
        else if (k < 0 && errno == EINTR)
            continue;
        else
            return k < 0 && errno == EAGAIN ? 0 : -1;
    }
    return 0;
}
static inline double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
static inline double startOf(pid_t p) {
    struct proc_bsdinfo i;
    if (proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, sizeof i) != sizeof i || i.pbi_status == SZOMB) return 0;
    return i.pbi_start_tvsec + i.pbi_start_tvusec / 1e6;
}
static inline bool isStopped(pid_t p) {
    struct proc_bsdinfo i;
    return proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, sizeof i) == sizeof i && i.pbi_status == SSTOP;
}
// A lost owner leaves the terminal raw. true: it was, and `t` is now how a shell has it.
static inline bool sane(struct termios *t) {
    if (t->c_lflag & ICANON) return false;
    t->c_iflag = TTYDEF_IFLAG | (t->c_iflag & IUTF8);
    t->c_oflag = TTYDEF_OFLAG;
    t->c_lflag = TTYDEF_LFLAG;
    return true;
}
/// Antigravity CLI, which keeps no record in ~/.claude and takes other options.
static inline bool isAgy(const char *program) {
    const char *name = strrchr(program, '/');
    return !strcmp(name ? name + 1 : program, "agy");
}
static inline void nonblocking(int fd) {
    fcntl(fd, F_SETFL, O_NONBLOCK);
    fcntl(fd, F_SETFD, FD_CLOEXEC);
}

// Between the halves: type, length, payload.
// To the side: O output, Z rows and columns, K the input count, G output was left out, A a write's answer, B the end.
// To the owner: W a write, U let the keyboard go, R have the program draw everything again.
typedef struct __attribute__((packed)) {
    uint8_t type;
    uint32_t len;
} Frame;
typedef struct __attribute__((packed)) {
    uint32_t id;
    uint64_t seq;
    uint16_t hold;
} WriteHead;
typedef struct __attribute__((packed)) {
    uint32_t id;
    uint8_t code;
    uint64_t seq;
} Answer;
// After it come `paint` bytes that put the program's screen on the new owner's terminal.
typedef struct __attribute__((packed)) {
    int32_t kid;
    double born;
    uint64_t seq;
    uint32_t paint;
} Handover;
enum { WROTE, ENDED, COOKED, FRONT, TYPING, RECENT, CHANGED, FULL };
#define WHYS {"", "ended", "cooked", "foreground", "typing", "recent", "changed", "full"}
#define WRITE_MAX (256 << 10)
static inline bool frame(Buf *q, uint8_t type, const void *p, size_t n) {
    Frame f = {type, (uint32_t)n};
    if (room(q) < sizeof f + n) return false;
    add(q, &f, sizeof f);
    return n ? add(q, p, n) : true;
}
// What a connection says first. Another number, from another version, takes part in nothing here.
#define WIRE 1
#define HELPER_ID "com.clangerror.ClangNotch.TerminalHelper"
enum { NOBODY, APP, HELPER };
int trusted(int fd);
/// Where the sockets, the records and the diagnostics are.
bool folder(char *to, size_t size);
void note(const char *event, const char *more, ...) __attribute__((format(printf, 2, 3)));
/// A record, as `save` in side.c writes it.
typedef struct {
    char path[1100], session[64], cwd[PATH_MAX], end[128], opt[16][256];
    int opts;
    int wire;
    pid_t kid, owner, side, shell;
    double born, shellBorn;
    long active;
    bool left, agy;
} Rec;
bool load(const char *from, Rec *r);
/// Its program and the shell that started it are both gone.
bool abandoned(const char *record);
int sideMain(int ac, char **av);
int recoverMain(int ac, char **av);
