#include "app.h"
#include <errno.h>
#include <glib/gstdio.h>
#include <string.h>
#include <sys/stat.h>

#define APP_ID "org.os9terminal.Terminal"

static void focus(app *a) { gtk_widget_grab_focus(a->drawing); }

static void action_enabled(app *a, const char *name, gboolean enabled)
{
    GAction *action = g_action_map_lookup_action(G_ACTION_MAP(a->application),name);
    g_simple_action_set_enabled(G_SIMPLE_ACTION(action),enabled);
}

void app_actions(app *a)
{
    size_t sent, total;
    os9_paste_status(a->terminal,&sent,&total);
    gboolean connectable = a->requested || gtk_editable_get_text(GTK_EDITABLE(a->port))[0] == '/';
    action_enabled(a,"connect",connectable);
    action_enabled(a,"copy",a->selected);
    action_enabled(a,"paste",a->link.fd >= 0 && !total && !a->clipboard_pending);
    gtk_widget_set_sensitive(a->connect,connectable);
    gtk_button_set_label(GTK_BUTTON(a->connect),a->requested ? "Disconnect" : "Connect");
    gtk_widget_set_sensitive(a->port,!a->requested);
    gtk_widget_set_sensitive(a->devices,!a->requested);
}

static void status(app *a)
{
    char *text;
    if (a->link.fd >= 0) {
        text = g_strdup_printf("Connected to %s at %d baud%s",a->path,a->speed,
                               a->silent ? "  •  Waiting for output" : "");
    } else if (a->requested) {
        text = g_strdup_printf("Waiting for %s at %d baud  •  %s",a->path,a->speed,a->reason);
    } else {
        text = a->reason ? g_strdup(a->reason) : g_strdup("Disconnected");
    }
    gtk_label_set_text(GTK_LABEL(a->status),text);
    gtk_widget_set_tooltip_text(a->status,text);
    g_free(text);
    app_actions(a);
}

static void save(app *a)
{
    GKeyFile *file = g_key_file_new();
    g_key_file_set_string(file,"terminal","port",gtk_editable_get_text(GTK_EDITABLE(a->port)));
    g_key_file_set_boolean(file,"terminal","manual",a->manual_path);
    g_key_file_set_integer(file,"terminal","speed",a->speed);
    g_key_file_set_integer(file,"terminal","colours",a->colours);
    g_key_file_set_boolean(file,"terminal","blue",a->blue);
    g_key_file_set_boolean(file,"terminal","connect-at-launch",a->launch);
    char *dir = g_path_get_dirname(a->settings_path);
    GError *error = NULL;
    if (g_mkdir_with_parents(dir,0700) < 0)
        g_warning("Cannot create %s: %s",dir,g_strerror(errno));
    else if (!g_key_file_save_to_file(file,a->settings_path,&error)) {
        g_warning("Cannot save terminal settings: %s",error->message);
        g_clear_error(&error);
    }
    g_free(dir);
    g_key_file_unref(file);
}

static void paste_status(app *a)
{
    size_t sent, total;
    os9_paste_status(a->terminal,&sent,&total);
    gtk_widget_set_visible(a->paste_box,total != 0);
    if (total) {
        gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(a->progress),(double)sent/total);
        char *text = g_strdup_printf("Paste %zu of %zu bytes",sent,total);
        gtk_progress_bar_set_text(GTK_PROGRESS_BAR(a->progress),text);
        g_free(text);
    } else {
        a->blind_mode = FALSE;
    }
    app_actions(a);
}

static void cancel_paste(app *a)
{
    os9_paste_cancel(a->terminal);
    if (a->clipboard) g_cancellable_cancel(a->clipboard);
    g_clear_object(&a->clipboard);
    a->clipboard_pending = FALSE;
    paste_status(a);
}

static void issued(app *a, const os9_tx *out)
{
    if (out->count) {
        a->echo_due = g_get_monotonic_time()+5*G_USEC_PER_SEC;
        tty_send(&a->link,out->bytes,out->count);
        gtk_widget_set_visible(a->paste_wait,FALSE);
    }
    paste_status(a);
}

static void receive(void *owner, const uint8_t *data, size_t size)
{
    app *a = owner;
    os9_tx tx;
    display_receive(a,data,size,&tx);
    if (a->silent) {
        a->silent = FALSE;
        status(a);
    }
    if (tx.count) issued(a,&tx);
}

static void set_reason(app *a, const char *reason)
{
    g_free(a->reason);
    a->reason = g_strdup(reason);
}

static void failed(void *owner, const char *reason)
{
    app *a = owner;
    ++a->generation;
    os9_drop_partial(a->terminal);
    cancel_paste(a);
    set_reason(a,reason);
    status(a);
}

static void reset(app *a)
{
    os9_reset(a->terminal,a->colours,a->blue);
    a->selected = a->selecting = FALSE;
    display_live(a);
}

static gboolean stable_port(app *a)
{
    return (a->manual_path && !g_str_has_prefix(a->path,"/dev/ttyUSB") &&
            !g_str_has_prefix(a->path,"/dev/ttyACM")) ||
           g_str_has_prefix(a->path,"/dev/serial/by-id/") ||
           g_str_has_prefix(a->path,"/dev/ttyAMA") || g_str_has_prefix(a->path,"/dev/ttyS");
}

static guint matching_ports(app *a, const char *path)
{
    guint matches = 0;
    for (guint i = 0; i < a->ports->len; ++i) {
        tty_device *dev = g_ptr_array_index(a->ports,i);
        if (!strcmp(dev->path,path) || (dev->identity && !strcmp(dev->identity,path))) ++matches;
    }
    return matches;
}

static gboolean open_port(app *a, gboolean retry)
{
    ++a->generation;
    guint matches = matching_ports(a,a->path);
    if (g_str_has_prefix(a->path,"/dev/serial/by-id/") && matches != 1) {
        set_reason(a,matches ? "Select the device again. Its USB identity is ambiguous." : "The selected USB device is absent");
        return FALSE;
    }
    GError *error = NULL;
    if (!tty_open(&a->link,a->path,a->speed,&error)) {
        if (g_error_matches(error,G_FILE_ERROR,G_FILE_ERROR_ACCES)) {
            char *message = g_strdup_printf("%s. Check the device owner, group and session ACL.",error->message);
            set_reason(a,message);
            g_free(message);
        } else {
            set_reason(a,error->message);
        }
        g_clear_error(&error);
        return FALSE;
    }
    set_reason(a,NULL);
    a->silent = TRUE;
    if (!retry) reset(a);
    return TRUE;
}

static void disconnect(app *a)
{
    a->requested = FALSE;
    tty_close(&a->link);
    failed(a,NULL);
}

static void connect_toggle(app *a)
{
    if (a->requested) disconnect(a);
    else {
        const char *path = gtk_editable_get_text(GTK_EDITABLE(a->port));
        if (*path != '/') return;
        g_free(a->path);
        a->path = g_strdup(path);
        a->requested = open_port(a,FALSE);
        save(a);
        status(a);
    }
    focus(a);
}

static void connect_click(GtkButton *button, app *a)
{
    (void)button;
    connect_toggle(a);
}

static gboolean same_devices(const GPtrArray *a, const GPtrArray *b)
{
    if (!a || a->len != b->len) return FALSE;
    for (guint i = 0; i < a->len; ++i) {
        const tty_device *x = g_ptr_array_index(a,i), *y = g_ptr_array_index(b,i);
        if (g_strcmp0(x->path,y->path) || g_strcmp0(x->node,y->node) ||
            g_strcmp0(x->label,y->label) || g_strcmp0(x->identity,y->identity)) return FALSE;
    }
    return TRUE;
}

static void select_path(app *a, const char *path)
{
    a->editing_device_list = TRUE;
    gtk_editable_set_text(GTK_EDITABLE(a->port),path);
    a->editing_device_list = FALSE;
    a->manual_path = FALSE;
    save(a);
}

static gboolean refresh_ports(gpointer data)
{
    app *a = data;
    GPtrArray *ports = tty_devices();
    if (!same_devices(a->ports,ports)) {
        a->editing_device_list = TRUE;
        GtkStringList *labels = gtk_string_list_new(NULL);
        for (guint i = 0; i < ports->len; ++i) {
            const tty_device *dev = g_ptr_array_index(ports,i);
            gtk_string_list_append(labels,dev->label);
        }
        gtk_drop_down_set_model(GTK_DROP_DOWN(a->devices),G_LIST_MODEL(labels));
        g_object_unref(labels);
        gtk_drop_down_set_selected(GTK_DROP_DOWN(a->devices),GTK_INVALID_LIST_POSITION);
        a->editing_device_list = FALSE;
        g_ptr_array_unref(a->ports);
        a->ports = g_ptr_array_ref(ports);
    }
    g_ptr_array_unref(ports);
    if (!a->requested && !gtk_editable_get_text(GTK_EDITABLE(a->port))[0] && a->ports->len) {
        const tty_device *first = g_ptr_array_index(a->ports,0);
        if (first->pico) select_path(a,first->path);
    }
    if (a->link.fd >= 0) {
        struct stat opened,current;
        if (fstat(a->link.fd,&opened) || stat(a->path,&current) ||
            opened.st_dev != current.st_dev || opened.st_ino != current.st_ino ||
            opened.st_rdev != current.st_rdev) {
            tty_close(&a->link);
            failed(a,"The serial port disappeared");
        }
    } else if (a->requested) {
        if (!stable_port(a)) {
            set_reason(a,"No unique USB identity. Disconnect and select the device again.");
        } else {
            open_port(a,TRUE);
        }
        status(a);
    }
    return G_SOURCE_CONTINUE;
}

static void device_changed(GtkDropDown *drop, GParamSpec *property, app *a)
{
    (void)property;
    guint i = gtk_drop_down_get_selected(drop);
    if (a->editing_device_list || i >= a->ports->len) return;
    const tty_device *dev = g_ptr_array_index(a->ports,i);
    select_path(a,dev->path);
    focus(a);
}

static void port_changed(GtkEditable *editable, app *a)
{
    (void)editable;
    if (!a->editing_device_list) {
        a->manual_path = TRUE;
        gtk_drop_down_set_selected(GTK_DROP_DOWN(a->devices),GTK_INVALID_LIST_POSITION);
        save(a);
    }
    app_actions(a);
}

static void speed_changed(GtkDropDown *drop, GParamSpec *property, app *a)
{
    (void)property;
    guint selected = gtk_drop_down_get_selected(drop);
    if (selected >= G_N_ELEMENTS(tty_speeds)) return;
    a->speed = tty_speeds[selected];
    GError *error = NULL;
    if (!tty_speed(&a->link,a->speed,&error)) {
        tty_close(&a->link);
        failed(a,error->message);
        g_clear_error(&error);
    }
    save(a);
    status(a);
    focus(a);
}

static gboolean tick(gpointer data)
{
    app *a = data;
    display_tick(a);
    size_t sent,total;
    os9_paste_status(a->terminal,&sent,&total);
    if (total) {
        gint64 now = g_get_monotonic_time();
        if (a->blind_mode && now >= a->blind_due) {
            os9_tx tx;
            a->blind_due = now+G_USEC_PER_SEC;
            os9_paste_skip_echo(a->terminal,&tx);
            issued(a,&tx);
        } else if (!a->blind_mode && now >= a->echo_due) {
            gtk_widget_set_visible(a->paste_wait,TRUE);
        }
    }
    return G_SOURCE_CONTINUE;
}

static void cancel_clicked(GtkButton *button, app *a)
{
    (void)button;
    cancel_paste(a);
    focus(a);
}

static void wait_clicked(GtkButton *button, app *a)
{
    (void)button;
    a->echo_due = g_get_monotonic_time()+5*G_USEC_PER_SEC;
    gtk_widget_set_visible(a->paste_wait,FALSE);
    focus(a);
}

static void blind_clicked(GtkButton *button, app *a)
{
    (void)button;
    a->blind_mode = TRUE;
    a->blind_due = 0;
    tick(a);
    focus(a);
}

static uint8_t punctuation(gunichar c)
{
    switch (c) {
    case 0x2018: case 0x2019: return '\'';
    case 0x201c: case 0x201d: return '"';
    case 0x2013: case 0x2014: case 0x2212: return '-';
    case 0x2028: case 0x2029: return '\n';
    default: return 0;
    }
}

static GByteArray *convert_paste(const char *text)
{
    GByteArray *bytes = g_byte_array_new();
    char *normalized = g_utf8_normalize(text,-1,G_NORMALIZE_NFKC);
    PangoLogAttr *attributes = g_new0(PangoLogAttr,g_utf8_strlen(normalized,-1)+1);
    pango_get_log_attrs(normalized,-1,0,pango_language_get_default(),
                        attributes,(int)g_utf8_strlen(normalized,-1)+1);
    const char *p = normalized;
    int i = 0;
    while (*p) {
        const char *start = p;
        gunichar c = g_utf8_get_char(p);
        do { p = g_utf8_next_char(p); ++i; } while (*p && !attributes[i].is_cursor_position);
        uint8_t byte = punctuation(c);
        if (c < 128 && p == g_utf8_next_char(start)) byte = (uint8_t)c;
        if (c == '\r' && start[1] == '\n') byte = '\r';
        if (byte) {
            g_byte_array_append(bytes,&byte,1);
        } else {
            guint before = bytes->len;
            char *folded = g_utf8_normalize(start,p-start,G_NORMALIZE_NFD);
            for (const unsigned char *ch = (const unsigned char *)folded; *ch; ++ch) {
                if (*ch >= 32 && *ch <= 126) g_byte_array_append(bytes,ch,1);
            }
            g_free(folded);
            if (bytes->len == before) {
                byte = '?';
                g_byte_array_append(bytes,&byte,1);
            }
        }
    }
    g_free(attributes);
    g_free(normalized);
    return bytes;
}

typedef struct { GWeakRef window; guint64 generation; } paste_request;

static void clipboard_ready(GObject *source, GAsyncResult *result, gpointer data)
{
    paste_request *request = data;
    GError *error = NULL;
    char *text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(source),result,&error);
    GtkWindow *window = g_weak_ref_get(&request->window);
    if (window) {
        app *a = g_object_get_data(G_OBJECT(window),"terminal");
        if (a && !a->closing && request->generation == a->generation && a->clipboard_pending) {
            a->clipboard_pending = FALSE;
            g_clear_object(&a->clipboard);
            if (text && a->link.fd >= 0) {
                GByteArray *bytes = convert_paste(text);
                os9_tx tx;
                if (os9_paste_begin(a->terminal,bytes->data,bytes->len,&tx) == OS9_OK) {
                    display_live(a);
                    issued(a,&tx);
                }
                g_byte_array_unref(bytes);
            }
            app_actions(a);
        }
        g_object_unref(window);
    }
    g_clear_error(&error);
    g_free(text);
    g_weak_ref_clear(&request->window);
    g_free(request);
}

static void paste_clipboard(app *a)
{
    a->clipboard = g_cancellable_new();
    a->clipboard_pending = TRUE;
    paste_request *request = g_new0(paste_request,1);
    g_weak_ref_init(&request->window,a->window);
    request->generation = a->generation;
    gdk_clipboard_read_text_async(gtk_widget_get_clipboard(a->drawing),a->clipboard,clipboard_ready,request);
    app_actions(a);
}

void app_key(app *a, uint16_t key, uint8_t ascii, uint8_t modifiers)
{
    uint8_t byte;
    if (os9_key(key,ascii,modifiers,&byte) != OS9_OK) return;
    if (a->link.fd < 0) {
        gdk_display_beep(gtk_widget_get_display(a->drawing));
        return;
    }
    if (byte == OS9_INTERRUPT || byte == OS9_QUIT) {
        ++a->generation;
        cancel_paste(a);
    }
    if (a->anchored) display_live(a);
    tty_send(&a->link,&byte,1);
}

static int special(guint key)
{
    switch (key) {
    case GDK_KEY_Return: case GDK_KEY_KP_Enter: return OS9_KEY_ENTER;
    case GDK_KEY_BackSpace: return OS9_KEY_BACKSPACE;
    case GDK_KEY_Delete: case GDK_KEY_KP_Delete: return OS9_KEY_DELETE;
    case GDK_KEY_Tab: case GDK_KEY_ISO_Left_Tab: return OS9_KEY_TAB;
    case GDK_KEY_Escape: return OS9_KEY_ESCAPE;
    case GDK_KEY_Up: case GDK_KEY_KP_Up: return OS9_KEY_UP;
    case GDK_KEY_Down: case GDK_KEY_KP_Down: return OS9_KEY_DOWN;
    case GDK_KEY_Left: case GDK_KEY_KP_Left: return OS9_KEY_LEFT;
    case GDK_KEY_Right: case GDK_KEY_KP_Right: return OS9_KEY_RIGHT;
    case GDK_KEY_Home: case GDK_KEY_KP_Home: return OS9_KEY_HOME;
    case GDK_KEY_End: case GDK_KEY_KP_End: return OS9_KEY_END;
    case GDK_KEY_Page_Up: case GDK_KEY_KP_Page_Up: return OS9_KEY_PAGE_UP;
    case GDK_KEY_Page_Down: case GDK_KEY_KP_Page_Down: return OS9_KEY_PAGE_DOWN;
    case GDK_KEY_F1: return OS9_KEY_F1;
    case GDK_KEY_F2: return OS9_KEY_F2;
    default: return -1;
    }
}

static gboolean key_pressed(GtkEventControllerKey *controller, guint key, guint code,
                            GdkModifierType state, app *a)
{
    (void)code;
    if (state & (GDK_SUPER_MASK | GDK_META_MASK | GDK_HYPER_MASK)) return FALSE;
    if ((state & (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) == (GDK_CONTROL_MASK | GDK_SHIFT_MASK) &&
        !(state & GDK_ALT_MASK)) {
        const char *action = NULL;
        switch (gdk_keyval_to_lower(key)) {
        case GDK_KEY_c: action = "copy"; break;
        case GDK_KEY_v: action = "paste"; break;
        case GDK_KEY_Page_Up: action = "page-up"; break;
        case GDK_KEY_Page_Down: action = "page-down"; break;
        case GDK_KEY_Home: action = "start"; break;
        case GDK_KEY_End: action = "end"; break;
        default: break;
        }
        if (action) {
            g_action_group_activate_action(G_ACTION_GROUP(a->application),action,NULL);
            return TRUE;
        }
    }
    if (key == GDK_KEY_F6) {
        gtk_widget_grab_focus(a->port);
        return TRUE;
    }
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller));
    GdkModifierType effective = state & ~gdk_key_event_get_consumed_modifiers(event);
    uint8_t mods = (state & GDK_SHIFT_MASK ? OS9_MOD_SHIFT : 0) |
                   (effective & GDK_CONTROL_MASK ? OS9_MOD_CONTROL : 0) |
                   (effective & GDK_ALT_MASK ? OS9_MOD_ALT : 0);
    int id = special(key);
    if (gtk_im_context_filter_keypress(a->im,event)) return TRUE;
    if (id >= 0) {
        app_key(a,id,0,mods);
        return TRUE;
    }
    gunichar character = gdk_keyval_to_unicode(key);
    if (character >= 32 && character <= 126) {
        app_key(a,OS9_KEY_CHARACTER,(uint8_t)character,mods);
        return TRUE;
    }
    return FALSE;
}

static void commit(GtkIMContext *context, const char *text, app *a)
{
    (void)context;
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p)
        if (*p >= 32 && *p <= 126) app_key(a,OS9_KEY_CHARACTER,*p,0);
}

static void im_in(GtkEventControllerFocus *controller, app *a)
{
    (void)controller;
    gtk_im_context_focus_in(a->im);
}

static void im_out(GtkEventControllerFocus *controller, app *a)
{
    (void)controller;
    if (a->im) gtk_im_context_focus_out(a->im);
}

static void help(app *a)
{
    GtkWindow *window = GTK_WINDOW(gtk_window_new());
    gtk_window_set_title(window,"OS-9 Terminal Help");
    gtk_window_set_transient_for(window,a->window);
    gtk_window_set_destroy_with_parent(window,TRUE);
    GtkWidget *label = gtk_label_new(
        "Connect the PicoCalc over USB, select its serial device, and use 115200 baud.\n"
        "On the PicoCalc, start a shell with shell i=/t1&. Press Return in the terminal.\n\n"
        "Ctrl+C interrupts, and Ctrl+E or Shift+Escape sends Break.\n"
        "Escape sends end of file and can end a shell.\n\n"
        "Use Ctrl+Shift+C/V for clipboard actions. Scroll with the wheel or scrollbar.\n"
        "Ctrl+Shift+Page Up/Down and Ctrl+Shift+Home/End navigate scrollback.\n"
        "F6 moves focus to the port field. Click the terminal to resume typing."
    );
    gtk_label_set_wrap(GTK_LABEL(label),TRUE);
    gtk_label_set_xalign(GTK_LABEL(label),0);
    gtk_widget_set_margin_start(label,20);
    gtk_widget_set_margin_end(label,20);
    gtk_widget_set_margin_top(label,20);
    gtk_widget_set_margin_bottom(label,20);
    gtk_window_set_child(window,label);
    gtk_window_set_default_size(window,570,-1);
    gtk_window_present(window);
}

static void run_action(GSimpleAction *action, GVariant *parameter, gpointer data)
{
    app *a = data;
    const char *name = g_action_get_name(G_ACTION(action));
    if (!strcmp(name,"quit")) {
        gtk_window_close(a->window);
        return;
    }
    if (!strcmp(name,"connect")) connect_toggle(a);
    else if (!strcmp(name,"copy")) display_copy(a);
    else if (!strcmp(name,"paste")) paste_clipboard(a);
    else if (!strcmp(name,"select-all")) display_select_all(a);
    else if (!strcmp(name,"reset")) reset(a);
    else if (!strcmp(name,"clear-history")) {
        os9_clear_history(a->terminal);
        display_live(a);
    } else if (!strcmp(name,"page-up")) display_scroll(a,a->screen.rows-1);
    else if (!strcmp(name,"page-down")) display_scroll(a,1-a->screen.rows);
    else if (!strcmp(name,"start")) display_scroll(a,OS9_HISTORY_LIMIT);
    else if (!strcmp(name,"end")) display_live(a);
    else if (!strcmp(name,"help")) {
        help(a);
        return;
    } else if (!strcmp(name,"palette")) {
        a->colours = !strcmp(g_variant_get_string(parameter,NULL),"coco");
        g_simple_action_set_state(action,parameter);
        reset(a);
        save(a);
    } else if (!strcmp(name,"blue")) {
        a->blue = !a->blue;
        g_simple_action_set_state(action,g_variant_new_boolean(a->blue));
        reset(a);
        save(a);
    } else if (!strcmp(name,"launch")) {
        a->launch = !a->launch;
        g_simple_action_set_state(action,g_variant_new_boolean(a->launch));
        save(a);
    }
    focus(a);
}

static void menu_action(app *a, const char *name, GVariant *state)
{
    GSimpleAction *action;
    if (state) {
        const GVariantType *type = g_variant_is_of_type(state,G_VARIANT_TYPE_STRING) ? G_VARIANT_TYPE_STRING : NULL;
        action = g_simple_action_new_stateful(name,type,state);
    } else {
        action = g_simple_action_new(name,NULL);
    }
    g_signal_connect(action,"activate",G_CALLBACK(run_action),a);
    g_action_map_add_action(G_ACTION_MAP(a->application),G_ACTION(action));
    g_object_unref(action);
}

static GtkWidget *menu(app *a)
{
    static const char *actions[] = {"connect","reset","copy","paste","select-all","clear-history",
                                    "page-up","page-down","start","end","help","quit"};
    for (size_t i = 0; i < G_N_ELEMENTS(actions); ++i) menu_action(a,actions[i],NULL);
    menu_action(a,"palette",g_variant_new_string(a->colours ? "coco" : "pico"));
    menu_action(a,"blue",g_variant_new_boolean(a->blue));
    menu_action(a,"launch",g_variant_new_boolean(a->launch));
    gtk_application_set_accels_for_action(a->application,"app.copy",(const char *[]){"<Primary><Shift>c",NULL});
    gtk_application_set_accels_for_action(a->application,"app.paste",(const char *[]){"<Primary><Shift>v",NULL});
    GMenu *bar = g_menu_new();
    GMenu *connection = g_menu_new();
    g_menu_append(connection,"Connect or Disconnect","app.connect");
    g_menu_append(connection,"Connect at Launch","app.launch");
    g_menu_append(connection,"Quit","app.quit");
    g_menu_append_submenu(bar,"Connection",G_MENU_MODEL(connection));
    g_object_unref(connection);
    GMenu *edit = g_menu_new();
    g_menu_append(edit,"Copy","app.copy");
    g_menu_append(edit,"Paste","app.paste");
    g_menu_append(edit,"Select All","app.select-all");
    g_menu_append_submenu(bar,"Edit",G_MENU_MODEL(edit));
    g_object_unref(edit);
    GMenu *view = g_menu_new();
    g_menu_append(view,"Reset Screen","app.reset");
    GMenu *appearance = g_menu_new();
    g_menu_append(appearance,"PicoCalc","app.palette::pico");
    g_menu_append(appearance,"CoCo 3","app.palette::coco");
    g_menu_append(appearance,"White on Blue","app.blue");
    g_menu_append_submenu(view,"Starting Colours (Resets Screen)",G_MENU_MODEL(appearance));
    g_object_unref(appearance);
    g_menu_append(view,"Scroll Page Up","app.page-up");
    g_menu_append(view,"Scroll Page Down","app.page-down");
    g_menu_append(view,"Scroll to Start","app.start");
    g_menu_append(view,"Scroll to End","app.end");
    g_menu_append(view,"Clear History","app.clear-history");
    g_menu_append_submenu(bar,"View",G_MENU_MODEL(view));
    g_object_unref(view);
    GMenu *guide = g_menu_new();
    g_menu_append(guide,"Terminal Help","app.help");
    g_menu_append_submenu(bar,"Help",G_MENU_MODEL(guide));
    g_object_unref(guide);
    GtkWidget *widget = gtk_popover_menu_bar_new_from_model(G_MENU_MODEL(bar));
    g_object_unref(bar);
    return widget;
}

static gboolean close_window(GtkWindow *window, app *a)
{
    a->closing = TRUE;
    ++a->generation;
    if (a->tick) g_source_remove(a->tick);
    if (a->refresh) g_source_remove(a->refresh);
    tty_destroy(&a->link);
    if (a->clipboard) g_cancellable_cancel(a->clipboard);
    g_clear_object(&a->clipboard);
    gtk_im_context_set_client_widget(a->im,NULL);
    g_clear_object(&a->im);
    g_ptr_array_unref(a->ports);
    os9_destroy(a->terminal);
    g_free(a->settings_path);
    g_free(a->reason);
    g_free(a->path);
    g_object_set_data(G_OBJECT(window),"terminal",NULL);
    a->window = NULL;
    return FALSE;
}

static void label_widget(GtkWidget *widget, const char *label)
{
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget),GTK_ACCESSIBLE_PROPERTY_LABEL,label,-1);
}

static void activate(GtkApplication *application, gpointer data)
{
    app *a = data;
    if (a->window) {
        gtk_window_present(a->window);
        return;
    }
    a->application = application;
    a->settings_path = g_build_filename(g_get_user_config_dir(),"os9-terminal","settings.ini",NULL);
    GKeyFile *settings = g_key_file_new();
    g_key_file_load_from_file(settings,a->settings_path,G_KEY_FILE_NONE,NULL);
    char *port = g_key_file_get_string(settings,"terminal","port",NULL);
    a->speed = g_key_file_get_integer(settings,"terminal","speed",NULL);
    a->colours = g_key_file_get_integer(settings,"terminal","colours",NULL) == OS9_COLOUR_COCO3;
    a->blue = g_key_file_get_boolean(settings,"terminal","blue",NULL);
    a->launch = g_key_file_get_boolean(settings,"terminal","connect-at-launch",NULL);
    a->manual_path = g_key_file_get_boolean(settings,"terminal","manual",NULL);
    g_key_file_unref(settings);
    a->terminal = os9_create(a->colours,a->blue);
    if (!a->terminal) {
        g_printerr("Cannot allocate the terminal screen.\n");
        g_free(port);
        g_free(a->settings_path);
        return;
    }
    a->ports = g_ptr_array_new();
    tty_init(&a->link,a,receive,failed);
    a->window = GTK_WINDOW(gtk_application_window_new(application));
    g_object_set_data(G_OBJECT(a->window),"terminal",a);
    g_signal_connect(a->window,"close-request",G_CALLBACK(close_window),a);
    gtk_window_set_title(a->window,"OS-9 Terminal");
    gtk_window_set_default_size(a->window,940,620);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL,0);
    gtk_window_set_child(a->window,box);
    gtk_box_append(GTK_BOX(box),menu(a));
    GtkWidget *toolbar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL,8);
    gtk_widget_set_margin_start(toolbar,8);
    gtk_widget_set_margin_end(toolbar,8);
    gtk_widget_set_margin_top(toolbar,6);
    gtk_widget_set_margin_bottom(toolbar,6);
    gtk_box_append(GTK_BOX(box),toolbar);
    a->devices = gtk_drop_down_new(NULL,NULL);
    gtk_drop_down_set_enable_search(GTK_DROP_DOWN(a->devices),TRUE);
    label_widget(a->devices,"Discovered serial devices");
    gtk_box_append(GTK_BOX(toolbar),a->devices);
    a->port = gtk_entry_new();
    gtk_entry_set_placeholder_text(GTK_ENTRY(a->port),"/dev/ttyUSB0 or another device path");
    label_widget(a->port,"Serial device path");
    gtk_widget_set_hexpand(a->port,TRUE);
    gtk_editable_set_text(GTK_EDITABLE(a->port),port ? port : "");
    g_free(port);
    gtk_box_append(GTK_BOX(toolbar),a->port);
    GtkStringList *speeds = gtk_string_list_new(NULL);
    guint speed_index = G_N_ELEMENTS(tty_speeds)-1;
    for (guint i = 0; i < G_N_ELEMENTS(tty_speeds); ++i) {
        char speed[16];
        g_snprintf(speed,sizeof(speed),"%d",tty_speeds[i]);
        gtk_string_list_append(speeds,speed);
        if (a->speed == tty_speeds[i]) speed_index = i;
    }
    a->speed = tty_speeds[speed_index];
    a->speed_list = gtk_drop_down_new(G_LIST_MODEL(speeds),NULL);
    gtk_drop_down_set_selected(GTK_DROP_DOWN(a->speed_list),speed_index);
    label_widget(a->speed_list,"Baud rate");
    gtk_box_append(GTK_BOX(toolbar),a->speed_list);
    a->connect = gtk_button_new_with_label("Connect");
    g_signal_connect(a->connect,"clicked",G_CALLBACK(connect_click),a);
    gtk_box_append(GTK_BOX(toolbar),a->connect);

    GtkWidget *screen = gtk_box_new(GTK_ORIENTATION_HORIZONTAL,0);
    gtk_widget_set_vexpand(screen,TRUE);
    gtk_box_append(GTK_BOX(box),screen);
    a->drawing = gtk_drawing_area_new();
    gtk_widget_set_focusable(a->drawing,TRUE);
    gtk_widget_set_hexpand(a->drawing,TRUE);
    label_widget(a->drawing,"OS-9 display and keyboard");
    gtk_box_append(GTK_BOX(screen),a->drawing);
    a->scrollbar = gtk_adjustment_new(0,0,24,1,23,24);
    GtkWidget *scrollbar = gtk_scrollbar_new(GTK_ORIENTATION_VERTICAL,a->scrollbar);
    label_widget(scrollbar,"Terminal scrollback");
    gtk_box_append(GTK_BOX(screen),scrollbar);
    display_setup(a);

    a->paste_box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL,8);
    gtk_box_append(GTK_BOX(box),a->paste_box);
    a->progress = gtk_progress_bar_new();
    gtk_progress_bar_set_show_text(GTK_PROGRESS_BAR(a->progress),TRUE);
    gtk_widget_set_hexpand(a->progress,TRUE);
    gtk_box_append(GTK_BOX(a->paste_box),a->progress);
    a->paste_wait = gtk_box_new(GTK_ORIENTATION_HORIZONTAL,6);
    gtk_box_append(GTK_BOX(a->paste_wait),gtk_label_new("No paste echo"));
    GtkWidget *wait = gtk_button_new_with_label("Wait");
    g_signal_connect(wait,"clicked",G_CALLBACK(wait_clicked),a);
    gtk_box_append(GTK_BOX(a->paste_wait),wait);
    GtkWidget *blind = gtk_button_new_with_label("Continue Without Echo");
    g_signal_connect(blind,"clicked",G_CALLBACK(blind_clicked),a);
    gtk_box_append(GTK_BOX(a->paste_wait),blind);
    gtk_box_append(GTK_BOX(a->paste_box),a->paste_wait);
    GtkWidget *cancel = gtk_button_new_with_label("Cancel Paste");
    g_signal_connect(cancel,"clicked",G_CALLBACK(cancel_clicked),a);
    gtk_box_append(GTK_BOX(a->paste_box),cancel);
    gtk_widget_set_visible(a->paste_wait,FALSE);
    gtk_widget_set_visible(a->paste_box,FALSE);
    a->status = gtk_label_new(NULL);
    gtk_label_set_xalign(GTK_LABEL(a->status),0);
    gtk_label_set_ellipsize(GTK_LABEL(a->status),PANGO_ELLIPSIZE_END);
    gtk_widget_set_margin_start(a->status,8);
    gtk_widget_set_margin_top(a->status,4);
    gtk_widget_set_margin_bottom(a->status,4);
    gtk_box_append(GTK_BOX(box),a->status);

    a->im = gtk_im_multicontext_new();
    gtk_im_context_set_client_widget(a->im,a->drawing);
    g_signal_connect(a->im,"commit",G_CALLBACK(commit),a);
    GtkEventController *keys = gtk_event_controller_key_new();
    g_signal_connect(keys,"key-pressed",G_CALLBACK(key_pressed),a);
    gtk_widget_add_controller(a->drawing,keys);
    GtkEventController *focus_controller = gtk_event_controller_focus_new();
    g_signal_connect(focus_controller,"enter",G_CALLBACK(im_in),a);
    g_signal_connect(focus_controller,"leave",G_CALLBACK(im_out),a);
    gtk_widget_add_controller(a->drawing,focus_controller);

    g_signal_connect(a->devices,"notify::selected",G_CALLBACK(device_changed),a);
    g_signal_connect(a->port,"changed",G_CALLBACK(port_changed),a);
    g_signal_connect(a->speed_list,"notify::selected",G_CALLBACK(speed_changed),a);
    refresh_ports(a);
    display_redraw(a);
    status(a);
    a->tick = g_timeout_add(50,tick,a);
    a->refresh = g_timeout_add_seconds(1,refresh_ports,a);
    gtk_window_present(a->window);
    focus(a);
    if (a->launch && gtk_editable_get_text(GTK_EDITABLE(a->port))[0] == '/') {
        a->path = g_strdup(gtk_editable_get_text(GTK_EDITABLE(a->port)));
        if (stable_port(a)) connect_toggle(a);
        else {
            set_reason(a,"Select the serial device to connect");
            status(a);
        }
    }
}

int main(int argc, char **argv)
{
    app state = {0};
    GtkApplication *application = gtk_application_new(APP_ID,G_APPLICATION_DEFAULT_FLAGS);
    g_signal_connect(application,"activate",G_CALLBACK(activate),&state);
    int status_code = g_application_run(G_APPLICATION(application),argc,argv);
    g_object_unref(application);
    return status_code;
}
