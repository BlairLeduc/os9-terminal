#ifndef OS9_INTERNAL_H
#define OS9_INTERNAL_H

#include "os9terminal.h"
#include <stdbool.h>

typedef struct { int x, y, w, h; } rect;
typedef struct {
    rect frame, area;
    int x, y;
    uint8_t fg, bg, flags;
    bool reverse, cursor_on;
} window;

typedef struct {
    window parent;
    rect frame;
    bool saved;
    os9_cell under[OS9_MAX_ROWS][OS9_MAX_COLUMNS];
} overlay;

enum parse_state { IDLE, CURSOR_X, CURSOR_Y, CURSOR_SWITCH, ATTRIBUTE, ESCAPE, PARAMS, SKIP };
typedef struct {
    enum parse_state state;
    uint8_t code, need, got, params[12];
    unsigned remaining;
} parser;

typedef struct { uint64_t words[2]; } prefix_bits;
typedef struct {
    size_t total, sent, parts, piece_remaining;
    unsigned returns, text_count, seen_count, previous_count;
    bool line_ends, complete, previous_valid;
    uint8_t *data;
    uint8_t text[OS9_TX_LIMIT], seen[255], previous[255];
    prefix_bits now[3], ended[3];
} paste;

struct os9_terminal {
    uint8_t columns, rows, border, colour_set, blue;
    os9_rgb palette[16], default_palette[16];
    os9_cell cells[OS9_MAX_ROWS][OS9_MAX_COLUMNS];
    uint64_t scrolled_off, bells;
    unsigned depth, history_start, history_count;
    window win;
    overlay overlays[OS9_MAX_OVERLAYS];
    parser parse;
    paste paste;
    os9_line history[OS9_HISTORY_LIMIT];
};

void os9_keep_top(os9_terminal *t);
bool os9_parse(os9_terminal *t, uint8_t byte, uint8_t *observation);
void os9_character(os9_terminal *t, uint8_t byte);
void os9_control(os9_terminal *t, uint8_t byte);
void os9_attribute(os9_terminal *t, uint8_t byte);
void os9_escape(os9_terminal *t, uint8_t code, const uint8_t *p);
void os9_observe_echo(os9_terminal *t, uint8_t byte, os9_tx *out);

#endif
