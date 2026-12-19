/* os9_sim.c — pico-os9's kernel on the Mac, with OS-9's /t1 on a pseudo-terminal.
 *
 * A stand-in for a PicoCalc on its USB-C cable: real NitrOS-9 programs, pico-os9's own
 * kernel and SCF, and what src/port/serial_t1.c does with the bytes. The line runs at
 * 115200 baud and the CPU at about a PicoCalc's speed, so a paste that overruns the
 * PicoCalc overruns this too. SCF keeps 256 bytes nobody has read yet, and drops more.
 *
 * Based on pico-os9's tools/host_main.c. Same author, GPL-3.0.
 */
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <util.h>

#include "os9_io.h"
#include "os9_kernel.h"

#define BYTES_PER_S 11520.0  /* 115200 8-N-1 */
#define CYCLES_PER_S 4.65e6  /* a 6809 at 150 MHz, design.md §8 #12 */
#define RAM_BLOCKS 256u
#define R0_SECTORS 32768u    /* 8 MB */

typedef struct { FILE *f; uint32_t n; } img_t;

static bool img_read(void *ctx, uint32_t lsn, uint8_t buf[OS9_SECTOR_SIZE]) {
    img_t *i = ctx;
    return lsn < i->n && fseeko(i->f, (off_t)lsn * OS9_SECTOR_SIZE, SEEK_SET) == 0 &&
           fread(buf, 1, OS9_SECTOR_SIZE, i->f) == OS9_SECTOR_SIZE;
}

static bool img_write(void *ctx, uint32_t lsn, const uint8_t buf[OS9_SECTOR_SIZE]) {
    img_t *i = ctx;
    return lsn < i->n && fseeko(i->f, (off_t)lsn * OS9_SECTOR_SIZE, SEEK_SET) == 0 &&
           fwrite(buf, 1, OS9_SECTOR_SIZE, i->f) == OS9_SECTOR_SIZE;
}

static uint8_t  s_r0[R0_SECTORS * OS9_SECTOR_SIZE];
static bool r0_read(void *ctx, uint32_t lsn, uint8_t buf[OS9_SECTOR_SIZE]) {
    (void)ctx;
    if (lsn >= R0_SECTORS) return false;
    memcpy(buf, &s_r0[(size_t)lsn * OS9_SECTOR_SIZE], OS9_SECTOR_SIZE);
    return true;
}
static bool r0_write(void *ctx, uint32_t lsn, const uint8_t buf[OS9_SECTOR_SIZE]) {
    (void)ctx;
    if (lsn >= R0_SECTORS) return false;
    memcpy(&s_r0[(size_t)lsn * OS9_SECTOR_SIZE], buf, OS9_SECTOR_SIZE);
    return true;
}

/* The 1,024-byte transmit ring, which a writer waits for when it is nearly full. */
static uint8_t  s_tx[1024];
static uint32_t s_tx_head, s_tx_tail, s_rx_dropped;
static bool tx_ready(void *ctx) { (void)ctx; return s_tx_head - s_tx_tail <= sizeof(s_tx) - 16u; }
static void tx_byte(void *ctx, uint8_t ch) {
    (void)ctx;
    if (s_tx_head - s_tx_tail < sizeof(s_tx)) s_tx[s_tx_head++ % sizeof(s_tx)] = ch;
}

/* /t1 answers no window call. Say which were asked for, with --log. */
static FILE *s_log;
static uint8_t log_call(const char *kind, uint8_t code, const os9_proc_t *p) {
    static uint32_t last;
    uint32_t key = (uint32_t)(kind[0] << 16) | (uint32_t)(p->pid << 8) | code;
    if (s_log != NULL && key != last) {
        fprintf(s_log, "/t1 refused %s $%02X to process %u\n", kind, code, p->pid);
        fflush(s_log);
    }
    last = key;
    return OS9_E_UNKSVC;
}
static uint8_t on_getstt(void *ctx, os9_proc_t *p, uint8_t code) {
    (void)ctx;
    return (code == OS9_SS_SCSIZ) ? OS9_E_UNKSVC : log_call("GetStat", code, p);
}
static uint8_t on_setstt(void *ctx, os9_proc_t *p, uint8_t code, os9_kernel_t *k) {
    (void)ctx; (void)k;
    return log_call("SetStat", code, p);
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}

static volatile sig_atomic_t s_stop;
static void stop(int s) { (void)s; s_stop = 1; }

static void die(const char *what, unsigned err) {
    fprintf(stderr, "os9-sim: %s: error %u\n", what, err);
    exit(1);
}

int main(int argc, char **argv) {
    const char *disk = NULL, *link_path = NULL, *log = NULL;
    os9_vm_cpu_mode_t cpu = OS9_VM_CPU_6309_NAT;
    bool fast = false;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--link") && i + 1 < argc) link_path = argv[++i];
        else if (!strcmp(argv[i], "--log") && i + 1 < argc) log = argv[++i];
        else if (!strcmp(argv[i], "--6809")) cpu = OS9_VM_CPU_6809;
        else if (!strcmp(argv[i], "--fast")) fast = true;
        else if (argv[i][0] != '-' && disk == NULL) disk = argv[i];
        else { disk = NULL; break; }
    }
    if (disk == NULL) {
        fprintf(stderr, "usage: os9-sim [--6809] [--fast] [--link PATH] [--log FILE] DISK\n"
                        "DISK is written to: give it a copy.\n");
        return 2;
    }
    if (log != NULL) s_log = fopen(log, "w");

    static uint8_t       ram[RAM_BLOCKS * OS9_BLOCK_SIZE];
    static os9_kernel_t  k;
    static os9_io_t      io;
    static os9_win_mgr_t wm;
    static os9_scf_dev_t t1;
    static os9_rbf_vol_t h0, r0;
    os9_kernel_init(&k, ram, RAM_BLOCKS, cpu);
    os9_mem_mark_not_ram(&k.mem, RAM_BLOCKS - 1u);
    time_t     wall = time(NULL);
    struct tm *tm   = localtime(&wall);
    os9_time_t t    = { .year = (uint8_t)tm->tm_year, .month = (uint8_t)(tm->tm_mon + 1),
                        .day = (uint8_t)tm->tm_mday, .hour = (uint8_t)tm->tm_hour,
                        .min = (uint8_t)tm->tm_min, .sec = (uint8_t)tm->tm_sec };
    os9_kernel_set_time(&k, &t);
    os9_io_init(&io);
    os9_io_attach_kernel(&io, &k);
    os9_win_mgr_init(&wm, &k.mem, &k, OS9_STY_TXT_80);
    (void)os9_io_register_win_mgr(&io, &wm);

    os9_scf_dev_init(&t1, tx_byte, NULL, 80u, 24u, false); /* as serial_t1_init */
    t1.tx_ready                  = tx_ready;
    t1.drv_ctx                   = &t1;
    t1.default_opts[OS9_SCF_PAR] = OS9_PAR_NONE;
    t1.default_opts[OS9_SCF_BAU] = OS9_BAU_115200;
    t1.on_getstt                 = on_getstt;
    t1.on_setstt                 = on_setstt;
    (void)os9_io_register_scf(&io, "t1", &t1);

    img_t img = { fopen(disk, "r+b"), 0 };
    if (img.f == NULL) { perror(disk); return 1; }
    fseeko(img.f, 0, SEEK_END);
    img.n = (uint32_t)(ftello(img.f) / OS9_SECTOR_SIZE);
    os9_block_dev_t dev = { .ctx = &img, .total_sectors = img.n,
                            .read_sector = img_read, .write_sector = img_write };
    uint8_t err = os9_rbf_mount(&h0, &io.rbf_cache, 0u, 0u, &dev);
    if (err != OS9_E_OK) die(disk, err);
    os9_io_register_rbf(&io, "h0", &h0, true);
    os9_block_dev_t rdev = { .total_sectors = R0_SECTORS, .read_sector = r0_read,
                             .write_sector = r0_write };
    err = os9_rbf_format(&r0, &io.rbf_cache, 5u, 0u, &rdev, 1u, "RAMDISK", &k.time);
    if (err != OS9_E_OK) die("/r0", err);
    os9_io_register_rbf(&io, "r0", &r0, false);
    (void)os9_io_set_default_dd_by_name(&io, "h0");
    (void)os9_io_install_dev_descriptors(&io, &k);

    int mod = OS9_MOD_INVALID;
    err = os9_io_load_module_file(&io, &k, "/dd/cmds/shell", &mod);
    if (err != OS9_E_OK) die("/dd/cmds/shell", err);
    char name[OS9_MOD_NAME_MAX + 1u] = { 0 };
    memcpy(name, k.moddir.entries[mod].name, k.moddir.entries[mod].name_len);

    int master, slave;
    char path[128];
    if (openpty(&master, &slave, path, NULL, NULL) != 0) { perror("openpty"); return 1; }
    close(slave); /* or the terminal would see another program with the port open */
    fcntl(master, F_SETFL, O_NONBLOCK);
    if (link_path != NULL) {
        unlink(link_path);
        if (symlink(path, link_path) != 0) { perror(link_path); return 1; }
    }
    printf("/t1 is %s\n", link_path != NULL ? link_path : path);
    fflush(stdout);
    signal(SIGINT, stop);
    signal(SIGTERM, stop);

    double start = now(), last = start, rx_credit = 0, tx_credit = 0, cycles = 0, tick = start;
    uint32_t dropped = 0;
    bool     heard = false; /* a program has the other end open */
    while (!s_stop) {
        if (os9_kernel_active_procs(&k) == 0u) { /* t1_shell=on starts one at boot */
            uint8_t pid = os9_kernel_spawn(&k, name, 0u, 0u, "\r", 1u, &err);
            if (pid == 0u && err == OS9_E_MNF &&
                os9_io_load_module_file(&io, &k, "/dd/cmds/shell", NULL) == OS9_E_OK) {
                pid = os9_kernel_spawn(&k, name, 0u, 0u, "\r", 1u, &err);
            }
            if (pid == 0u) die("shell", err);
            err = os9_io_init_proc(&io, &k, pid, "/t1", "/dd", "/dd/cmds");
            if (err != OS9_E_OK) die("/t1", err);
        }
        double n = now(), dt = n - last;
        last = n;
        if (dt > 0.05) dt = 0.05;
        rx_credit += dt * BYTES_PER_S;
        tx_credit += dt * BYTES_PER_S;
        cycles    += dt * CYCLES_PER_S * (fast ? 50 : 1);

        uint8_t buf[512];
        size_t  want = rx_credit < sizeof(buf) ? (size_t)rx_credit : sizeof(buf);
        ssize_t got  = 0;
        if (want > 0) {
            got   = read(master, buf, want);
            heard = got > 0 || (got < 0 && errno == EAGAIN);
        }
        for (ssize_t i = 0; i < got; i++) {
            if (t1.rx_count >= OS9_SCF_RX_SIZE) s_rx_dropped++;
            os9_io_scf_feed(&io, &k, &t1, buf[i]);
        }
        rx_credit = got > 0 ? rx_credit - (double)got : (rx_credit > 64 ? 64 : rx_credit);
        if (s_rx_dropped != dropped) {
            fprintf(stderr, "os9-sim: SCF's buffer was full: %u bytes lost\n", s_rx_dropped);
            dropped = s_rx_dropped;
        }
        bool ran = false;
        while (cycles > 0 && (ran = os9_kernel_step(&k, 4096u))) cycles -= 4096;
        if (!ran) cycles = 0;
        while (n - tick > 1.0 / 60) { os9_kernel_tick(&k); tick += 1.0 / 60; }
        os9_io_scf_pump_tx(&io, &k, &t1);
        while (tx_credit >= 1 && s_tx_tail != s_tx_head) {
            if (heard && write(master, &s_tx[s_tx_tail % sizeof(s_tx)], 1) != 1) break;
            s_tx_tail++;
            tx_credit -= 1;
        }
        if (tx_credit > 64) tx_credit = 64;
        usleep(1000);
    }
    if (link_path != NULL) unlink(link_path);
    fclose(img.f);
    return 0;
}
