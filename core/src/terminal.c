#include "internal.h"
#include <stdlib.h>

os9_terminal *os9_create(uint8_t colour_set, uint8_t blue)
{
    if (colour_set > OS9_COLOUR_COCO3 || blue > 1) return NULL;
    os9_terminal *t = calloc(1, sizeof(*t));
    if (t) os9_reset(t, colour_set, blue);
    return t;
}

void os9_destroy(os9_terminal *t)
{
    os9_paste_cancel(t);
    free(t);
}

void os9_drop_partial(os9_terminal *t)
{
    if (t) t->parse = (parser){0};
}

int os9_feed(os9_terminal *t, const uint8_t *data, size_t n, os9_tx *out)
{
    if (out) out->count = 0;
    if (!t || (!data && n) || !out) return OS9_INVALID;
    for (size_t i = 0; i < n; ++i) {
        uint8_t observation;
        if (os9_parse(t, data[i], &observation) && !out->count && t->paste.data)
            os9_observe_echo(t, observation, out);
    }
    return OS9_OK;
}

int os9_info(const os9_terminal *t, os9_screen_info *out)
{
    if (!t || !out) return OS9_INVALID;
    rect a = t->win.area;
    *out = (os9_screen_info){
        t->columns, t->rows, a.x + t->win.x, a.y + t->win.y,
        t->win.cursor_on, t->border, a.x, a.y, a.w, a.h, t->parse.state != IDLE,
        t->history_count, t->scrolled_off, t->bells
    };
    return OS9_OK;
}
