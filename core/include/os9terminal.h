#ifndef OS9TERMINAL_H
#define OS9TERMINAL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum os9_result { OS9_OK, OS9_INVALID, OS9_UNSUPPORTED, OS9_BUSY,
                  OS9_EMPTY, OS9_NO_SPACE, OS9_NO_MEMORY };
enum os9_colour_set { OS9_COLOUR_PICOCALC, OS9_COLOUR_COCO3 };
enum os9_cell_flags { OS9_CELL_UNDERLINE = 1, OS9_CELL_BLINK = 2 };
enum os9_modifier { OS9_MOD_SHIFT = 1, OS9_MOD_CONTROL = 2, OS9_MOD_ALT = 4 };
enum os9_key_id {
    OS9_KEY_CHARACTER, OS9_KEY_ENTER, OS9_KEY_BACKSPACE, OS9_KEY_DELETE, OS9_KEY_TAB, OS9_KEY_ESCAPE,
    OS9_KEY_UP, OS9_KEY_DOWN, OS9_KEY_LEFT, OS9_KEY_RIGHT, OS9_KEY_HOME, OS9_KEY_END,
    OS9_KEY_PAGE_UP, OS9_KEY_PAGE_DOWN, OS9_KEY_F1, OS9_KEY_F2
};
enum { OS9_INTERRUPT = 3, OS9_QUIT = 5, OS9_TX_LIMIT = 120,
       OS9_MAX_COLUMNS = 80, OS9_MAX_ROWS = 32, OS9_PALETTE_SIZE = 16,
       OS9_MAX_OVERLAYS = 32, OS9_HISTORY_LIMIT = 10000 };

typedef struct os9_terminal os9_terminal;
typedef struct { uint8_t code, fg, bg, flags; } os9_cell;
typedef struct { uint8_t r, g, b; } os9_rgb;
typedef struct {
    uint8_t width;
    os9_cell cells[OS9_MAX_COLUMNS];
    os9_rgb palette[16];
} os9_line;
typedef struct {
    uint8_t columns, rows, cursor_x, cursor_y, cursor_on, border;
    uint8_t area_x, area_y, area_width, area_height, mid_code;
    uint32_t history_count;
    uint64_t scrolled_off, bells;
} os9_screen_info;
typedef struct {
    size_t count;
    uint8_t bytes[OS9_TX_LIMIT];
} os9_tx;

os9_terminal *os9_create(uint8_t colour_set, uint8_t blue);
void os9_destroy(os9_terminal *t);
/* Reset the live display and parser. History and lifetime counters survive. */
void os9_reset(os9_terminal *t, uint8_t colour_set, uint8_t blue);
void os9_drop_partial(os9_terminal *t);
void os9_clear_history(os9_terminal *t);
/* A feed issues at most one paste piece. Queue it before feeding the next read. */
int os9_feed(os9_terminal *t, const uint8_t *data, size_t n, os9_tx *out);
int os9_info(const os9_terminal *t, os9_screen_info *out);
int os9_get_line(const os9_terminal *t, int32_t y, os9_line *out);
uint32_t os9_unicode(uint8_t code);
/* Negative rows index history. Copy capacity includes the trailing NUL. */
int os9_copy_text(const os9_terminal *t, int x1, int y1, int x2, int y2,
                  char *utf8, size_t capacity, size_t *needed);
int os9_key(uint16_t key, uint8_t ascii, uint8_t modifiers, uint8_t *byte);
int os9_paste_begin(os9_terminal *t, const uint8_t *text, size_t n, os9_tx *out);
int os9_paste_skip_echo(os9_terminal *t, os9_tx *out);
void os9_paste_cancel(os9_terminal *t);
int os9_paste_status(const os9_terminal *t, size_t *sent, size_t *total);

#ifdef __cplusplus
}
#endif
#endif
