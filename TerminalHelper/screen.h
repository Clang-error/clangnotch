// The visible screen only, from a program's terminal output. No scrollback.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdbool.h>

typedef struct {
    uint8_t len, width, dim;
    char s[29];
} Cell;              // width 0: right half of a wide one
enum { LOST = 255 }; // a cluster too long to keep

typedef struct {
    int rows, cols, r, c, top, bottom, savedR, savedC;
    bool wrap, dim, alt, sync, autowrap;
    Cell *cell, *other;
    int flags;
    int row[2000], otherRow[2000]; // where each row is kept: a scroll moves these, not the cells
    int state;
    char par[256];
    int npar;
    uint32_t cp, least; // least: the first of its length, below it the form is overlong
    int need;
    uint32_t last;
    int modes[64], nmodes, kitty;
    bool old[2000]; // rows kept over a size change, until the program clears each
} Screen;

static int wide(uint32_t c) {
    static const uint32_t w[][2] = {{0x1100, 0x115F}, {0x231A, 0x231B}, {0x23E9, 0x23EC}, {0x23F0, 0x23F0}, {0x23F3, 0x23F3},
        {0x25FD, 0x25FE}, {0x2614, 0x2615}, {0x2648, 0x2653}, {0x267F, 0x267F}, {0x2693, 0x2693}, {0x26A1, 0x26A1},
        {0x26AA, 0x26AB}, {0x26BD, 0x26BE}, {0x26C4, 0x26C5}, {0x26CE, 0x26CE}, {0x26D4, 0x26D4}, {0x26EA, 0x26EA},
        {0x26F2, 0x26F3}, {0x26F5, 0x26F5}, {0x26FA, 0x26FA}, {0x26FD, 0x26FD}, {0x2705, 0x2705}, {0x270A, 0x270B},
        {0x2728, 0x2728}, {0x274C, 0x274C}, {0x274E, 0x274E}, {0x2753, 0x2755}, {0x2757, 0x2757}, {0x2795, 0x2797},
        {0x27B0, 0x27B0}, {0x27BF, 0x27BF}, {0x2B1B, 0x2B1C}, {0x2B50, 0x2B50}, {0x2B55, 0x2B55}, {0x2E80, 0x303E},
        {0x3041, 0xA4CF}, {0xA960, 0xA97F}, {0xAC00, 0xD7A3}, {0xF900, 0xFAFF}, {0xFE30, 0xFE6F}, {0xFF00, 0xFF60},
        {0xFFE0, 0xFFE6}, {0x1F004, 0x1F004}, {0x1F0CF, 0x1F0CF}, {0x1F18E, 0x1F18E}, {0x1F191, 0x1F19A}, {0x1F1E6, 0x1F202},
        {0x1F210, 0x1F23B}, {0x1F240, 0x1F248}, {0x1F250, 0x1F251}, {0x1F260, 0x1F265}, {0x1F300, 0x1F320}, {0x1F32D, 0x1F335},
        {0x1F337, 0x1F37C}, {0x1F37E, 0x1F393}, {0x1F3A0, 0x1F3CA}, {0x1F3CF, 0x1F3D3}, {0x1F3E0, 0x1F3F0}, {0x1F3F4, 0x1F3F4},
        {0x1F3F8, 0x1F43E}, {0x1F440, 0x1F440}, {0x1F442, 0x1F4FC}, {0x1F4FF, 0x1F53D}, {0x1F54B, 0x1F54E}, {0x1F550, 0x1F567},
        {0x1F57A, 0x1F57A}, {0x1F595, 0x1F596}, {0x1F5A4, 0x1F5A4}, {0x1F5FB, 0x1F64F}, {0x1F680, 0x1F6C5}, {0x1F6CC, 0x1F6CC},
        {0x1F6D0, 0x1F6D2}, {0x1F6D5, 0x1F6D7}, {0x1F6DC, 0x1F6DF}, {0x1F6EB, 0x1F6EC}, {0x1F6F4, 0x1F6FC}, {0x1F7E0, 0x1F7EB},
        {0x1F7F0, 0x1F7F0}, {0x1F90C, 0x1F93A}, {0x1F93C, 0x1F945}, {0x1F947, 0x1F9FF}, {0x1FA70, 0x1FAFF}, {0x20000, 0x3FFFD}};
    for (size_t i = 0; i < sizeof w / sizeof *w; i++)
        if (c >= w[i][0] && c <= w[i][1]) return 1;
    return 0;
}
static int joins(uint32_t c) {
    return (c >= 0x300 && c <= 0x36F) || (c >= 0x1160 && c <= 0x11FF) || c == 0x200D || (c >= 0xFE00 && c <= 0xFE0F) ||
           (c >= 0x20D0 && c <= 0x20FF) || (c >= 0x1F3FB && c <= 0x1F3FF) || (c >= 0xE0020 && c <= 0xE007F) ||
           (c >= 0xD7B0 && c <= 0xD7FF);
}
static Cell *at(Screen *s, int r, int c) { return &s->cell[s->row[r] * s->cols + c]; }
static void blank(Screen *s, int r, int from, int to) {
    for (int c = from < 0 ? 0 : from; c < to && c < s->cols; c++) {
        Cell *x = at(s, r, c);
        memset(x, 0, sizeof *x);
        x->len = 1;
        x->width = 1;
        x->s[0] = ' ';
    }
}
static void clearRow(Screen *s, int r) {
    blank(s, r, 0, s->cols);
    s->old[r] = false;
}
static void clearAll(Screen *s) {
    for (int r = 0; r < s->rows; r++) clearRow(s, r);
}
static bool isStale(Screen *s) {
    for (int r = 0; r < s->rows; r++)
        if (s->old[r]) return true;
    return false;
}
static bool screenSize(Screen *s, int rows, int cols) {
    if (rows < 1 || cols < 1 || rows > 2000 || cols > 2000) return false;
    Cell *a = calloc((size_t)rows * cols, sizeof(Cell)), *b = calloc((size_t)rows * cols, sizeof(Cell));
    if (!a || !b) {
        free(a);
        free(b);
        return false;
    }
    Cell *old = s->cell;
    int or = s->rows, oc = s->cols, off = 0, was[2000];
    memcpy(was, s->row, sizeof was);
    for (int r = 0; r < rows; r++) s->row[r] = s->otherRow[r] = r;
    s->cell = a;
    s->rows = rows;
    s->cols = cols;
    clearAll(s);
    if (old) {
        if (s->r >= rows) off = s->r - rows + 1;
        for (int r = 0; r + off < or &&r < rows; r++)
            for (int c = 0; c < oc && c < cols; c++) *at(s, r, c) = old[was[r + off] * oc + c];
        s->r -= off;
        for (int r = 0; r < rows; r++) s->old[r] = true; // the terminal may have wrapped lines anew
    }
    free(old);
    free(s->other);
    s->other = b;
    if (s->r >= rows) s->r = rows - 1;
    if (s->c >= cols) s->c = cols - 1;
    if (s->savedR >= rows) s->savedR = rows - 1;
    if (s->savedC >= cols) s->savedC = cols - 1;
    s->top = 0;
    s->bottom = rows - 1;
    s->wrap = false;
    return true;
}
static void scroll(Screen *s, int top, int bottom, int n) { // n > 0: up
    int h = bottom - top + 1, k = abs(n) > h ? h : abs(n), moved[2000];
    if (!k) return;
    if (n > 0) {
        memcpy(moved, s->row + top, k * sizeof(int));
        memmove(s->row + top, s->row + top + k, (h - k) * sizeof(int));
        memcpy(s->row + bottom - k + 1, moved, k * sizeof(int));
        memmove(s->old + top, s->old + top + k, h - k);
        for (int r = bottom - k + 1; r <= bottom; r++) clearRow(s, r);
    } else {
        memcpy(moved, s->row + bottom - k + 1, k * sizeof(int));
        memmove(s->row + top + k, s->row + top, (h - k) * sizeof(int));
        memcpy(s->row + top, moved, k * sizeof(int));
        memmove(s->old + top + k, s->old + top, h - k);
        for (int r = top; r < top + k; r++) clearRow(s, r);
    }
}
static void lineFeed(Screen *s) {
    if (s->r == s->bottom)
        scroll(s, s->top, s->bottom, 1);
    else if (s->r < s->rows - 1)
        s->r++;
    s->wrap = false;
}
static int put8(uint32_t c, char *o) {
    if (c < 0x80) {
        o[0] = c;
        return 1;
    }
    if (c < 0x800) {
        o[0] = 0xC0 | c >> 6;
        o[1] = 0x80 | (c & 63);
        return 2;
    }
    if (c < 0x10000) {
        o[0] = 0xE0 | c >> 12;
        o[1] = 0x80 | (c >> 6 & 63);
        o[2] = 0x80 | (c & 63);
        return 3;
    }
    o[0] = 0xF0 | c >> 18;
    o[1] = 0x80 | (c >> 12 & 63);
    o[2] = 0x80 | (c >> 6 & 63);
    o[3] = 0x80 | (c & 63);
    return 4;
}
static void print(Screen *s, uint32_t cp) {
    char u[4];
    int n = put8(cp, u);
    int pr = s->r, pc = s->wrap ? s->c : s->c - 1;
    while (pc > 0 && at(s, pr, pc)->width == 0) pc--;
    bool flags = cp >= 0x1F1E6 && cp <= 0x1F1FF && s->last >= 0x1F1E6 && s->last <= 0x1F1FF;
    if ((joins(cp) || s->last == 0x200D || flags) && pc >= 0) {
        Cell *x = at(s, pr, pc);
        if (x->len != LOST) {
            if (x->len + n <= (int)sizeof x->s) {
                memcpy(x->s + x->len, u, n);
                x->len += n;
            } else
                x->len = LOST;
        }
        if (cp == 0xFE0F && x->width == 1 && pc + 1 < s->cols && !s->wrap) {
            x->width = 2;
            blank(s, pr, pc + 1, pc + 2);
            at(s, pr, pc + 1)->width = 0;
            if (++s->c >= s->cols) {
                s->c = s->cols - 1;
                s->wrap = true;
            }
        }
        s->last = flags ? 0 : cp;
        return;
    }
    int w = wide(cp) ? 2 : 1;
    if ((s->wrap || s->c + w > s->cols) && s->autowrap) {
        s->c = 0;
        lineFeed(s);
    }
    if (s->c + w > s->cols) s->c = s->cols - w < 0 ? 0 : s->cols - w;
    // Half of a wide one overwritten: the rest of it goes.
    if (at(s, s->r, s->c)->width == 0 && s->c > 0) blank(s, s->r, s->c - 1, s->c);
    if (s->c + w < s->cols && at(s, s->r, s->c + w)->width == 0) blank(s, s->r, s->c + w, s->c + w + 1);
    Cell *x = at(s, s->r, s->c);
    memset(x, 0, sizeof *x);
    memcpy(x->s, u, n);
    x->len = n;
    x->width = w;
    x->dim = s->dim;
    if (w == 2 && s->c + 1 < s->cols) {
        Cell *y = at(s, s->r, s->c + 1);
        memset(y, 0, sizeof *y);
    }
    s->c += w;
    if (s->c >= s->cols) {
        s->c = s->cols - 1;
        s->wrap = true;
    } else
        s->wrap = false;
    s->last = cp;
}
static void setMode(Screen *s, int m, bool on) {
    int i = 0;
    while (i < s->nmodes && s->modes[i] != m) i++;
    if (on && i == s->nmodes && i < 64) s->modes[s->nmodes++] = m;
    if (!on && i < s->nmodes) s->modes[i] = s->modes[--s->nmodes];
    if (m == 2026)
        s->sync = on;
    else if (m == 7)
        s->autowrap = on;
    else if ((m == 1049 || m == 1047 || m == 47) && s->alt != on) {
        if (on) {
            s->savedR = s->r;
            s->savedC = s->c;
        }
        Cell *t = s->cell;
        s->cell = s->other;
        s->other = t;
        s->alt = on;
        int rows[2000];
        memcpy(rows, s->row, sizeof rows);
        memcpy(s->row, s->otherRow, sizeof rows);
        memcpy(s->otherRow, rows, sizeof rows);
        if (on)
            clearAll(s);
        else {
            s->r = s->savedR;
            s->c = s->savedC;
        }
        s->wrap = false;
    }
}
static void csi(Screen *s, char f) {
    int p[32] = {0}, n = 0;
    bool given[32] = {0};
    char *q = s->par, lead = 0;
    s->par[s->npar] = 0;
    if (*q == '?' || *q == '>' || *q == '<' || *q == '=') lead = *q++;
    if (strpbrk(q, " !\"$'")) return;
    for (; n < 32; n++) {
        if (*q >= '0' && *q <= '9') {
            given[n] = true;
            long v = strtol(q, &q, 10);
            p[n] = v > 9999 ? 9999 : (int)v;
        }
        while (*q == ':' || (*q >= '0' && *q <= '9')) q++;
        if (*q != ';') {
            n++;
            break;
        }
        q++;
    }
    if (n > 32) n = 32;
    int a = p[0] ? p[0] : 1, b = p[1] ? p[1] : 1;
    if (lead == '?') {
        if (f == 'h' || f == 'l')
            for (int i = 0; i < n; i++) setMode(s, p[i], f == 'h');
        return;
    }
    if (lead == '>' && f == 'u') {
        if (s->kitty < 64) s->kitty++;
        s->flags = p[0];
        return;
    }
    if (lead == '<' && f == 'u') {
        s->kitty -= a;
        if (s->kitty < 0) s->kitty = 0;
        return;
    }
    if (lead) return;
    if (f != 'm') s->last = 0;
    switch (f) {
    case 'A':
        s->r -= a;
        if (s->r < 0) s->r = 0;
        s->wrap = false;
        break;
    case 'B':
    case 'e':
        s->r += a;
        if (s->r >= s->rows) s->r = s->rows - 1;
        s->wrap = false;
        break;
    case 'C':
    case 'a':
        s->c += a;
        if (s->c >= s->cols) s->c = s->cols - 1;
        s->wrap = false;
        break;
    case 'D':
        s->c -= a;
        if (s->c < 0) s->c = 0;
        s->wrap = false;
        break;
    case 'E':
        s->r += a;
        if (s->r >= s->rows) s->r = s->rows - 1;
        s->c = 0;
        s->wrap = false;
        break;
    case 'F':
        s->r -= a;
        if (s->r < 0) s->r = 0;
        s->c = 0;
        s->wrap = false;
        break;
    case 'G':
    case '`':
        s->c = a > s->cols ? s->cols - 1 : a - 1;
        s->wrap = false;
        break;
    case 'd':
        s->r = a > s->rows ? s->rows - 1 : a - 1;
        s->wrap = false;
        break;
    case 'H':
    case 'f':
        s->r = a > s->rows ? s->rows - 1 : a - 1;
        s->c = b > s->cols ? s->cols - 1 : b - 1;
        s->wrap = false;
        break;
    case 'J':
        if (p[0] == 0) {
            if (s->c == 0)
                clearRow(s, s->r);
            else
                blank(s, s->r, s->c, s->cols);
            for (int r = s->r + 1; r < s->rows; r++) clearRow(s, r);
        } else if (p[0] == 1) {
            for (int r = 0; r < s->r; r++) blank(s, r, 0, s->cols);
            blank(s, s->r, 0, s->c + 1);
        } else if (p[0] == 2)
            clearAll(s);
        break;
    case 'K':
        if (p[0] == 1)
            blank(s, s->r, 0, s->c + 1);
        else if (p[0] == 0 && s->c)
            blank(s, s->r, s->c, s->cols);
        else
            clearRow(s, s->r);
        break;
    case 'L':
        if (s->r >= s->top && s->r <= s->bottom) scroll(s, s->r, s->bottom, -a);
        break;
    case 'M':
        if (s->r >= s->top && s->r <= s->bottom) scroll(s, s->r, s->bottom, a);
        break;
    case 'S': scroll(s, s->top, s->bottom, a); break;
    case 'T': scroll(s, s->top, s->bottom, -a); break;
    case 'P':
    case '@':
    case 'X': {
        int k = a > s->cols - s->c ? s->cols - s->c : a;
        Cell *x = at(s, s->r, s->c);
        size_t rest = s->cols - s->c - k;
        if (f == 'P') {
            memmove(x, x + k, rest * sizeof *x);
            blank(s, s->r, s->cols - k, s->cols);
        } else if (f == '@') {
            memmove(x + k, x, rest * sizeof *x);
            blank(s, s->r, s->c, s->c + k);
        } else
            blank(s, s->r, s->c, s->c + k);
        break;
    }
    case 'r':
        s->top = given[0] ? a - 1 : 0;
        s->bottom = given[1] ? b - 1 : s->rows - 1;
        if (s->bottom >= s->rows) s->bottom = s->rows - 1;
        if (s->top >= s->bottom) {
            s->top = 0;
            s->bottom = s->rows - 1;
        }
        s->r = s->c = 0;
        s->wrap = false;
        break;
    case 's':
        s->savedR = s->r;
        s->savedC = s->c;
        break;
    case 'u':
        s->r = s->savedR;
        s->c = s->savedC;
        s->wrap = false;
        break;
    case 'm':
        for (int i = 0; i < n; i++) {
            if (p[i] == 38 || p[i] == 48 || p[i] == 58)
                i += i + 1 < n && p[i + 1] == 5 ? 2 : i + 1 < n && p[i + 1] == 2 ? 4 : 0;
            else if (p[i] == 2)
                s->dim = true;
            else if (p[i] == 0 || p[i] == 22)
                s->dim = false;
        }
    }
}
// What a repaint may give a terminal: one that decodes loosely would run an escape hidden here.
static void decoded(Screen *s) {
    uint32_t c = s->cp;
    if (c < s->least || (c >= 0xD800 && c <= 0xDFFF) || c > 0x10FFFF) c = 0xFFFD;
    if (c >= 0xA0) print(s, c); // below: C1 controls, which show nothing
}
static void feed(Screen *s, const uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        uint8_t c = b[i];
        switch (s->state) {
        case 0:
            if (s->need && (c & 0xC0) == 0x80) {
                s->cp = s->cp << 6 | (c & 63);
                if (--s->need == 0) decoded(s);
                break;
            }
            s->need = 0;
            if (c == 0x1B)
                s->state = 1;
            else if (c == '\r') {
                s->c = 0;
                s->wrap = false;
                s->last = 0;
            } else if (c == '\n' || c == 11 || c == 12) {
                lineFeed(s);
                s->last = 0;
            } else if (c == 8) {
                if (s->c) s->c--;
                s->wrap = false;
                s->last = 0;
            } else if (c == 9) {
                s->c = (s->c / 8 + 1) * 8;
                if (s->c >= s->cols) s->c = s->cols - 1;
                s->last = 0;
            } else if (c < 0x20 || c == 0x7F) {
            } else if (c < 0x80) {
                // Plain text over narrow cells, the most of any output, without the general case.
                if (!s->wrap && s->last < 0x80 && s->c + 2 < s->cols) {
                    Cell *x = at(s, s->r, s->c);
                    if (x->width == 1 && x[1].width == 1) {
                        *x = (Cell){1, 1, s->dim, {(char)c}};
                        s->c++;
                        s->last = c;
                        break;
                    }
                }
                print(s, c);
            } else if (c >= 0xF0) {
                s->cp = c & 7;
                s->least = 0x10000;
                s->need = 3;
            } else if (c >= 0xE0) {
                s->cp = c & 15;
                s->least = 0x800;
                s->need = 2;
            } else if (c >= 0xC0) {
                s->cp = c & 31;
                s->least = 0x80;
                s->need = 1;
            }
            break;
        case 1:
            s->state = 0;
            if (c == '[') {
                s->state = 2;
                s->npar = 0;
            } else if (c == ']' || c == 'P' || c == '_' || c == '^' || c == 'X')
                s->state = 3;
            else if (c == '(' || c == ')' || c == '*' || c == '+' || c == '#')
                s->state = 5;
            else if (c == '7') {
                s->savedR = s->r;
                s->savedC = s->c;
            } else if (c == '8') {
                s->r = s->savedR;
                s->c = s->savedC;
                s->wrap = false;
            } else if (c == 'M') {
                if (s->r == s->top)
                    scroll(s, s->top, s->bottom, -1);
                else if (s->r)
                    s->r--;
            } else if (c == 'D')
                lineFeed(s);
            else if (c == 'E') {
                s->c = 0;
                lineFeed(s);
            } else if (c == 'c') {
                clearAll(s);
                s->r = s->c = 0;
                s->dim = s->wrap = false;
                s->top = 0;
                s->bottom = s->rows - 1;
            }
            break;
        case 2:
            if (c >= 0x40 && c <= 0x7E) {
                s->state = 0;
                csi(s, c);
            } else if (c == 0x1B)
                s->state = 1;
            else if (s->npar < 255)
                s->par[s->npar++] = c;
            break;
        case 3:
            if (c == 7)
                s->state = 0;
            else if (c == 0x1B)
                s->state = 4;
            break;
        case 4: s->state = c == '\\' ? 0 : c == 0x1B ? 4 : 3; break;
        case 5: s->state = 0; break;
        }
    }
}
// The modes, every row and the cursor, for a terminal that has to show this from now on. Colours
// come back as the program draws. Not `whole`: output was missed, so a mode not seen here stays as the
// terminal has it. Caller frees.
static char *paint(Screen *s, bool whole, size_t *len) {
    size_t cap = (size_t)s->rows * (s->cols * 40 + 32) + 2048, n = 0;
    char *o = malloc(cap);
    if (!o) return NULL;
    bool cursor = false;
    n += sprintf(o + n, "\x1b[?2026l\x1b[0m\x1b[r");
    if (s->alt) n += sprintf(o + n, "\x1b[?1049h");
    for (int r = 0; r < s->rows; r++) {
        n += sprintf(o + n, "\x1b[%d;1H\x1b[0m\x1b[2K", r + 1);
        bool d = false;
        int end = s->cols;
        while (end && at(s, r, end - 1)->width == 1 && at(s, r, end - 1)->len == 1 && at(s, r, end - 1)->s[0] == ' ') end--;
        for (int c = 0; c < end; c++) {
            Cell *x = at(s, r, c);
            if (!x->width) continue;
            if (x->dim != d) {
                d = x->dim;
                n += sprintf(o + n, d ? "\x1b[2m" : "\x1b[0m");
            }
            if (x->len == LOST || !x->len)
                o[n++] = ' ';
            else {
                memcpy(o + n, x->s, x->len);
                n += x->len;
            }
        }
    }
    n += sprintf(o + n, "\x1b[0m\x1b[%d;%dr", s->top + 1, s->bottom + 1);
    if (whole) n += sprintf(o + n, "\x1b[<9u");
    if (whole && s->kitty) n += sprintf(o + n, "\x1b[>%du", s->flags);
    for (int i = 0; i < s->nmodes; i++) {
        int m = s->modes[i];
        if (m == 25) cursor = true;
        if (m == 25 && !whole) continue;
        if (m != 2026 && m != 1049 && m != 1047 && m != 47) n += sprintf(o + n, "\x1b[?%dh", m);
    }
    if (!cursor && whole) n += sprintf(o + n, "\x1b[?25l");
    n += sprintf(o + n, "\x1b[%d;%dH", s->r + 1, s->c + 1);
    *len = n;
    return o;
}
// Rows, dim marks, and the cursor's place last: what ClaudeComposer reads. Caller frees.
static char *dump(Screen *s, size_t *len) {
    size_t cap = (size_t)s->rows * s->cols * 40 + 64, n = 0;
    char *o = malloc(cap);
    if (!o) return NULL;
    for (int r = 0; r < s->rows; r++) {
        bool d = false;
        for (int c = 0; c < s->cols; c++) {
            Cell *x = at(s, r, c);
            if (!x->width) continue;
            if (x->dim != d) {
                d = x->dim;
                n += sprintf(o + n, d ? "\x1b[2m" : "\x1b[0m");
            }
            if (x->len == LOST) {
                memcpy(o + n, "\xEF\xBF\xBD", 3);
                n += 3;
            } else {
                memcpy(o + n, x->s, x->len);
                n += x->len;
            }
        }
        if (d) n += sprintf(o + n, "\x1b[0m");
        if (r < s->rows - 1) o[n++] = '\n';
    }
    n += sprintf(o + n, "\x1b[%d;%dH", s->r + 1, s->c + 1);
    *len = n;
    return o;
}
