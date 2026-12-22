// The local record of what went wrong: events and numbers only. No path, no conversation, no text.
#include "common.h"

bool folder(char *to, size_t size) {
#ifdef TESTING
    const char *test = getenv("CLANGNOTCH_TERMINAL_DIR");
    if (test) return snprintf(to, size, "%s", test) < (int)size;
#endif
    const char *home = getenv("HOME");
    return home && *home == '/' && snprintf(to, size, "%s/Library/Application Support/ClangNotch/Terminal", home) < (int)size;
}

/// `more` is the rest of the JSON object, after a comma: `"after":12`.
void note(const char *event, const char *more, ...) {
    char path[PATH_MAX], old[PATH_MAX + 8], line[1024], rest[700] = "";
    if (!folder(path, sizeof path - 32)) return;
    strcat(path, "/diagnostics.jsonl");
    struct stat st;
    if (!lstat(path, &st) && st.st_size > 512 << 10) {
        snprintf(old, sizeof old, "%s.1", path);
        rename(path, old);
    }
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return;
    if (more) {
        va_list a;
        va_start(a, more);
        vsnprintf(rest, sizeof rest, more, a);
        va_end(a);
    }
    int n = snprintf(line, sizeof line, "{\"at\":%ld,\"by\":\"helper\",\"event\":\"%s\"%s%s}\n", (long)time(NULL), event,
        more ? "," : "", rest);
    if (n > 0 && n < (int)sizeof line) (void)!write(fd, line, n);
    close(fd);
}
