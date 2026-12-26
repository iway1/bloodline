// One interactive shell per tab. The main loop pumps both ends without waiting, including
// while a command like "bloodline check" is waiting for that same loop to answer the socket.
#import "seat.h"
#import <AppKit/AppKit.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

extern char **environ;
enum { LINES = 1024, COLS = 512, ROWS = 128, INPUT = 65536 };

// Monochrome cells, with the last LINES lines in a ring. Keep the decoder across reads:
// neither a UTF-8 character nor a cursor movement has to arrive all at once.
static struct {
    uint32_t cells[LINES][COLS];
    int top, history, back, rows, cols, x, y;
    enum { TEXT, ESCAPE, CSI, STRING, STRING_ESC, CHARSET } mode;
    int arg[2], index;
    bool private, bracketed, hide;
    uint32_t code, minimum;
    int need;
    uint8_t input[INPUT];
    size_t pending;
    // `fd` is one more than the pseudo-terminal's number, so that a seat begins without one.
    int fd;
    pid_t pid;
} all[SEATS];
#define t all[bl_at]
#define master (t.fd - 1)
#define shell t.pid

static uint32_t *line(int y) { return t.cells[(t.top + y + LINES) % LINES]; }
static int clamp(int n, int lo, int hi) { return n < lo ? lo : n > hi ? hi : n; }

static void advance(void) {
    if (++t.y < t.rows) return;
    t.y--;
    t.top = (t.top + 1) % LINES;
    t.history = MIN(t.history + 1, LINES - t.rows);
    if (t.back) t.back = MIN(t.back + 1, t.history);
    memset(line(t.y), 0, sizeof t.cells[0]);
}

static void put(uint32_t c) {
    if (t.x >= t.cols) { t.x = 0; advance(); }
    line(t.y)[t.x++] = c;
}

// The cursor and erase operations used by zsh's line editor, clear, and progress displays.
static void control(int c) {
    int a = t.arg[0], n = MAX(1, a);
    if (t.private) {
        if (c == 'h' || c == 'l') {
            if (a == 2004) t.bracketed = c == 'h';
            if (a == 25) t.hide = c == 'l';
        }
        return;
    }
    switch (c) {
        case 'A': t.y = MAX(0, t.y - n); break;
        case 'B': t.y = MIN(t.rows - 1, t.y + n); break;
        case 'C': t.x = MIN(t.cols - 1, t.x + n); break;
        case 'D': t.x = MAX(0, t.x - n); break;
        case 'G': t.x = MIN(t.cols - 1, n - 1); break;
        case 'H': case 'f':
            t.y = MIN(t.rows - 1, n - 1);
            t.x = clamp(t.arg[1] - 1, 0, t.cols - 1);
            break;
        case 'J': case 'K': {
            int from = a == 0 ? t.x : 0, end = a == 1 ? MIN(t.x + 1, COLS) : COLS;
            memset(line(t.y) + from, 0, (end - from) * sizeof(uint32_t));
            if (c == 'J') {
                for (int i = 0; i < t.rows; i++)
                    if ((i < t.y && a != 0) || (i > t.y && a != 1)) memset(line(i), 0, sizeof t.cells[0]);
            }
            break;
        }
    }
}

static void receive(uint8_t c) {
    switch (t.mode) {
        case STRING: if (c == 7) t.mode = TEXT; else if (c == 27) t.mode = STRING_ESC; return;
        case STRING_ESC: t.mode = c == '\\' ? TEXT : STRING; return;
        case CHARSET: t.mode = TEXT; return;
        case ESCAPE:
            t.mode = TEXT;
            if (c == '[') { t.mode = CSI; t.arg[0] = t.arg[1] = t.index = 0; t.private = false; }
            else if (c == ']' || c == 'P') t.mode = STRING;
            else if (c == '(' || c == ')') t.mode = CHARSET;
            return;
        case CSI:
            if (c == '?') t.private = true;
            else if (c == ';') t.index = 1;
            else if (c >= '0' && c <= '9') t.arg[t.index] = MIN(9999, 10 * t.arg[t.index] + c - '0');
            else if (c >= 64) { control(c); t.mode = TEXT; }
            return;
        case TEXT: break;
    }
    if (t.need) {
        if ((c & 192) == 128) {
            t.code = t.code * 64 + (c & 63);
            if (!--t.need) put(t.code < t.minimum || t.code > 0x10ffff || (t.code >= 0xd800 && t.code <= 0xdfff) ? 0xfffd : t.code);
            return;
        }
        t.need = 0; put(0xfffd);
    }
    if (c == 27) t.mode = ESCAPE;
    else if (c == '\r') t.x = 0;
    else if (c == '\n') advance();
    else if (c == '\b') t.x = MAX(0, t.x - 1);
    else if (c == '\t') t.x = MIN(t.cols - 1, (t.x / 8 + 1) * 8);
    else if (c >= 32 && c < 127) put(c);
    else if (c >= 194 && c < 245) {
        t.need = c < 224 ? 1 : c < 240 ? 2 : 3;
        t.minimum = t.need == 1 ? 128 : t.need == 2 ? 2048 : 65536;
        t.code = c & (63 >> t.need);
    } else if (c >= 128) put(0xfffd);
}

void bl_term_close(void) {
    if (master >= 0) {
        pid_t fg = tcgetpgrp(master);
        if (fg > 0 && fg != getpgrp()) kill(-fg, SIGHUP);
        close(master); t.fd = 0;
    }
    if (shell > 0) {
        // Give zsh a chance to hang up its jobs. A shell that ignores HUP can't hold the editor open.
        kill(shell, SIGHUP);
        for (int i = 0; i < 20; i++) {
            if (waitpid(shell, NULL, WNOHANG) == shell) { shell = 0; return; }
            usleep(1000);
        }
        kill(shell, SIGKILL);
        while (waitpid(shell, NULL, 0) < 0 && errno == EINTR) {}
        shell = 0;
    }
}

int32_t bl_term_open(const uint8_t *dir, size_t dn, const uint8_t *root, size_t rn) {
    bl_term_close();
    memset(&t, 0, sizeof t);
    char folder[PATH_MAX], path[32768];
    const char *was = getenv("PATH"), *home = getenv("HOME");
    if (dn >= sizeof folder || rn >= PATH_MAX ||
        snprintf(path, sizeof path, "PATH=%.*s/target:%s:%s/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                 (int)rn, root, was ? was : "/usr/bin:/bin", home ? home : "") >= (int)sizeof path) return 0;
    memcpy(folder, dir, dn); folder[dn] = 0;
    // No interpolation of filenames into shell code, and no AppKit work after fork.
    char *args[] = {"env", path, "TERM=vt100", "PROMPT=%1~ %# ", "LC_CTYPE=UTF-8", "/bin/zsh", "-fi", NULL};
    int limit = getdtablesize();
    char **env = environ;
    int fd = -1;
    pid_t pid = forkpty(&fd, NULL, NULL, NULL);
    if (!pid) {
        signal(SIGPIPE, SIG_DFL);
        for (int i = 3; i < limit; i++) close(i);
        if (!chdir(folder)) execve("/usr/bin/env", args, env);
        _exit(127);
    }
    if (pid < 0) return 0;
    t.fd = fd + 1; shell = pid;
    fcntl(master, F_SETFD, FD_CLOEXEC);
    if (fcntl(master, F_SETFL, O_NONBLOCK) < 0) { bl_term_close(); return 0; }
    return 1;
}

void bl_term_paste(void) { @autoreleasepool {
    if (master < 0) return;
    NSString *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!s.length) return;
    // A paste cannot end its own bracket or submit a command at an unbracketed prompt.
    s = [s stringByReplacingOccurrencesOfString:@"\033" withString:@""];
    if (t.bracketed) s = [NSString stringWithFormat:@"\033[200~%@\033[201~", s];
    else s = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > INPUT - t.pending) { NSBeep(); return; }
    memcpy(t.input + t.pending, d.bytes, d.length); t.pending += d.length;
} }

/// 0 if unchanged, 1 for a new screen, -1 after the shell exits.
int32_t bl_term_poll(uint32_t cols, uint32_t rows, const uint8_t *input, size_t n, int32_t scroll, uint32_t *info, size_t count) {
    if (count < 4) return -1;
    if (master < 0) {
        t.back = clamp(t.back - scroll, 0, t.history);
        info[2] = t.back;
        return -1;
    }
    bool changed = false;
    int w = clamp(cols, 2, COLS), h = clamp(rows, 1, ROWS);
    if (w != t.cols || h != t.rows) {
        t.cols = w; t.x = MIN(t.x, w);
        for (int y = t.rows; y < h; y++) memset(line(y), 0, sizeof t.cells[0]);
        t.rows = h;
        while (t.y >= h) { t.y--; t.top = (t.top + 1) % LINES; t.history++; }
        t.history = MIN(t.history, LINES - h);
        struct winsize size = {.ws_col = w, .ws_row = h};
        ioctl(master, TIOCSWINSZ, &size);
        changed = true;
    }
    if (n > INPUT - t.pending) NSBeep();
    else if (n) { memcpy(t.input + t.pending, input, n); t.pending += n; }
    if (t.pending) {
        ssize_t sent = write(master, t.input, t.pending);
        if (sent > 0) { t.pending -= sent; memmove(t.input, t.input + sent, t.pending); }
        if (t.back) { t.back = 0; changed = true; }
    }
    // Leave time for playback and editor input even if a command prints forever.
    uint8_t buf[4096];
    for (int i = 0; i < 16; i++) {
        ssize_t got = read(master, buf, sizeof buf);
        if (got <= 0) {
            if (!got || (errno != EAGAIN && errno != EINTR)) { bl_term_close(); return -1; }
            if (waitpid(shell, NULL, WNOHANG) == shell) { shell = 0; bl_term_close(); return -1; }
            break;
        }
        for (ssize_t j = 0; j < got; j++) receive(buf[j]);
        changed = true;
    }
    t.back = clamp(t.back - scroll, 0, t.history);
    info[0] = MIN(t.x, w - 1); info[1] = t.y; info[2] = t.back; info[3] = t.hide;
    return changed || scroll;
}

uint64_t bl_term_line(uint32_t y, uint8_t *out, size_t cap) { @autoreleasepool {
    if (y >= (uint32_t)t.rows) return 0;
    uint32_t *row = line((int)y - t.back), cells[COLS];
    int end = t.cols;
    while (end && (!row[end - 1] || row[end - 1] == ' ')) end--;
    if (!end) return 0;
    for (int i = 0; i < end; i++) cells[i] = row[i] ?: ' ';
    NSString *s = [[NSString alloc] initWithBytes:cells length:end * sizeof *cells encoding:NSUTF32LittleEndianStringEncoding];
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!d.length || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length); return d.length;
} }
