#include "os9terminal.h"

int os9_key(uint16_t key, uint8_t ascii, uint8_t modifiers, uint8_t *byte)
{
    static const uint8_t codes[][3] = {
        {0,0,0}, {13,13,13}, {8,8,8}, {127,127,127}, {9,9,9}, {27,5,27},
        {12,28,19}, {10,26,18}, {8,24,16}, {9,25,17}, {24,24,24}, {25,25,25},
        {28,28,28}, {26,26,26}, {0xb1,0xb3,0xb5}, {0xb2,0xb4,0xb6}
    };
    if (!byte || (modifiers & ~(OS9_MOD_SHIFT | OS9_MOD_CONTROL | OS9_MOD_ALT)))
        return OS9_INVALID;
    if (key > OS9_KEY_F2) return OS9_UNSUPPORTED;
    int shift = modifiers & OS9_MOD_SHIFT, ctrl = modifiers & OS9_MOD_CONTROL;
    uint8_t c = codes[key][shift ? 1 : ctrl ? 2 : 0];
    if (key == OS9_KEY_ESCAPE && ctrl) c = 27;
    if (key == OS9_KEY_CHARACTER) {
        if (ascii < 32 || ascii > 126) return OS9_UNSUPPORTED;
        c = ascii;
        if (ctrl) {
            if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) c &= 31;
            else if (c == '@' || c == '2') c = 0;
            else if (c >= '[' && c <= '_') c -= 0x40;
            else if (c == '6') c = 30;
            else if (c == '-') c = 31;
        }
    }
    if (modifiers & OS9_MOD_ALT) {
        if (c >= '@' && c <= 'Z') c |= 32;
        c |= 128;
        if (c == 0x9b) return OS9_UNSUPPORTED;
    }
    *byte = c;
    return OS9_OK;
}
