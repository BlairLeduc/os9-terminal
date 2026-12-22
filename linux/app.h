#ifndef OS9_LINUX_APP_H
#define OS9_LINUX_APP_H

#include <gtk/gtk.h>
#include "os9terminal.h"
#include "tty.h"

typedef struct { uint64_t line; int column; } point;
typedef struct {
    double x, y, width, height, cell_w, cell_h, scale;
} grid;
typedef struct {
    GtkApplication *application;
    GtkWindow *window;
    GtkWidget *drawing, *port, *devices, *speed_list, *connect, *status;
    GtkWidget *paste_box, *progress, *paste_wait;
    GtkAdjustment *scrollbar;
    GtkIMContext *im;
    GPtrArray *ports;
    char *path, *settings_path;
    char *reason;
    tty_link link;
    os9_terminal *terminal;
    os9_screen_info screen;
    unsigned tick, refresh;
    int speed;
    uint8_t colours, blue;
    gboolean launch, requested, silent, blind_mode, clipboard_pending, closing;
    gboolean manual_path, editing_device_list;
    guint64 generation;
    gint64 echo_due, blind_due;
    GCancellable *clipboard;
    gboolean anchored, selecting, selected, dragging, blink_visible, blink_on;
    uint64_t top;
    point first, last, drag_anchor;
    double mouse_x, mouse_y, wheel;
    grid view;
} app;

void display_setup(app *a);
void display_redraw(app *a);
void display_scroll(app *a, int lines);
void display_live(app *a);
void display_select_all(app *a);
void display_copy(app *a);
void display_receive(app *a, const uint8_t *bytes, size_t count, os9_tx *out);
void display_tick(app *a);
void app_actions(app *a);
void app_key(app *a, uint16_t key, uint8_t ascii, uint8_t modifiers);

#endif
