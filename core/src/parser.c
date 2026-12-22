#include "internal.h"

/* Entries hold argument count plus one so unknown commands have value zero. */
static const uint8_t lengths[256] = {
    [0x20]=8, [0x21]=1, [0x22]=8, [0x23]=1, [0x24]=1, [0x25]=5,
    [0x29]=5, [0x2a]=3, [0x2b]=10, [0x2c]=11, [0x2d]=7, [0x2e]=3, [0x2f]=2,
    [0x30]=1, [0x31]=3, [0x32]=2, [0x33]=2, [0x34]=2, [0x35]=2, [0x36]=2,
    [0x39]=3, [0x3a]=3, [0x3c]=2, [0x3d]=2, [0x3f]=2,
    [0x40]=5, [0x41]=5, [0x42]=5, [0x43]=5, [0x44]=5, [0x45]=5,
    [0x46]=5, [0x47]=5, [0x48]=5, [0x49]=5, [0x4a]=5, [0x4b]=5,
    [0x4e]=5, [0x4f]=1, [0x50]=3, [0x51]=5, [0x52]=13, [0x53]=3, [0x54]=5,
    [0x60]=5, [0x61]=3, [0x62]=3, [0x63]=3
};

bool os9_parse(os9_terminal *t, uint8_t b, uint8_t *observation)
{
    parser *p = &t->parse;
    *observation = 0;
    switch (p->state) {
    case IDLE:
        switch (b) {
        case 2: p->state = CURSOR_X; return false;
        case 5: p->state = CURSOR_SWITCH; return false;
        case 0x1f: p->state = ATTRIBUTE; return false;
        case 0x1b: p->state = ESCAPE; return false;
        default:
            if (b >= 0x20) os9_character(t, b);
            else os9_control(t, b);
            if (b >= 0x20 || b == 13) *observation = b;
            return true;
        }
    case CURSOR_X:
        p->code = b;
        p->state = CURSOR_Y;
        return false;
    case CURSOR_Y: {
        int x = (uint8_t)(p->code - 0x20), y = (uint8_t)(b - 0x20);
        if (x < t->win.area.w && y < t->win.area.h) {
            t->win.x = x;
            t->win.y = y;
        }
        break;
    }
    case CURSOR_SWITCH: t->win.cursor_on = b != 0x20; break;
    case ATTRIBUTE: os9_attribute(t, b); break;
    case ESCAPE:
        if (!lengths[b]) {
            p->state = IDLE;
            return false;
        }
        if (lengths[b] == 1) {
            p->state = IDLE;
            os9_escape(t, b, NULL);
            return true;
        }
        p->code = b;
        p->need = lengths[b] - 1;
        p->got = 0;
        p->state = PARAMS;
        return false;
    case PARAMS:
        p->params[p->got++] = b;
        if (p->code == 0x20 && p->got == 1 && b != 0 && b != 255) ++p->need;
        if (p->got < p->need) return false;
        if (p->code == 0x2b) {
            p->remaining = ((unsigned)p->params[7] << 8) | p->params[8];
            if (p->remaining) {
                p->state = SKIP;
                return true;
            }
        }
        os9_escape(t, p->code, p->params);
        break;
    case SKIP:
        if (!--p->remaining) p->state = IDLE;
        return false;
    }
    p->state = IDLE;
    return true;
}
