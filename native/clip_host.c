// Runs the clips, in a process of its own beside the editor. A clip that crashes or never ends takes only
// this process along: the editor starts a new one and goes on without that clip.
//
// It reads requests from standard input and answers on standard output. Both begin with two numbers, what it
// is about and how many bytes follow. Request 1 loads a library: a slot, then its path. Request 2 draws: a
// slot, then time, length, width and height, then where the controls stand. An answer's first number is 0 when
// all went well. Otherwise the bytes say what's wrong.
#ifdef __APPLE__
#include "load_mac.h"
#else
#include <dlfcn.h>
#endif
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "shapes.h"

typedef void (*Draw)(const float *, size_t, const uint8_t *, size_t, Shape *, size_t, uint8_t *, size_t, Control *, size_t, uint32_t *, size_t);
typedef struct { Draw draw; uint32_t (*trap)(void); const char *(*why)(void);
#ifdef __APPLE__
    Image image;
#endif
} Slot;
static Slot slots[SLOTS];
static uint8_t in[1 << 16], out[8 + 12 + MOST_SHAPES * sizeof(Shape) + MOST_WORDS + MOST_CONTROLS * sizeof(Control)];
static Shape shapes[MOST_SHAPES]; static uint8_t words[MOST_WORDS]; static Control controls[MOST_CONTROLS];

static void get(void *to, size_t n) { uint8_t *p = to; while (n) { ssize_t r = read(0, p, n); if (r <= 0) _exit(0); p += r; n -= (size_t)r; } }
static void put(uint32_t what, size_t n) {
    uint32_t head[2] = {what, (uint32_t)n}; memcpy(out, head, 8);
    for (size_t at = 0; at < n + 8;) { ssize_t r = write(1, out + at, n + 8 - at); if (r <= 0) _exit(0); at += (size_t)r; }
}
static void say(const char *why) { size_t n = strlen(why); if (n > 4000) n = 4000; memcpy(out + 8, why, n); put(1, n); }

static void load(Slot *s, const char *path) {
#ifdef __APPLE__
    char room[300]; Image next; const char *bad = image_open(&next, path, room, sizeof room);
    if (bad) { say(bad); return; }
    Draw draw = (Draw)image_symbol(&next, "clip_draw");
    if (!draw) { image_close(&next); say("it has no draw function"); return; }
    image_close(&s->image); s->image = next;
    s->trap = (uint32_t (*)(void))image_symbol(&next, "blood_last_trap_code"); s->why = (const char *(*)(void))image_symbol(&next, "blood_last_trap_msg");
#else
    void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!lib) { say(dlerror()); return; }
    Draw draw = (Draw)dlsym(lib, "clip_draw");
    if (!draw) { say("it has no draw function"); return; }
    s->trap = (uint32_t (*)(void))dlsym(lib, "blood_last_trap_code"); s->why = (const char *(*)(void))dlsym(lib, "blood_last_trap_msg");
#endif
    s->draw = draw; put(0, 0);
}

// A script that runs out of stack or reads where it shouldn't ends this process. The editor notices. Without
// this, macOS would write a crash report each time, and scripts that are being written crash often.
static void gone(int which) { (void)which; _exit(70); }

int main(void) {
    static uint8_t room[1 << 16];
    sigaltstack(&(stack_t){.ss_sp = room, .ss_size = sizeof room}, NULL);
    struct sigaction on = {.sa_handler = gone, .sa_flags = SA_ONSTACK}; sigemptyset(&on.sa_mask);
    for (int i = 0; i < 6; i++) sigaction((int[]){SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT}[i], &on, NULL);
    for (;;) {
        uint32_t head[2], slot; get(head, 8);
        if (head[1] < 4 || head[1] >= sizeof in) return 1;
        get(in, head[1]); in[head[1]] = 0; memcpy(&slot, in, 4);
        if (slot >= SLOTS) { say("no such slot"); continue; }
        Slot *s = &slots[slot];
        if (head[0] == 1) { load(s, (const char *)in + 4); continue; }
        if (head[1] < 20 || !s->draw) { say("nothing is loaded"); continue; }
        float time[4]; memcpy(time, in + 4, 16);
        uint32_t n[3] = {0};
        s->draw(time, 4, in + 20, head[1] - 20, shapes, MOST_SHAPES, words, MOST_WORDS, controls, MOST_CONTROLS, n, 3);
        if (s->trap && s->trap()) { const char *why = s->why ? s->why() : NULL; say(why && *why ? why : "it stopped in the middle of a frame"); continue; }
        uint8_t *p = out + 8;
        memcpy(p, n, 12); p += 12;
        memcpy(p, shapes, n[0] * sizeof *shapes); p += n[0] * sizeof *shapes;
        memcpy(p, words, n[1]); p += n[1];
        memcpy(p, controls, n[2] * sizeof *controls); p += n[2] * sizeof *controls;
        put(0, (size_t)(p - out) - 8);
    }
}
