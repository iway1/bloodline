// Stands in for the editor: keeps running while the clip's code is swapped under it.
// "load <file>" opens a new version, "draw <seconds>" draws the newest one.
// Both answer with one line: how many shapes, a sum over all of them, and milliseconds.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

typedef struct { uint32_t kind, text; float v[9]; } Shape;
typedef uint32_t (*Draw)(float t, float w, float h, Shape *out, size_t n);
static Shape shapes[4096];

static double ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }

int main(void) {
    char line[4096]; Draw draw = NULL; float at = 1.5f;
    while (fgets(line, sizeof line, stdin)) {
        line[strcspn(line, "\n")] = 0;
        double from = ms();
        if (!strncmp(line, "load ", 5)) {
            void *lib = dlopen(line + 5, RTLD_NOW | RTLD_LOCAL);
            Draw next = lib ? (Draw)dlsym(lib, "clip_draw") : NULL;
            if (!next) { printf("error %s\n", dlerror()); fflush(stdout); continue; }
            draw = next; // the old version stays open, since closing it could pull code from under a frame
        } else if (!strncmp(line, "draw ", 5)) sscanf(line + 5, "%f", &at);
        uint32_t n = draw ? draw(at, 1920, 1080, shapes, 4096) : 0;
        double sum = 0;
        for (uint32_t i = 0; i < n; i++) for (int k = 0; k < 9; k++) sum += shapes[i].v[k] * (k + 1);
        printf("%u %.3f %.3f\n", n, sum, ms() - from); fflush(stdout);
    }
}
