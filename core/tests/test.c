#include "os9terminal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr,"%s:%d: %s\n",__FILE__,__LINE__,#expr); exit(1); \
} } while (0)

typedef struct { const uint8_t *bytes; size_t length, at; } reader;

static const uint8_t *take(reader *r, size_t count)
{
    if (count > r->length-r->at) return NULL;
    const uint8_t *p = r->bytes+r->at;
    r->at += count;
    return p;
}

static unsigned word(const uint8_t *p) { return (unsigned)p[0]*256 + p[1]; }

static int unpack(reader packed, uint8_t *output, size_t capacity)
{
    size_t used = 0;
    while (packed.at < packed.length) {
        unsigned header = *take(&packed,1);
        size_t count = header >= 128 ? header-126 : header+1;
        const uint8_t *data = take(&packed,header >= 128 ? 1 : count);
        if (!data || count > capacity-used) return 0;
        if (header >= 128) memset(output+used,*data,count);
        else memcpy(output+used,data,count);
        used += count;
    }
    return used == capacity;
}

static int compare_dump(os9_terminal *t, reader packed, const char *name, size_t chunk, int dump)
{
    uint8_t expected[2*OS9_MAX_COLUMNS*OS9_MAX_ROWS];
    os9_screen_info info;
    os9_info(t,&info);
    if (!unpack(packed,expected,2u*info.columns*info.rows)) return 0;
    for (int y = 0; y < info.rows; ++y) {
        os9_line line;
        os9_get_line(t,y,&line);
        for (int x = 0; x < line.width; ++x) {
            os9_cell c = line.cells[x];
            if (c.code == 0x5e) c.code = 0x60;
            else if (c.code == 0x5f) c.code = 0x7f;
            else if (c.code == 0x60) c.code = 0x27;
            if (info.cursor_on && x == info.cursor_x && y == info.cursor_y) {
                uint8_t fg = c.fg;
                c.fg = c.bg;
                c.bg = fg;
            }
            unsigned attr = ((c.fg & 7) << 3) | (c.bg & 7);
            if (c.flags & OS9_CELL_BLINK) attr |= 128;
            if (c.flags & OS9_CELL_UNDERLINE) attr |= 64;
            size_t i = 2u*(y*line.width+x);
            if ((expected[i] & 127) != c.code || expected[i+1] != attr) {
                fprintf(stderr,"%s, chunk %zu, dump %d, row %d column %d: expected %02x %02x, got %02x %02x\n",
                        name,chunk,dump,y,x,expected[i]&127,expected[i+1],c.code,attr);
                return 0;
            }
        }
    }
    return 1;
}

static int replay(os9_terminal *t, reader file, const char *name, size_t chunk)
{
    const uint8_t *header = take(&file,5);
    if (!header || memcmp(header,"PGFX",4) || (header[4] != 1 && header[4] != 2)) return 0;
    int dumps = 0;
    os9_tx tx;
    while (file.at < file.length) {
        const uint8_t *op = take(&file,3);
        if (!op) return 0;
        size_t n = word(op+1);
        const uint8_t *data = take(&file,n);
        if (!data) return 0;
        if (*op == 7) continue;
        if (!take(&file,1)) return 0; /* OS-9 result byte */
        if (*op == 1) {
            while (n) {
                size_t size = n < chunk ? n : chunk;
                CHECK(os9_feed(t,data,size,&tx) == OS9_OK && !tx.count);
                data += size;
                n -= size;
            }
        } else if (*op == 2) {
            if (!take(&file,6)) return 0;
        } else if (*op == 4) {
            const uint8_t *length = take(&file,2);
            if (!length) return 0;
            size_t packed = word(length);
            const uint8_t *data = take(&file,packed);
            if (!data || !compare_dump(t,(reader){data,packed,0},name,chunk,++dumps)) return 0;
        } else return 0;
    }
    return dumps;
}

static void fixtures(const char *directory)
{
    static const char *names[] = {"chars40","chars80","tblink40","tblink80","tctrl40","tctrl80",
        "tinsdel40","tinsdel80","toverlay40","toverlay80","ttext40","ttext80","tblink","textdraw"};
    static const size_t chunks[] = {1,7,100000};
    for (size_t i = 0; i < sizeof(names)/sizeof(*names); ++i) {
        char path[4096];
        int length = snprintf(path,sizeof(path),"%s/%s.gfx",directory,names[i]);
        CHECK(length > 0 && (size_t)length < sizeof(path));
        FILE *file = fopen(path,"rb");
        if (!file) perror(path);
        CHECK(file && !fseek(file,0,SEEK_END));
        long size = ftell(file);
        CHECK(size > 5 && !fseek(file,0,SEEK_SET));
        uint8_t *bytes = malloc((size_t)size);
        CHECK(bytes && fread(bytes,1,(size_t)size,file) == (size_t)size);
        CHECK(fclose(file) == 0);
        for (size_t c = 0; c < sizeof(chunks)/sizeof(*chunks); ++c) {
            os9_terminal *t = os9_create(0,0);
            CHECK(t);
            int dumps = replay(t,(reader){bytes,(size_t)size,0},names[i],chunks[c]);
            if (!dumps) fprintf(stderr,"Failed replay: %s, chunk %zu\n",names[i],chunks[c]);
            CHECK(dumps);
            printf("%s, chunk %zu: %d matching dumps\n",names[i],chunks[c],dumps);
            os9_destroy(t);
        }
        os9_terminal *t = os9_create(0,0);
        CHECK(t && !replay(t,(reader){bytes,(size_t)size-1,0},names[i],7));
        os9_destroy(t);
        free(bytes);
    }
}

static void feed(os9_terminal *t, const void *bytes, size_t size)
{
    os9_tx tx;
    CHECK(os9_feed(t,bytes,size,&tx) == OS9_OK && !tx.count);
}

static uint8_t cell(os9_terminal *t, int x, int y)
{
    os9_line line;
    CHECK(os9_get_line(t,y,&line) == OS9_OK && x < line.width);
    return line.cells[x].code;
}

/* Expected selector lengths from the Swift reference, in selector order. */
static void parser_cases(os9_terminal *t)
{
    const int counts[] = {
        /* 20 */ 7,0,7,0,0,4,-1,-1,-1,4,2,9,10,6,2,1,
        /* 30 */ 0,2,1,1,1,1,1,-1,-1,2,2,-1,1,1,-1,1,
        /* 40 */ 4,4,4,4,4,4,4,4,4,4,4,4,-1,-1,4,0,
        /* 50 */ 2,4,12,2,4,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        /* 60 */ 4,2,2,2
    };
    unsigned end = 0x20+sizeof(counts)/sizeof(*counts);
    for (unsigned selector = 0; selector <= 255; ++selector) {
        int n = selector >= 0x20 && selector < end ? counts[selector-0x20] : -1;
        os9_reset(t,0,0);
        feed(t,(uint8_t[]){27,(uint8_t)selector},2);
        os9_screen_info s;
        os9_info(t,&s);
        CHECK(s.mid_code == (n > 0));
        for (int i = 0; i < n; ++i) {
            feed(t,(uint8_t[]){0},1);
            os9_info(t,&s);
            CHECK(s.mid_code == (i+1 < n));
        }
        feed(t,"Z",1);
        CHECK(cell(t,0,0) == 'Z');
    }
    uint8_t load[] = {27,0x2b,0,0,0,0,0,0,0,0,4,0x1b};
    os9_reset(t,0,0);
    feed(t,load,sizeof(load));
    os9_drop_partial(t);
    feed(t,"Z",1);
    CHECK(cell(t,0,0) == 'Z');
    os9_reset(t,0,0);
}

static void display_cases(os9_terminal *t)
{
    os9_screen_info s;
    os9_info(t,&s);
    CHECK(s.columns == 80 && s.rows == 24 && s.cursor_on && cell(t,0,0) == ' ');
    feed(t,"A\r\nB",4);
    CHECK(cell(t,0,0) == 'A' && cell(t,0,1) == 'B');
    uint8_t gpload[] = {27,0x2b,0,0,0,0,0,0,0,0,4,'X',27,'Y',7,'Z'};
    for (size_t split = 0; split <= sizeof(gpload); ++split) {
        os9_reset(t,0,0);
        feed(t,gpload,split);
        feed(t,gpload+split,sizeof(gpload)-split);
        CHECK(cell(t,0,0) == 'Z' && cell(t,1,0) == ' ');
    }
    os9_reset(t,0,0);
    feed(t,(uint8_t[]){2,33},2);
    os9_info(t,&s);
    CHECK(s.mid_code);
    os9_drop_partial(t);
    feed(t,"A",1);
    CHECK(cell(t,0,0) == 'A');
    os9_reset(t,0,0);
    for (int i = 0; i < 33; ++i) {
        feed(t,(uint8_t[]){27,0x22,1,0,0,4,4,1,2},9);
        feed(t,"A",1);
    }
    feed(t,(uint8_t[]){27,0x23},2);
    CHECK(cell(t,0,0) == 'A' && cell(t,1,0) == ' ');
    for (int i = 1; i < 32; ++i) feed(t,(uint8_t[]){27,0x23},2);
    CHECK(cell(t,0,0) == ' ');
    const uint8_t types[] = {1,2,0x10,0x11,0x12,0x13};
    const uint8_t widths[] = {40,80,40,53,64,80};
    for (size_t i = 0; i < sizeof(types); ++i) {
        uint8_t height = i < 2 ? 24 : 32;
        uint8_t define[] = {27,0x20,types[i],0,0,widths[i],height,3,2,1};
        for (size_t j = 0; j < sizeof(define); ++j) feed(t,define+j,1);
        os9_info(t,&s);
        CHECK(s.rows == height && s.columns == widths[i] && s.border == 1);
    }
    os9_reset(t,0,0);
    feed(t,(uint8_t[]){0xc3,2,32,55},4);
    for (int i = 0; i < 10001; ++i) feed(t,"\n",1);
    os9_info(t,&s);
    CHECK(s.history_count == 9001 && s.scrolled_off == 10001);
    os9_clear_history(t);
    os9_info(t,&s);
    CHECK(!s.history_count && s.scrolled_off == 10001);

    feed(t,(uint8_t[]){27,0x20,1,0,0,40,24,0,2,1,0xc3,2,32,55,10},15);
    os9_reset(t,0,0);
    feed(t,"B",1);
    size_t size;
    char copied[8] = "still";
    CHECK(os9_copy_text(t,3,0,0,-1,NULL,0,&size) == OS9_OK && size == 5);
    CHECK(os9_copy_text(t,3,0,0,-1,copied,size-1,&size) == OS9_NO_SPACE && !strcmp(copied,"still"));
    CHECK(os9_copy_text(t,3,0,0,-1,copied,sizeof(copied),&size) == OS9_OK && !strcmp(copied,"\xc3\xa9\nB"));
    CHECK(os9_copy_text(t,40,-1,0,0,NULL,0,&size) == OS9_INVALID);
    os9_clear_history(t);
    CHECK(cell(t,0,0) == 'B');
}

static void input_cases(os9_terminal *t)
{
    static const uint8_t cases[][4] = {
        {OS9_KEY_CHARACTER,'2',OS9_MOD_CONTROL,0}, {OS9_KEY_CHARACTER,'C',OS9_MOD_CONTROL,3},
        {OS9_KEY_CHARACTER,'e',OS9_MOD_CONTROL,5}, {OS9_KEY_ENTER,0,0,13},
        {OS9_KEY_ESCAPE,0,0,27}, {OS9_KEY_ESCAPE,0,OS9_MOD_SHIFT,5},
        {OS9_KEY_ESCAPE,0,OS9_MOD_SHIFT | OS9_MOD_CONTROL,27},
        {OS9_KEY_UP,0,OS9_MOD_SHIFT | OS9_MOD_CONTROL,28},
        {OS9_KEY_F1,0,0,0xb1}, {OS9_KEY_F2,0,0,0xb2},
        {OS9_KEY_BACKSPACE,0,0,8}, {OS9_KEY_DELETE,0,0,127}
    };
    for (size_t i = 0; i < sizeof(cases)/sizeof(*cases); ++i) {
        uint8_t byte;
        CHECK(os9_key(cases[i][0],cases[i][1],cases[i][2],&byte) == OS9_OK && byte == cases[i][3]);
    }
    os9_tx tx;
    uint8_t text[121];
    memset(text,'a',sizeof(text));
    for (size_t n = 119; n <= 121; ++n) {
        CHECK(os9_paste_begin(t,text,n,&tx) == OS9_OK && tx.count == (n > 120 ? 61 : n));
        if (n > 120) {
            feed(t,"aaaaaaaaaaaaaaaaaaaa unrelated ",31);
            CHECK(os9_feed(t,text,61,&tx) == OS9_OK && tx.count == 60);
        }
    }
    memset(text,'a',40);
    text[40] = '\r';
    memset(text+41,'b',40);
    text[81] = '\r';
    memset(text+82,'c',39);
    CHECK(os9_paste_begin(t,text,sizeof(text),&tx) == OS9_OK && tx.count == 41);
    CHECK(os9_feed(t,text,82,&tx) == OS9_OK && tx.count == 41 && tx.bytes[0] == 'b');
    CHECK(os9_feed(t,text+41,41,&tx) == OS9_OK && tx.count == 39 && tx.bytes[0] == 'c');
    CHECK(os9_paste_begin(t,(const uint8_t *)"A\tB\r\n\x1b\x7f" "C",9,&tx) == OS9_OK);
    CHECK(tx.count == 11 && !memcmp(tx.bytes,"A       B\rC",11));
    memset(text,'\r',120);
    text[120] = 'd';
    CHECK(os9_paste_begin(t,text,sizeof(text),&tx) == OS9_OK && tx.count == 120);
    for (int i = 0; i < 118; ++i) feed(t,">\r",2);
    CHECK(os9_feed(t,(const uint8_t *)">\r",2,&tx) == OS9_OK && tx.count == 1 && tx.bytes[0] == 'd');
    CHECK(os9_paste_skip_echo(t,&tx) == OS9_EMPTY && !tx.count);
}

static void random_chunks(void)
{
    uint32_t random = 60317;
    uint8_t bytes[4096];
    os9_terminal *a = os9_create(0,0), *b = os9_create(0,0);
    CHECK(a && b);
    for (int trial = 0; trial < 32; ++trial) {
        for (size_t i = 0; i < sizeof(bytes); ++i) {
            random = random*UINT32_C(1664525)+UINT32_C(1013904223);
            bytes[i] = random >> 24;
        }
        feed(a,bytes,sizeof(bytes));
        for (size_t i = 0; i < sizeof(bytes); ++i) feed(b,bytes+i,1);
        os9_screen_info first, second;
        os9_info(a,&first);
        os9_info(b,&second);
        CHECK(first.columns == second.columns && first.rows == second.rows &&
              first.cursor_x == second.cursor_x && first.cursor_y == second.cursor_y &&
              first.bells == second.bells && first.history_count == second.history_count &&
              first.mid_code == second.mid_code && first.scrolled_off == second.scrolled_off);
        CHECK(first.cursor_x < first.columns && first.cursor_y < first.rows);
        for (int y = -(int)first.history_count; y < first.rows; ++y) {
            os9_line x,z;
            CHECK(!os9_get_line(a,y,&x) && !os9_get_line(b,y,&z) && x.width == z.width);
            CHECK(!memcmp(x.cells,z.cells,x.width*sizeof(os9_cell)));
            CHECK(!memcmp(x.palette,z.palette,sizeof(x.palette)));
            for (int i = 0; i < x.width; ++i) CHECK(x.cells[i].fg < 16 && x.cells[i].bg < 16);
        }
    }
    os9_destroy(a);
    os9_destroy(b);
}

int main(int argc, char **argv)
{
    CHECK(argc == 2);
    fixtures(argv[1]);
    os9_terminal *t = os9_create(0,0);
    CHECK(t && !os9_create(2,0) && !os9_create(0,2));
    parser_cases(t);
    display_cases(t);
    input_cases(t);
    os9_destroy(t);
    random_chunks();
    return 0;
}
