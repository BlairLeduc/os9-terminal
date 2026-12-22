#include "tty.h"
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

#define CHECK(condition) G_STMT_START { if (!(condition)) \
    g_error("%s:%d: %s",__FILE__,__LINE__,#condition); } G_STMT_END

typedef struct {
    tty_link link;
    GByteArray *received;
    char *failure;
} fixture;

static void receive(void *data, const uint8_t *bytes, size_t count)
{
    fixture *f = data;
    g_byte_array_append(f->received,bytes,(guint)count);
}

static void failed(void *data, const char *reason)
{
    fixture *f = data;
    g_free(f->failure);
    f->failure = g_strdup(reason);
}

static int pair(char **path)
{
    int master = posix_openpt(O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    CHECK(master >= 0 && grantpt(master) == 0 && unlockpt(master) == 0);
    *path = g_strdup(ptsname(master));
    CHECK(*path != NULL);
    return master;
}

static void dispatch(void)
{
    while (g_main_context_iteration(NULL,FALSE)) {}
}

static void configure(fixture *f, const char *path)
{
    GError *error = NULL;
    CHECK(tty_open(&f->link,path,115200,&error) && !error);
    struct termios settings;
    CHECK(!tcgetattr(f->link.fd,&settings));
    CHECK(cfgetispeed(&settings) == B115200);
    CHECK((settings.c_cflag & CSIZE) == CS8);
    CHECK(!(settings.c_cflag & (PARENB | CSTOPB | CRTSCTS)));
    CHECK(!(settings.c_lflag & (ECHO | ICANON | ISIG)));
    CHECK(!(settings.c_iflag & (IXON | IXOFF | IXANY)));
    CHECK(tty_speed(&f->link,300,&error) && !error);
    CHECK(!tcgetattr(f->link.fd,&settings) && cfgetispeed(&settings) == B300);
    CHECK(!tty_speed(&f->link,12345,&error) && error);
    g_clear_error(&error);
}

int main(void)
{
    fixture f = {.received=g_byte_array_new()};
    tty_init(&f.link,&f,receive,failed);
    GError *error = NULL;
    CHECK(!tty_open(&f.link,"/dev/null",115200,&error) && error && f.link.fd == -1);
    g_clear_error(&error);
    char *path;
    int master = pair(&path);
    configure(&f,path);

    uint8_t bytes[65536], got[sizeof(bytes)];
    for (size_t i = 0; i < sizeof(bytes); ++i) bytes[i] = (uint8_t)i;
    CHECK(write(master,bytes,256) == 256);
    gint64 deadline = g_get_monotonic_time()+2*G_USEC_PER_SEC;
    while (f.received->len < 256 && g_get_monotonic_time() < deadline) {
        dispatch();
        g_usleep(1000);
    }
    CHECK(f.received->len == 256 && !memcmp(f.received->data,bytes,256));
    struct pollfd io = {.fd=master,.events=POLLIN};
    CHECK(poll(&io,1,0) == 0); /* Connect sends no probe and raw mode does not echo. */

    tty_send(&f.link,bytes,sizeof(bytes));
    dispatch();
    CHECK(f.link.offset && f.link.offset < sizeof(bytes));
    size_t count = 0;
    deadline = g_get_monotonic_time()+2*G_USEC_PER_SEC;
    while (count < sizeof(got) && g_get_monotonic_time() < deadline) {
        ssize_t n = read(master,got+count,sizeof(got)-count);
        if (n > 0) count += (size_t)n;
        dispatch();
        g_usleep(1000);
    }
    CHECK(count == sizeof(got) && !memcmp(got,bytes,count) && !f.link.write_source);

    tty_send(&f.link,bytes,sizeof(bytes));
    tty_send(&f.link,bytes,1);
    CHECK(f.link.fd == -1 && f.failure && strstr(f.failure,"queue"));
    close(master);
    g_free(path);
    g_clear_pointer(&f.failure,g_free);

    master = pair(&path);
    configure(&f,path);
    CHECK(poll(&(struct pollfd){.fd=master,.events=POLLIN},1,0) == 0);
    close(master);
    g_free(path);
    deadline = g_get_monotonic_time()+2*G_USEC_PER_SEC;
    while (!f.failure && g_get_monotonic_time() < deadline) {
        dispatch();
        g_usleep(1000);
    }
    CHECK(f.failure && f.link.fd == -1 && !f.link.read_source && !f.link.write_source);
    tty_destroy(&f.link);
    dispatch();
    g_free(f.failure);
    g_byte_array_unref(f.received);
    return 0;
}
