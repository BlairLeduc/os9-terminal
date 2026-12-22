#include "internal.h"
#include <stdlib.h>
#include <string.h>

static uint8_t upper(uint8_t b)
{
    return b >= 'a' && b <= 'z' ? b - ('a' - 'A') : b;
}

static bool sanitize(const uint8_t *text, size_t n, uint8_t *out, size_t *length)
{
    size_t count = 0;
    unsigned column = 0;
    for (size_t i = 0; i < n; ++i) {
        uint8_t b = text[i];
        unsigned run = 1;
        if (b == '\r' || b == '\n') {
            if (b == '\r' && i + 1 < n && text[i+1] == '\n') ++i;
            b = '\r';
            column = 0;
        } else if (b == '\t') {
            b = ' ';
            run = 8 - column;
            column = 0;
        } else if (b >= 32 && b <= 126) {
            column = (column + 1) % 8;
        } else {
            continue;
        }
        if (count > SIZE_MAX - run) return false;
        if (out) memset(out+count,b,run);
        count += run;
    }
    *length = count;
    return true;
}

void os9_paste_cancel(os9_terminal *t)
{
    if (!t) return;
    free(t->paste.data);
    t->paste = (paste){0};
}

int os9_paste_status(const os9_terminal *t, size_t *sent, size_t *total)
{
    if (!t || !sent || !total) return OS9_INVALID;
    *sent = t->paste.sent;
    *total = t->paste.total;
    return OS9_OK;
}

static size_t ceil_div(size_t n, size_t d)
{
    return n / d + (n % d != 0);
}

static size_t piece_size(paste *p)
{
    size_t remaining = p->total - p->sent;
    if (p->total <= OS9_TX_LIMIT) return remaining;
    if (!p->parts) {
        const uint8_t *bytes = p->data + p->sent;
        size_t blanks = 0;
        while (blanks < remaining && blanks < OS9_TX_LIMIT && bytes[blanks] == '\r') ++blanks;
        if (blanks == remaining || blanks == OS9_TX_LIMIT) return blanks;
        size_t end = blanks;
        while (end < remaining && bytes[end++] != '\r') {}
        if (blanks > 2 && end > OS9_TX_LIMIT) return blanks;
        p->parts = ceil_div(end,OS9_TX_LIMIT);
        p->piece_remaining = end;
    }
    size_t size = ceil_div(p->piece_remaining,p->parts--);
    p->piece_remaining -= size;
    return size;
}

static void advance(os9_terminal *t, os9_tx *out)
{
    paste *p = &t->paste;
    out->count = piece_size(p);
    memcpy(out->bytes,p->data+p->sent,out->count);
    p->sent += out->count;
    if (p->sent == p->total) {
        os9_paste_cancel(t);
        return;
    }
    p->text_count = p->returns = p->seen_count = 0;
    p->previous_valid = p->complete = false;
    memset(p->now,0,sizeof(p->now));
    memset(p->ended,0,sizeof(p->ended));
    p->line_ends = out->bytes[out->count-1] == '\r';
    for (size_t i = 0; i < out->count; ++i)
        if (out->bytes[i] != '\r') p->text[p->text_count++] = upper(out->bytes[i]);
    if (!p->text_count) p->returns = (unsigned)out->count - 2;
}

int os9_paste_begin(os9_terminal *t, const uint8_t *text, size_t n, os9_tx *out)
{
    if (out) out->count = 0;
    if (!t || (!text && n) || !out) return OS9_INVALID;
    if (t->paste.data) return OS9_BUSY;
    size_t count;
    if (!sanitize(text,n,NULL,&count)) return OS9_NO_MEMORY;
    if (!count) return OS9_EMPTY;
    uint8_t *data = malloc(count);
    if (!data) return OS9_NO_MEMORY;
    sanitize(text,n,data,&count);
    t->paste.data = data;
    t->paste.total = count;
    advance(t,out);
    return OS9_OK;
}

int os9_paste_skip_echo(os9_terminal *t, os9_tx *out)
{
    if (out) out->count = 0;
    if (!t || !out) return OS9_INVALID;
    if (!t->paste.data) return OS9_EMPTY;
    advance(t,out);
    return OS9_OK;
}

static bool has_prefix(prefix_bits bits, unsigned i)
{
    return (bits.words[i / 64] >> (i % 64)) & 1;
}

void os9_observe_echo(os9_terminal *t, uint8_t byte, os9_tx *out)
{
    paste *p = &t->paste;
    if (!p->text_count) {
        if (byte >= 32) {
            if (p->seen_count == sizeof(p->seen)) {
                memmove(p->seen,p->seen+1,sizeof(p->seen)-1);
                --p->seen_count;
            }
            p->seen[p->seen_count++] = byte;
        }
        if (byte == '\r') {
            bool same = p->previous_valid && p->seen_count == p->previous_count &&
                        !memcmp(p->seen,p->previous,p->seen_count);
            if (same && p->returns-- <= 1) {
                advance(t,out);
                return;
            }
            memcpy(p->previous,p->seen,p->seen_count);
            p->previous_count = p->seen_count;
            p->previous_valid = true;
            p->seen_count = 0;
        }
        return;
    }
    if (byte < 32) {
        if (p->line_ends && p->complete) advance(t,out);
        return;
    }
    if (p->line_ends && byte == ' ' && p->complete) return;

    int runs = p->text_count >= 59 ? 3 : 1;
    p->complete = p->complete && runs > 1;
    byte = upper(byte);
    for (int run = runs-1; run >= 0; --run) {
        prefix_bits incoming = p->now[run], next = {{0,0}};
        for (int word = 0; word < 2; ++word) {
            p->ended[run].words[word] |= incoming.words[word];
            if (run) incoming.words[word] |= p->ended[run-1].words[word];
        }
        if (!run) incoming.words[0] |= 1;
        for (unsigned i = 0; i < p->text_count; ++i)
            if (p->text[i] == byte && has_prefix(incoming,i))
                next.words[(i+1)/64] |= UINT64_C(1) << ((i+1)%64);
        p->now[run] = next;
        p->complete |= has_prefix(next,p->text_count);
    }
    if (!p->line_ends && p->complete) advance(t,out);
}
