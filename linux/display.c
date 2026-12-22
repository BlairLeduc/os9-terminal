#include "app.h"
#include <math.h>
#include <string.h>

static int offset(const app *a)
{
    if (!a->anchored || a->top >= a->screen.scrolled_off) return 0;
    return (int)MIN(a->screen.scrolled_off - a->top,a->screen.history_count);
}

static int relative(const app *a, uint64_t line)
{
    return line < a->screen.scrolled_off ? -(int)(a->screen.scrolled_off-line)
                                        : (int)(line-a->screen.scrolled_off);
}

static gboolean precedes(point a, point b)
{
    return a.line < b.line || (a.line == b.line && a.column < b.column);
}

static void ordered(const app *a, point *start, point *end)
{
    gboolean forward = precedes(a->first,a->last);
    *start = forward ? a->first : a->last;
    *end = forward ? a->last : a->first;
}

static gboolean selected(const app *a, point p)
{
    point start, end;
    ordered(a,&start,&end);
    return a->selected && !precedes(p,start) && !precedes(end,p);
}

static void validate(app *a)
{
    point start, end;
    ordered(a,&start,&end);
    uint64_t live = a->screen.scrolled_off;
    if (a->selected && (start.line < live - a->screen.history_count || end.line >= live + a->screen.rows))
        a->selected = a->selecting = FALSE;
}

void display_redraw(app *a)
{
    os9_info(a->terminal,&a->screen);
    validate(a);
    double count = a->screen.history_count;
    gtk_adjustment_configure(a->scrollbar,count-offset(a),0,count+a->screen.rows,1,
                             a->screen.rows-1,a->screen.rows);
    app_actions(a);
    gtk_widget_queue_draw(a->drawing);
}

static void set_offset(app *a, int lines)
{
    lines = CLAMP(lines,0,(int)a->screen.history_count);
    a->anchored = lines != 0;
    a->top = a->screen.scrolled_off - lines;
    display_redraw(a);
}

void display_live(app *a) { set_offset(a,0); }
void display_scroll(app *a, int lines) { set_offset(a,offset(a)+lines); }

static void scrollbar_changed(GtkAdjustment *adjustment, app *a)
{
    int lines = a->screen.history_count - (int)round(gtk_adjustment_get_value(adjustment));
    if (lines != offset(a)) set_offset(a,lines);
}

static gboolean scroll(GtkEventControllerScroll *controller, double dx, double dy, app *a)
{
    (void)controller;
    (void)dx;
    a->wheel += dy;
    int lines = (int)a->wheel;
    if (lines) {
        a->wheel -= lines;
        display_scroll(a,-3*lines);
    }
    return TRUE;
}

static gboolean same_selection_row(const os9_line *before, const os9_line *after,
                                   int from, int end)
{
    if (before->width != after->width) return FALSE;
    for (int x = from; x <= end; ++x) {
        os9_cell cell = before->cells[x];
        if (memcmp(&cell,&after->cells[x],sizeof(cell)) ||
            memcmp(&before->palette[cell.fg],&after->palette[cell.fg],sizeof(os9_rgb)) ||
            memcmp(&before->palette[cell.bg],&after->palette[cell.bg],sizeof(os9_rgb))) return FALSE;
    }
    return TRUE;
}

void display_receive(app *a, const uint8_t *bytes, size_t count, os9_tx *out)
{
    os9_screen_info old = a->screen;
    os9_line saved[OS9_MAX_ROWS];
    point start, end;
    ordered(a,&start,&end);
    uint64_t first = MAX(start.line,old.scrolled_off);
    uint64_t last = MIN(end.line,old.scrolled_off+old.rows-1);
    if (a->selected)
        for (uint64_t line = first; line <= last; ++line)
            os9_get_line(a->terminal,(int)(line-old.scrolled_off),&saved[line-old.scrolled_off]);
    os9_feed(a->terminal,bytes,count,out);
    os9_info(a->terminal,&a->screen);
    validate(a);
    if (a->selected) {
        for (uint64_t line = first; line <= last; ++line) {
            os9_line after, *before = &saved[line-old.scrolled_off];
            int from = line == start.line ? start.column : 0;
            int to = line == end.line ? end.column : before->width-1;
            if (os9_get_line(a->terminal,relative(a,line),&after) ||
                !same_selection_row(before,&after,from,to)) {
                a->selected = a->selecting = FALSE;
                break;
            }
        }
    }
    if (a->screen.bells != old.bells)
        gdk_display_beep(gtk_widget_get_display(a->drawing));
    display_redraw(a);
}

static void colour(cairo_t *cr, os9_rgb c)
{
    cairo_set_source_rgb(cr,c.r/255.,c.g/255.,c.b/255.);
}

static double snap(double value, int scale) { return round(value*scale)/scale; }

static void draw(GtkDrawingArea *drawing, cairo_t *cr, int width, int height, gpointer data)
{
    app *a = data;
    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *font = pango_font_description_from_string("Monospace");
    pango_font_description_set_absolute_size(font,20*PANGO_SCALE);
    pango_layout_set_font_description(layout,font);
    pango_font_description_free(font);
    pango_layout_set_text(layout,"M",1);
    int cw, ch;
    pango_layout_get_size(layout,&cw,&ch);
    double glyph_w = MAX(cw,1)/(double)PANGO_SCALE, glyph_h = MAX(ch,1)/(double)PANGO_SCALE;
    int scale = gtk_widget_get_scale_factor(GTK_WIDGET(drawing));
    int back = offset(a);
    uint64_t top = a->screen.scrolled_off-back;
    os9_line lines[OS9_MAX_ROWS];
    int columns = a->screen.columns;
    for (int row = 0; row < a->screen.rows; ++row) {
        os9_get_line(a->terminal,row-back,&lines[row]);
        columns = MAX(columns,lines[row].width);
    }
    double factor = MIN(MAX(width-12,1)/(columns*glyph_w),MAX(height-12,1)/(a->screen.rows*glyph_h));
    grid g = {.cell_w=glyph_w*factor,.cell_h=glyph_h*factor,.scale=factor};
    g.width = g.cell_w*columns;
    g.height = g.cell_h*a->screen.rows;
    g.x = snap((width-g.width)/2,scale);
    g.y = snap((height-g.height)/2,scale);
    a->view = g;
    os9_line live;
    if (back < a->screen.rows) live.palette[a->screen.border] = lines[back].palette[a->screen.border];
    else os9_get_line(a->terminal,0,&live);
    colour(cr,live.palette[a->screen.border]);
    cairo_paint(cr);
    gboolean blink_on = ((g_get_monotonic_time()/146500) % 2) == 0;
    a->blink_on = blink_on;
    a->blink_visible = FALSE;

    for (int y = 0; y < a->screen.rows; ++y) {
        const os9_line *line = &lines[y];
        double left = g.x + (columns-line->width)*g.cell_w/2;
        double y1 = snap(g.y+y*g.cell_h,scale), y2 = snap(g.y+(y+1)*g.cell_h,scale);
        for (int x = 0; x < line->width; ++x) {
            os9_cell cell = line->cells[x];
            double x1 = snap(left+x*g.cell_w,scale), x2 = snap(left+(x+1)*g.cell_w,scale);
            gboolean cursor = a->screen.cursor_on && y-back == a->screen.cursor_y && x == a->screen.cursor_x;
            gboolean highlight = selected(a,(point){top+y,x});
            if (cursor != highlight) {
                uint8_t fg = cell.fg;
                cell.fg = cell.bg;
                cell.bg = fg;
            }
            if (highlight && cell.fg == cell.bg) {
                cairo_set_source_rgb(cr,0.24,0.40,0.65);
            } else {
                colour(cr,line->palette[cell.bg]);
            }
            cairo_rectangle(cr,x1,y1,x2-x1,y2-y1);
            cairo_fill(cr);
            if (cell.flags & OS9_CELL_BLINK) {
                a->blink_visible = TRUE;
                if (!blink_on) continue;
            }
            if (cell.code == ' ' && !(cell.flags & OS9_CELL_UNDERLINE)) continue;
            cairo_save(cr);
            cairo_rectangle(cr,x1,y1,x2-x1,y2-y1);
            cairo_clip(cr);
            colour(cr,line->palette[cell.fg]);
            if (cell.code != ' ') {
                char utf8[6];
                int length = g_unichar_to_utf8(os9_unicode(cell.code),utf8);
                pango_layout_set_text(layout,utf8,length);
                cairo_translate(cr,x1,y1);
                cairo_scale(cr,factor,factor);
                pango_cairo_show_layout(cr,layout);
            }
            cairo_restore(cr);
            if (cell.flags & OS9_CELL_UNDERLINE) {
                cairo_rectangle(cr,x1,y2-1./scale,x2-x1,1./scale);
                colour(cr,line->palette[cell.fg]);
                cairo_fill(cr);
            }
        }
    }
    g_object_unref(layout);
}

static point hit(app *a, double x, double y)
{
    grid g = a->view;
    int back = offset(a), r = 0, column = 0;
    if (g.cell_h > 0)
        r = (int)CLAMP(floor((y-g.y)/g.cell_h),0,a->screen.rows-1);
    os9_line line;
    os9_get_line(a->terminal,r-back,&line);
    if (g.cell_w > 0) {
        double left = g.x+(g.width-line.width*g.cell_w)/2;
        column = (int)CLAMP(floor((x-left)/g.cell_w),0,line.width-1);
    }
    return (point){a->screen.scrolled_off-back+r,column};
}

static gboolean word(uint8_t code)
{
    return code < 32 || g_ascii_isalnum(code) || strchr("_-./~:",code) != NULL;
}

static void pressed(GtkGestureClick *gesture, int clicks, double x, double y, app *a)
{
    (void)gesture;
    gtk_widget_grab_focus(a->drawing);
    a->first = a->last = a->drag_anchor = hit(a,x,y);
    a->mouse_x = x;
    a->mouse_y = y;
    a->selecting = TRUE;
    a->dragging = FALSE;
    a->selected = clicks > 1;
    if (a->selected) {
        os9_line line;
        os9_get_line(a->terminal,relative(a,a->first.line),&line);
        if (clicks >= 3) {
            a->first.column = 0;
            a->last.column = line.width-1;
        } else {
            gboolean type = word(line.cells[a->first.column].code);
            while (a->first.column && word(line.cells[a->first.column-1].code) == type) --a->first.column;
            while (a->last.column+1 < line.width && word(line.cells[a->last.column+1].code) == type) ++a->last.column;
        }
    }
    display_redraw(a);
}

static void released(GtkGestureClick *gesture, int clicks, double x, double y, app *a)
{
    (void)gesture;
    (void)clicks;
    (void)x;
    (void)y;
    a->selecting = FALSE;
}

static void motion(GtkEventControllerMotion *controller, double x, double y, app *a)
{
    (void)controller;
    a->mouse_x = x;
    a->mouse_y = y;
    if (!a->selecting) return;
    point p = hit(a,x,y);
    if (precedes(p,a->drag_anchor) || precedes(a->drag_anchor,p)) a->dragging = TRUE;
    if (a->dragging) {
        a->first = a->drag_anchor;
        a->last = p;
        a->selected = TRUE;
        display_redraw(a);
    }
}

void display_tick(app *a)
{
    gboolean phase = ((g_get_monotonic_time()/146500) % 2) == 0;
    if (a->blink_visible && phase != a->blink_on) gtk_widget_queue_draw(a->drawing);
    if (a->selecting && a->dragging) {
        if (a->mouse_y < a->view.y) display_scroll(a,1);
        else if (a->mouse_y >= a->view.y+a->view.height) display_scroll(a,-1);
        else return;
        motion(NULL,a->mouse_x,a->mouse_y,a);
    }
}

void display_select_all(app *a)
{
    uint64_t live = a->screen.scrolled_off;
    a->first = (point){live-a->screen.history_count,0};
    a->last = (point){live+a->screen.rows-1,a->screen.columns-1};
    a->selected = TRUE;
    display_redraw(a);
}

void display_copy(app *a)
{
    if (!a->selected) return;
    point start,end;
    ordered(a,&start,&end);
    int y1 = relative(a,start.line), y2 = relative(a,end.line);
    size_t size;
    if (os9_copy_text(a->terminal,start.column,y1,end.column,y2,NULL,0,&size) != OS9_OK) return;
    char *text = g_malloc(size);
    if (os9_copy_text(a->terminal,start.column,y1,end.column,y2,text,size,&size) == OS9_OK)
        gdk_clipboard_set_text(gtk_widget_get_clipboard(a->drawing),text);
    g_free(text);
}

void display_setup(app *a)
{
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(a->drawing),draw,a,NULL);
    g_signal_connect(a->scrollbar,"value-changed",G_CALLBACK(scrollbar_changed),a);
    GtkEventController *wheel = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL);
    g_signal_connect(wheel,"scroll",G_CALLBACK(scroll),a);
    gtk_widget_add_controller(a->drawing,wheel);
    GtkGesture *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click),GDK_BUTTON_PRIMARY);
    g_signal_connect(click,"pressed",G_CALLBACK(pressed),a);
    g_signal_connect(click,"released",G_CALLBACK(released),a);
    gtk_widget_add_controller(a->drawing,GTK_EVENT_CONTROLLER(click));
    GtkEventController *pointer = gtk_event_controller_motion_new();
    g_signal_connect(pointer,"motion",G_CALLBACK(motion),a);
    gtk_widget_add_controller(a->drawing,pointer);
}
