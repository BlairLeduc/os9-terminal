#ifndef OS9_TTY_H
#define OS9_TTY_H

#include <glib.h>
#include <stdint.h>

typedef struct {
    char *path, *node, *label, *identity;
    gboolean pico;
} tty_device;

typedef struct {
    int fd;
    guint read_source, write_source;
    GByteArray *pending;
    size_t offset;
    void *owner;
    void (*receive)(void *owner, const uint8_t *bytes, size_t count);
    void (*failed)(void *owner, const char *reason);
} tty_link;

extern const int tty_speeds[10];
GPtrArray *tty_devices(void);
void tty_init(tty_link *link, void *owner,
              void (*receive)(void *, const uint8_t *, size_t),
              void (*failed)(void *, const char *));
gboolean tty_open(tty_link *link, const char *path, int speed, GError **error);
gboolean tty_speed(tty_link *link, int speed, GError **error);
void tty_send(tty_link *link, const uint8_t *bytes, size_t count);
void tty_close(tty_link *link);
void tty_destroy(tty_link *link);

#endif
