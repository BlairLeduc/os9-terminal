#include "tty.h"
#include <errno.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <libudev.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

const int tty_speeds[] = {300,600,1200,2400,4800,9600,19200,38400,57600,115200};
enum { QUEUE_LIMIT = 65536, READ_LIMIT = 16 };

static void free_device(gpointer data)
{
    tty_device *device = data;
    g_free(device->path);
    g_free(device->node);
    g_free(device->label);
    g_free(device->identity);
    g_free(device);
}

static gint compare_devices(gconstpointer a, gconstpointer b)
{
    const tty_device *left = *(tty_device *const *)a;
    const tty_device *right = *(tty_device *const *)b;
    return left->pico != right->pico ? right->pico - left->pico : strcmp(left->node,right->node);
}

GPtrArray *tty_devices(void)
{
    GPtrArray *devices = g_ptr_array_new_with_free_func(free_device);
    struct udev *udev = udev_new();
    if (!udev) return devices;
    struct udev_enumerate *scan = udev_enumerate_new(udev);
    if (!scan) {
        udev_unref(udev);
        return devices;
    }
    udev_enumerate_add_match_subsystem(scan,"tty");
    udev_enumerate_scan_devices(scan);
    struct udev_list_entry *entry;
    udev_list_entry_foreach(entry,udev_enumerate_get_list_entry(scan)) {
        struct udev_device *dev = udev_device_new_from_syspath(udev,udev_list_entry_get_name(entry));
        if (!dev) continue;
        const char *node = udev_device_get_devnode(dev);
        const char *bus = udev_device_get_property_value(dev,"ID_BUS");
        gboolean usb = g_strcmp0(bus,"usb") == 0;
        if (node && (usb || g_str_has_prefix(node,"/dev/ttyUSB") ||
                     g_str_has_prefix(node,"/dev/ttyACM") || g_str_has_prefix(node,"/dev/ttyAMA") ||
                     g_str_has_prefix(node,"/dev/ttyS") || g_str_has_prefix(node,"/dev/rfcomm"))) {
            tty_device *item = g_new0(tty_device,1);
            item->node = g_strdup(node);
            item->path = g_strdup(node);
            const char *vendor = udev_device_get_property_value(dev,"ID_VENDOR_ID");
            const char *model = udev_device_get_property_value(dev,"ID_MODEL_FROM_DATABASE");
            if (!model) model = udev_device_get_property_value(dev,"ID_MODEL");
            item->pico = g_strcmp0(vendor,"1a86") == 0;
            item->label = model ? g_strdup_printf("%s (%s)",node,model) : g_strdup(node);
            const char *serial = udev_device_get_property_value(dev,"ID_SERIAL_SHORT");
            struct udev_list_entry *link;
            udev_list_entry_foreach(link,udev_device_get_devlinks_list_entry(dev)) {
                const char *path = udev_list_entry_get_name(link);
                if (g_str_has_prefix(path,"/dev/serial/by-id/")) {
                    item->identity = g_strdup(path);
                    if (serial && *serial && access(path,F_OK) == 0) {
                        g_free(item->path);
                        item->path = g_strdup(path);
                    }
                    break;
                }
            }
            g_ptr_array_add(devices,item);
        }
        udev_device_unref(dev);
    }
    udev_enumerate_unref(scan);
    udev_unref(udev);
    for (guint i = 0; i < devices->len; ++i) {
        tty_device *item = g_ptr_array_index(devices,i);
        for (guint j = 0; item->identity && j < devices->len; ++j) {
            tty_device *other = g_ptr_array_index(devices,j);
            if (i != j && !g_strcmp0(item->identity,other->identity)) {
                g_free(item->path);
                item->path = g_strdup(item->node);
                break;
            }
        }
    }
    g_ptr_array_sort(devices,compare_devices);
    return devices;
}

static void tty_error(GError **error, const char *action, int number)
{
    g_set_error(error,G_FILE_ERROR,g_file_error_from_errno(number),"%s: %s",action,g_strerror(number));
}

void tty_init(tty_link *link, void *owner, void (*receive)(void *, const uint8_t *, size_t),
              void (*failed)(void *, const char *))
{
    *link = (tty_link){.fd=-1,.pending=g_byte_array_new(),.owner=owner,.receive=receive,.failed=failed};
}

void tty_close(tty_link *link)
{
    if (link->read_source) g_source_remove(link->read_source);
    if (link->write_source) g_source_remove(link->write_source);
    link->read_source = link->write_source = 0;
    if (link->fd >= 0) {
        tcflush(link->fd,TCIOFLUSH);
        close(link->fd);
        link->fd = -1;
    }
    link->offset = 0;
    g_byte_array_set_size(link->pending,0);
}

void tty_destroy(tty_link *link)
{
    tty_close(link);
    g_byte_array_unref(link->pending);
}

static void failure(tty_link *link, const char *reason)
{
    tty_close(link);
    link->failed(link->owner,reason);
}

gboolean tty_speed(tty_link *link, int speed, GError **error)
{
    static const speed_t rates[] = {B300,B600,B1200,B2400,B4800,B9600,B19200,B38400,B57600,B115200};
    size_t i = 0;
    while (i < G_N_ELEMENTS(rates) && tty_speeds[i] != speed) ++i;
    if (i == G_N_ELEMENTS(rates)) {
        tty_error(error,"Unsupported serial speed",EINVAL);
        return FALSE;
    }
    if (link->fd < 0) return TRUE;
    struct termios mode;
    if (tcgetattr(link->fd,&mode) == 0) {
        cfmakeraw(&mode);
        mode.c_cflag &= ~(CSIZE | PARENB | CSTOPB | CRTSCTS | HUPCL);
        mode.c_cflag |= CS8 | CREAD | CLOCAL;
        mode.c_iflag &= ~(IXON | IXOFF | IXANY);
        if (cfsetspeed(&mode,rates[i]) == 0 && tcsetattr(link->fd,TCSANOW,&mode) == 0)
            return TRUE;
    }
    tty_error(error,"Setting serial speed",errno);
    return FALSE;
}

static gboolean readable(gint fd, GIOCondition condition, gpointer data)
{
    tty_link *link = data;
    uint8_t bytes[4096];
    /* Limit work per dispatch so continuous serial output leaves time for the UI. */
    for (int i = 0; i < READ_LIMIT; ++i) {
        ssize_t count = read(fd,bytes,sizeof(bytes));
        if (count > 0) {
            link->receive(link->owner,bytes,(size_t)count);
            if (link->fd != fd) return G_SOURCE_REMOVE;
        } else if (count == 0) {
            failure(link,"The serial port closed");
            return G_SOURCE_REMOVE;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (!(condition & (G_IO_ERR | G_IO_HUP | G_IO_NVAL))) return G_SOURCE_CONTINUE;
            failure(link,"The serial port disappeared");
            return G_SOURCE_REMOVE;
        } else {
            failure(link,g_strerror(errno));
            return G_SOURCE_REMOVE;
        }
    }
    return G_SOURCE_CONTINUE;
}

static gboolean writable(gint fd, GIOCondition condition, gpointer data)
{
    tty_link *link = data;
    /* The read source drains any final input before closing on hangup. */
    if (condition & (G_IO_ERR | G_IO_HUP | G_IO_NVAL)) {
        link->write_source = 0;
        return G_SOURCE_REMOVE;
    }
    ssize_t count = write(fd,link->pending->data+link->offset,link->pending->len-link->offset);
    if (count < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
        failure(link,g_strerror(errno));
        return G_SOURCE_REMOVE;
    }
    if (count > 0) link->offset += (size_t)count;
    if (link->offset != link->pending->len) return G_SOURCE_CONTINUE;
    link->offset = 0;
    g_byte_array_set_size(link->pending,0);
    link->write_source = 0;
    return G_SOURCE_REMOVE;
}

gboolean tty_open(tty_link *link, const char *path, int speed, GError **error)
{
    tty_close(link);
    link->fd = open(path,O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (link->fd < 0) {
        tty_error(error,path,errno);
        return FALSE;
    }
    if (ioctl(link->fd,TIOCEXCL) < 0 && errno != ENOTTY && errno != EINVAL) {
        tty_error(error,path,errno);
        tty_close(link);
        return FALSE;
    }
    if (!tty_speed(link,speed,error)) {
        tty_close(link);
        return FALSE;
    }
    link->read_source = g_unix_fd_add(link->fd,G_IO_IN | G_IO_ERR | G_IO_HUP | G_IO_NVAL,readable,link);
    return TRUE;
}

void tty_send(tty_link *link, const uint8_t *bytes, size_t count)
{
    if (link->fd < 0 || !count) return;
    if (count > QUEUE_LIMIT - (link->pending->len - link->offset)) {
        failure(link,"The serial write queue is full");
        return;
    }
    if (link->offset) {
        g_byte_array_remove_range(link->pending,0,link->offset);
        link->offset = 0;
    }
    g_byte_array_append(link->pending,bytes,(guint)count);
    if (!link->write_source)
        link->write_source = g_unix_fd_add(link->fd,G_IO_OUT | G_IO_ERR | G_IO_HUP | G_IO_NVAL,writable,link);
}
