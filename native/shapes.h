// What a clip draws, as C sees it. The same as in `bl/bl.blood` and `app/shapes.blood`.
#pragma once
#include <stdint.h>
typedef struct { uint32_t kind, at, len, flags; float x, y, w, h, round, r, g, b, a, e, f, k; } Shape;
typedef struct { uint32_t kind, at, len, more; float value, from, to, pad; } Control;
enum { SLOTS = 64, MOST_SHAPES = 4096, MOST_WORDS = 1 << 16, MOST_CONTROLS = 64 };
_Static_assert(sizeof(Shape) == 64 && sizeof(Control) == 32, "the sizes that Blood has");
