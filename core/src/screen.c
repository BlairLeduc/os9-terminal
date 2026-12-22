#include "internal.h"
#include <string.h>

static const os9_rgb native[16] = {
    {0,0,0}, {0,68,170}, {0,170,68}, {0,170,170},
    {170,34,34}, {170,34,170}, {170,102,0}, {204,204,204},
    {85,85,85}, {68,153,255}, {68,255,102}, {68,255,255},
    {255,85,85}, {255,102,255}, {255,238,68}, {255,255,255}
};
static const uint8_t coco[8] = {0x3f,0x09,0,0x12,0x24,0x36,0x2d,0x1b};

static uint8_t level(uint8_t c, int hi, int lo)
{
    return (((c >> hi) & 1) * 2 + ((c >> lo) & 1)) * 85;
}

static os9_rgb gime(uint8_t c)
{
    return (os9_rgb){level(c,5,2), level(c,4,1), level(c,3,0)};
}

static void palette(os9_terminal *t, bool use_coco)
{
    for (int i = 0; i < OS9_PALETTE_SIZE; ++i)
        t->palette[i] = t->default_palette[i] = use_coco ? gime(coco[i % 8]) : native[i];
}

static window new_window(rect r, uint8_t fg, uint8_t bg)
{
    return (window){.frame=r, .area=r, .fg=fg & 15, .bg=bg & 15, .cursor_on=true};
}

static os9_cell *row(os9_terminal *t, int y)
{
    return &t->cells[t->win.area.y + y][t->win.area.x];
}

static void erase(os9_terminal *t, int y, int x)
{
    os9_cell *cells = row(t, y);
    for (; x < t->win.area.w; ++x) cells[x] = (os9_cell){' ', t->win.fg, t->win.bg, 0};
}

static void clear(os9_terminal *t)
{
    for (int y = 0; y < t->win.area.h; ++y) erase(t, y, 0);
    t->win.x = t->win.y = 0;
}

void os9_reset(os9_terminal *t, uint8_t colour_set, uint8_t blue)
{
    if (!t || colour_set > OS9_COLOUR_COCO3 || blue > 1) return;
    bool use_coco = colour_set == OS9_COLOUR_COCO3;
    t->colour_set = colour_set;
    t->blue = blue;
    t->columns = 80;
    t->rows = 24;
    t->depth = 0;
    t->border = blue ? 1 : use_coco ? 2 : 0;
    t->win = new_window((rect){0,0,80,24}, use_coco ? 0 : 15, t->border);
    palette(t, use_coco);
    os9_drop_partial(t);
    clear(t);
}

static void copy_row(os9_terminal *t, int from, int to)
{
    memcpy(row(t,to), row(t,from), t->win.area.w * sizeof(os9_cell));
}

static void delete_row(os9_terminal *t, int y)
{
    for (; y + 1 < t->win.area.h; ++y) copy_row(t, y+1, y);
    erase(t, y, 0);
}

static void down(os9_terminal *t)
{
    if (t->win.y + 1 < t->win.area.h) ++t->win.y;
    else {
        os9_keep_top(t);
        delete_row(t, 0);
    }
}

static void right(os9_terminal *t)
{
    if (++t->win.x == t->win.area.w) {
        t->win.x = 0;
        down(t);
    }
}

void os9_character(os9_terminal *t, uint8_t byte)
{
    uint8_t code = byte;
    if (byte >= 0xc0) {
        code = (byte & 0xdf) - 0xc1;
        if (code > 0x19) code = '.';
    } else if (byte >= 0x80) {
        code = (byte & 0xef) - 0x90;
        if (code < 0x1a) code = '.';
    }
    code &= 0x7f;
    if (code == 0x7f) code = '_';
    window *w = &t->win;
    row(t,w->y)[w->x] = (os9_cell){code, w->reverse ? w->bg : w->fg,
                                        w->reverse ? w->fg : w->bg, w->flags};
    right(t);
}

void os9_control(os9_terminal *t, uint8_t byte)
{
    window *w = &t->win;
    switch (byte) {
    case 1: w->x = w->y = 0; break;
    case 3: erase(t,w->y,0); break;
    case 4: erase(t,w->y,w->x); break;
    case 6: right(t); break;
    case 7: ++t->bells; break;
    case 8:
        if (w->x) --w->x;
        else if (w->y) { --w->y; w->x = w->area.w - 1; }
        break;
    case 9: if (w->y) --w->y; break;
    case 10: down(t); break;
    case 11:
        erase(t,w->y,w->x);
        for (int y = w->y+1; y < w->area.h; ++y) erase(t,y,0);
        break;
    case 12: clear(t); break;
    case 13: w->x = 0; break;
    }
}

void os9_attribute(os9_terminal *t, uint8_t byte)
{
    window *w = &t->win;
    switch (byte) {
    case 0x20: case 0x21: w->reverse = byte == 0x20; break;
    case 0x22: w->flags |= OS9_CELL_UNDERLINE; break;
    case 0x23: w->flags &= ~OS9_CELL_UNDERLINE; break;
    case 0x24: w->flags |= OS9_CELL_BLINK; break;
    case 0x25: w->flags &= ~OS9_CELL_BLINK; break;
    case 0x30:
        for (int y = w->area.h-1; y > w->y; --y) copy_row(t,y-1,y);
        erase(t,w->y,0);
        break;
    case 0x31: delete_row(t,w->y); break;
    }
}

static rect read_rect(const uint8_t *p)
{
    return (rect){p[0],p[1],p[2],p[3]};
}

static bool fits(rect r, int w, int h)
{
    return r.w && r.h && r.x + r.w <= w && r.y + r.h <= h;
}

static void define_window(os9_terminal *t, const uint8_t *p)
{
    rect r = read_rect(p+1);
    int cols, rows = 24;
    bool existing = p[0] == 0 || p[0] == 255;
    switch (p[0]) {
    case 0: case 255: cols = t->columns; rows = t->rows; break;
    case 1: case 6: case 8: cols = 40; break;
    case 2: case 5: case 7: cols = 80; break;
    case 0x10: case 0x14: case 0x15: case 0x16: cols = 40; rows = 32; break;
    case 0x11: cols = 53; rows = 32; break;
    case 0x12: cols = 64; rows = 32; break;
    case 0x13: cols = 80; rows = 32; break;
    default: return;
    }
    if (!existing && rows == 24 && r.y + r.h == 25) {
        if (p[0] >= 5) rows = 25;
        else if (r.y == 0) r.h = 24;
    }
    if (!fits(r, cols, rows)) return;
    t->depth = 0;
    t->win = new_window(r, p[5], p[6]);
    if (!existing) {
        t->columns = cols;
        t->rows = rows;
        palette(t, p[0] < 0x10);
        t->border = p[7] & 15;
        for (int y = 0; y < rows; ++y)
            for (int x = 0; x < cols; ++x)
                t->cells[y][x] = (os9_cell){' ',0,t->win.bg,0};
    }
    clear(t);
}

static void open_overlay(os9_terminal *t, const uint8_t *p)
{
    rect r = read_rect(p+1);
    const window *root = t->depth ? &t->overlays[0].parent : &t->win;
    if (t->depth == OS9_MAX_OVERLAYS || !fits(r, root->frame.w, root->frame.h)) return;
    r.x += root->area.x;
    r.y += root->area.y;
    if (r.x >= t->columns || r.y >= t->rows) return;
    if (r.x + r.w > t->columns) r.w = t->columns - r.x;
    if (r.y + r.h > t->rows) r.h = t->rows - r.y;

    overlay *o = &t->overlays[t->depth++];
    o->parent = t->win;
    o->frame = r;
    o->saved = p[0] != 0;
    t->win.frame = t->win.area = r;
    t->win.x = t->win.y = 0;
    t->win.fg = p[5] & 15;
    t->win.bg = p[6] & 15;
    if (o->saved) {
        for (int y = 0; y < r.h; ++y)
            memcpy(o->under[y], &t->cells[r.y+y][r.x], r.w * sizeof(os9_cell));
        clear(t);
    }
}

static void close_overlay(os9_terminal *t)
{
    if (!t->depth) return;
    overlay *o = &t->overlays[--t->depth];
    rect r = o->frame;
    if (o->saved)
        for (int y = 0; y < r.h; ++y)
            memcpy(&t->cells[r.y+y][r.x], o->under[y], r.w * sizeof(os9_cell));
    t->win = o->parent;
}

static void working_area(window *w, rect r)
{
    if (!fits(r,w->frame.w,w->frame.h)) return;
    r.x += w->frame.x;
    r.y += w->frame.y;
    w->area = r;
    w->x = w->y = 0;
}

void os9_escape(os9_terminal *t, uint8_t code, const uint8_t *p)
{
    switch (code) {
    case 0x20: define_window(t,p); break;
    case 0x22: open_overlay(t,p); break;
    case 0x23: close_overlay(t); break;
    case 0x24: os9_reset(t,t->colour_set,t->blue); break;
    case 0x25: working_area(&t->win,read_rect(p)); break;
    case 0x30: memcpy(t->palette,t->default_palette,sizeof(t->palette)); break;
    case 0x31: t->palette[p[0] & 15] = gime(p[1]); break;
    case 0x32: t->win.fg = p[0] & 15; break;
    case 0x33: t->win.bg = p[0] & 15; break;
    case 0x34: t->border = p[0] & 15; break;
    case 0x60: if (p[0] < 16) t->palette[p[0]] = (os9_rgb){p[1],p[2],p[3]}; break;
    }
}
