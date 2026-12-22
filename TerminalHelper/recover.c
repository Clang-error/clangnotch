// --recover list | mine <claude> <how the helper ended> <ko|en> | resume <record> <claude>
// Works with ClangNotch closed. It never sends a prompt again and never starts a second process
// for a conversation that is still running.
#include "common.h"
#include <dirent.h>

typedef struct {
    char path[1100], session[64], cwd[PATH_MAX], end[128], opt[16][256];
    int opts;
    int wire;
    pid_t kid, owner, side, shell;
    double born, shellBorn;
    long active;
    bool left;
} Rec;
static void value(char *to, size_t n, const char *v) {
    size_t k = 0;
    for (; *v && *v != '\n' && k + 1 < n; v++)
        if (*v == '\\' && v[1]) {
            v++;
            to[k++] = *v == 'n' ? '\n' : *v;
        } else
            to[k++] = *v;
    to[k] = 0;
}
static bool load(const char *from, Rec *r) {
    char path[1100];
    snprintf(path, sizeof path, "%s", from); // may be r's own
    memset(r, 0, sizeof *r);
    snprintf(r->path, sizeof r->path, "%s", path);
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || st.st_uid != getuid() || !S_ISREG(st.st_mode)) {
        if (fd >= 0) close(fd);
        return false;
    }
    FILE *f = fdopen(fd, "r");
    char l[8192];
    while (fgets(l, sizeof l, f)) {
        char *v = strchr(l, '=');
        if (!v) continue;
        *v++ = 0;
        if (!strcmp(l, "v"))
            r->wire = atoi(v);
        else if (!strcmp(l, "side"))
            r->side = atoi(v);
        else if (!strcmp(l, "kid"))
            r->kid = atoi(v);
        else if (!strcmp(l, "owner"))
            r->owner = atoi(v);
        else if (!strcmp(l, "shell"))
            r->shell = atoi(v);
        else if (!strcmp(l, "born"))
            r->born = atof(v);
        else if (!strcmp(l, "shellBorn"))
            r->shellBorn = atof(v);
        else if (!strcmp(l, "active"))
            r->active = atol(v);
        else if (!strcmp(l, "left"))
            r->left = true;
        else if (!strcmp(l, "session"))
            value(r->session, sizeof r->session, v);
        else if (!strcmp(l, "cwd"))
            value(r->cwd, sizeof r->cwd, v);
        else if (!strcmp(l, "end"))
            value(r->end, sizeof r->end, v);
        else if (!strcmp(l, "opt") && r->opts < 16)
            value(r->opt[r->opts++], 256, v);
    }
    fclose(f);
    return r->kid > 0;
}
static bool isId(const char *s) { return strlen(s) == 36 && strspn(s, "0123456789abcdef-") == 36; }
/// Some process still has the conversation open.
static pid_t running(const char *id) {
    char d[PATH_MAX], p[PATH_MAX], b[8192];
    snprintf(d, sizeof d, "%s/.claude/sessions", getenv("HOME"));
    DIR *o = opendir(d);
    struct dirent *e;
    pid_t found = 0;
    while (o && !found && (e = readdir(o))) {
        char *rest;
        long pid = strtol(e->d_name, &rest, 10);
        if (pid <= 0 || strcmp(rest, ".json") || !startOf((pid_t)pid)) continue;
        snprintf(p, sizeof p, "%s/%s", d, e->d_name);
        int fd = open(p, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        ssize_t n = read(fd, b, sizeof b - 1);
        close(fd);
        if (n <= 0) continue;
        b[n] = 0;
        char *s = strstr(b, "\"sessionId\":\""), *a = strstr(b, "\"startedAt\":");
        if (!s || strncmp(s + 13, id, 36)) continue;
        if (a && startOf((pid_t)pid) > atof(a + 12) / 1000 + 60) continue; // another process has that number now
        found = (pid_t)pid;
    }
    if (o) closedir(o);
    return found;
}
static bool transcript(const char *id) {
    char d[PATH_MAX], p[PATH_MAX];
    snprintf(d, sizeof d, "%s/.claude/projects", getenv("HOME"));
    DIR *o = opendir(d);
    struct dirent *e;
    bool found = false;
    struct stat st;
    while (o && !found && (e = readdir(o))) {
        snprintf(p, sizeof p, "%s/%s/%s.jsonl", d, e->d_name, id);
        found = e->d_name[0] != '.' && !stat(p, &st) && st.st_size > 0;
    }
    if (o) closedir(o);
    return found;
}
/// live: the program still runs, take it over. yes: resume by its id. Otherwise why not.
static const char *can(const Rec *r) {
    struct stat st;
    if (startOf(r->kid) == r->born) return startOf(r->owner) ? "in use" : "live";
    if (!isId(r->session)) return "no conversation";
    if (!transcript(r->session)) return "nothing said yet";
    if (running(r->session)) return "open elsewhere";
    if (stat(r->cwd, &st) || !S_ISDIR(st.st_mode)) return "folder gone";
    return "yes";
}
static int each(int (*body)(Rec *, void *), void *x) {
    char dir[PATH_MAX];
    DIR *d = folder(dir, sizeof dir) ? opendir(dir) : NULL;
    struct dirent *e;
    int done = 0;
    while (d && !done && (e = readdir(d))) {
        size_t n = strlen(e->d_name);
        char p[1100];
        Rec r;
        if (n < 5 || strcmp(e->d_name + n - 4, ".rec")) continue;
        snprintf(p, sizeof p, "%s/%s", dir, e->d_name);
        if (load(p, &r)) done = body(&r, x);
    }
    if (d) closedir(d);
    return done;
}
static int show(Rec *r, void *x) {
    (void)x;
    const char *c = can(r);
    if (!strcmp(c, "in use")) return 0;
    printf("%s\t%s\t%s\t%ld\t%s\t%s\t", r->path, r->session, r->cwd, r->active, r->end, c);
    for (int i = 0; i < r->opts; i++) printf("%s%s", i ? " " : "", r->opt[i]);
    printf("\t%s\n", r->left ? "some options left out" : "");
    return 0;
}
static int take(const Rec *r) {
    char s[1100];
    snprintf(s, sizeof s, "%.*s.sock", (int)strlen(r->path) - 4, r->path);
    char me[PROC_PIDPATHINFO_MAXSIZE];
    proc_pidpath(getpid(), me, sizeof me);
    execv(me, (char *[]){me, "--attach", s, NULL});
    return 1;
}

/// The record and the socket of a program that is gone.
static void drop(const Rec *r) {
    char s[1100];
    snprintf(s, sizeof s, "%.*s.sock", (int)strlen(r->path) - 4, r->path);
    unlink(s);
    unlink(r->path);
}

static bool english;
#define L(ko, en) (english ? (en) : (ko))

static int resume(const Rec *r, char *claude) {
    // Whoever renames it goes on; a second one, from another tab, finds nothing.
    char gone[1110];
    snprintf(gone, sizeof gone, "%s.taken", r->path);
    if (rename(r->path, gone)) {
        fprintf(stderr, "%s\n", L("이미 이어간 대화입니다.", "This conversation was already resumed."));
        return 1;
    }
    const char *c = can(r);
    if (strcmp(c, "yes") || chdir(r->cwd)) {
        rename(gone, r->path);
        note("resume refused", "\"why\":\"%s\"", c);
        fprintf(stderr, "%s (%s)\n", L("대화를 이어갈 수 없습니다.", "The conversation can't be resumed."), c);
        return 1;
    }
    unlink(gone);
    drop(r);
    note("resumed", "\"options left out\":%s", r->left ? "true" : "false");
    char me[PROC_PIDPATHINFO_MAXSIZE];
    proc_pidpath(getpid(), me, sizeof me);
    char *v[32] = {me, claude, "--resume", (char *)r->session};
    int n = 4;
    for (int i = 0; i < r->opts; i++) v[n++] = (char *)r->opt[i];
    execv(me, v);
    execv(claude, v + 1);
    return 1;
}

static int mine(Rec *r, void *claude) {
    struct termios t;
    if (r->shell != getppid() || r->shellBorn != startOf(getppid()) || startOf(r->owner)) return 0;
    // The side process may still be at it: it notes a loss, or forgets one that ended as it should.
    // If it is lost too, the program ends within moments.
    for (int i = 0; i < 160 && !*r->end && (startOf(r->side) || startOf(r->kid) == r->born); i++) {
        usleep(50000);
        if (!load(r->path, r)) return 0;
    }
    if (!load(r->path, r)) return 0;
    if (!strcmp(can(r), "live")) {
        if (r->wire == WIRE) return take(r);
        kill(-r->kid, SIGHUP);
        for (int i = 0; i < 100 && startOf(r->kid) == r->born; i++) usleep(100000);
    }
    const char *c = can(r);
    if (strcmp(c, "yes")) {
        note("not offered", "\"why\":\"%s\"", c);
        drop(r);
        return 0;
    }
    if (!tcgetattr(0, &t) && sane(&t)) tcsetattr(0, TCSAFLUSH, &t);
    dprintf(2,
        "\x1b[?1049l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?1004l\x1b[?2004l\x1b[<9u\x1b[?25h\x1b[0m\r\n%s\r\n%s\r\n%s%"
        "s",
        L("Claude 세션이 예기치 않게 종료되었습니다.", "The Claude session ended unexpectedly."),
        L("하던 명령과 보내지 않은 메시지는 다시 실행하지 않습니다.",
            "The command it was running and unsent messages are not run again."),
        r->left ? L("권한 등 일부 실행 옵션은 빼고 엽니다.\r\n", "Some options, such as permissions, are left out.\r\n") : "",
        L("대화를 이어갈까요? [y/N] ", "Resume the conversation? [y/N] "));
    tcflush(0, TCIFLUSH);
    char a[16] = {0};
    if (read(0, a, 15) > 0 && (a[0] == 'y' || a[0] == 'Y')) return resume(r, claude);
    note("resume declined", NULL);
    drop(r);
    return 125;
}

bool abandoned(const char *record) {
    Rec r;
    return load(record, &r) && startOf(r.kid) != r.born && startOf(r.shell) != r.shellBorn;
}

int recoverMain(int ac, char **av) {
    Rec r;
    if (ac == 3 && !strcmp(av[2], "list")) return each(show, NULL);
    if (ac == 6 && !strcmp(av[2], "mine")) {
        english = !strcmp(av[5], "en");
        int k = each(mine, av[3]);
        return k ? k : 125;
    }
    if (ac == 5 && !strcmp(av[2], "resume") && load(av[3], &r)) return !strcmp(can(&r), "live") ? take(&r) : resume(&r, av[4]);
    return 64;
}
