#include "internal.h"
#include <string.h>

void os9_clear_history(os9_terminal *t)
{
    if (t) t->history_start = t->history_count = 0;
}

int os9_get_line(const os9_terminal *t, int32_t y, os9_line *out)
{
    if (!t || !out || y >= t->rows || y < -(int32_t)t->history_count) return OS9_INVALID;
    if (y < 0) {
        unsigned i = (t->history_start + (unsigned)((int32_t)t->history_count + y)) % OS9_HISTORY_LIMIT;
        *out = t->history[i];
    } else {
        *out = (os9_line){.width=t->columns};
        memcpy(out->cells,t->cells[y],t->columns * sizeof(os9_cell));
        memcpy(out->palette,t->palette,sizeof(out->palette));
    }
    return OS9_OK;
}

void os9_keep_top(os9_terminal *t)
{
    rect a = t->win.area;
    if (t->depth || a.x || a.y || a.w != t->columns) return;
    if (t->history_count == OS9_HISTORY_LIMIT) {
        t->history_start = (t->history_start + 1000) % OS9_HISTORY_LIMIT;
        t->history_count -= 1000;
    }
    unsigned i = (t->history_start + t->history_count++) % OS9_HISTORY_LIMIT;
    os9_get_line(t,0,&t->history[i]);
    ++t->scrolled_off;
}

uint32_t os9_unicode(uint8_t code)
{
    static const uint16_t low[] = {
        0xc7,0xfc,0xe9,0xe2,0xe4,0xe0,0xe5,0xe7,0xea,0xeb,0xe8,0xef,0xee,0xdf,0xc4,0xc5,
        0xf3,0xe6,0xc6,0xf4,0xf6,0xf8,0xfb,0xf9,0xd8,0xd6,0xdc,0xa7,0xa3,0xb1,0xb0,0x192
    };
    return code < 32 ? low[code] : code < 128 ? code : 0xfffd;
}

static size_t copy_rows(const os9_terminal *t, int x1, int y1, int x2, int y2, char *out)
{
    size_t n = 0;
    for (int y = y1; y <= y2; ++y) {
        os9_line line;
        os9_get_line(t,y,&line);
        int from = y == y1 ? x1 : 0;
        int end = y == y2 ? x2+1 : line.width;
        while (end > from && line.cells[end-1].code == ' ') --end;
        for (int x = from; x < end; ++x) {
            uint32_t c = os9_unicode(line.cells[x].code);
            if (c >= 128) {
                if (out) out[n] = (char)(0xc0 | (c >> 6));
                ++n;
                c = 0x80 | (c & 63);
            }
            if (out) out[n] = (char)c;
            ++n;
        }
        if (out) out[n] = y == y2 ? '\0' : '\n';
        ++n;
    }
    return n;
}

int os9_copy_text(const os9_terminal *t, int x1, int y1, int x2, int y2,
                  char *utf8, size_t capacity, size_t *needed)
{
    os9_line a, b;
    if (!needed || (!utf8 && capacity) || os9_get_line(t,y1,&a) || os9_get_line(t,y2,&b)
        || x1 < 0 || x1 >= a.width || x2 < 0 || x2 >= b.width) return OS9_INVALID;
    if (y1 > y2 || (y1 == y2 && x1 > x2)) {
        int x = x1, y = y1;
        x1 = x2; y1 = y2; x2 = x; y2 = y;
    }
    *needed = copy_rows(t,x1,y1,x2,y2,NULL);
    if (!utf8) return OS9_OK;
    if (capacity < *needed) return OS9_NO_SPACE;
    copy_rows(t,x1,y1,x2,y2,utf8);
    return OS9_OK;
}
