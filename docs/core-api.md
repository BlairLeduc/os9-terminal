# Portable terminal API contract

This is a proposed source interface. Use the declarations and field layouts in [design section 3](design.md#3-shared-library-contract) together with the rules below to implement `core/include/os9terminal.h`. Keep the declarations in one place. The header becomes authoritative once implemented. The library has no on-disk struct format.

## Public constants

Use integer constants with the indicated prefixes. Within a range assign consecutive values in the order shown.

| Prefix | Values | Names after the prefix |
| --- | --- | --- |
| OS9_ | 0–6 | OK, INVALID, UNSUPPORTED, BUSY, EMPTY, NO_SPACE, NO_MEMORY |
| OS9_COLOUR_ | 0, 1 | PICOCALC, COCO3 |
| OS9_CELL_ | 1, 2 | UNDERLINE, BLINK |
| OS9_MOD_ | 1, 2, 4 | SHIFT, CONTROL, ALT |
| OS9_KEY_ | 0–5 | CHARACTER, ENTER, BACKSPACE, DELETE, TAB, ESCAPE |
| OS9_KEY_ | 6–9 | UP, DOWN, LEFT, RIGHT |
| OS9_KEY_ | 10–15 | HOME, END, PAGE_UP, PAGE_DOWN, F1, F2 |
| OS9_ | 80, 32, 16 | MAX_COLUMNS, MAX_ROWS, PALETTE_SIZE |
| OS9_ | 32, 10000, 120 | MAX_OVERLAYS, HISTORY_LIMIT, TX_LIMIT |

## Ownership and failure rules

Calls on one terminal are serial and synchronous. Independent instances share only immutable tables. Input spans remain valid for the call. Outputs are caller-owned copies. Use distinct input and output storage. Use byte counts throughout, including embedded NULs. Never retain a UI pointer.

Required pointers must be valid. A null input span is allowed at length zero. Integer-returning calls reject invalid arguments with OS9_INVALID before changing state. Set a supplied transmit count to zero before validation. On failure ignore all other outputs except the size required for OS9_NO_SPACE. Check additions and multiplications before allocating. Report size overflow or failed allocation as OS9_NO_MEMORY. Unrecognised serial commands follow the parser recovery rules and do not fail the read.

## Lifecycle and display

| Function | Contract |
| --- | --- |
| os9_create | Accept a listed colour set and blue flag 0 or 1. Return NULL on invalid settings or allocation failure. Start with empty history, zero counters, no paste and a blank 80×24 screen, cursor visible at the origin |
| os9_destroy | Release the instance including saved overlays and pending paste. NULL is harmless. Never reuse a released handle |
| os9_reset | Reset grid, palette, border, cursor, working area, attributes, overlays and parser. Preserve scroll counter, history, bells and active paste. Ignore invalid settings |
| os9_drop_partial | Discard incomplete parser state including a pending payload skip. No other changes |
| os9_clear_history | Remove retained rows. Preserve absolute scroll counter, live grid and paste |
| os9_feed | Consume exactly one ordered receive buffer, including zero bytes for an empty read. Return at most one piece in out. Always finish processing the display events in that read |
| os9_info | Copy geometry, absolute cursor and working area in cells, visibility, border palette index, parser state and counters. Boolean fields are 0 or 1 |
| os9_get_line | Accept −history_count through rows minus one. Return the row's width, cells and its own 16 RGB entries. Read only the first width cells |
| os9_unicode | Map display codes 0–127 using the Swift Cell character table. Return U+FFFD for input above 127 |
| os9_copy_text | Accept two valid inclusive endpoints, sort by row then column and trim trailing spaces per selected row. Insert LF between rows. Encode UTF-8 with a final NUL |

Void mutators ignore a null terminal. All coordinates start at zero on the live grid. For copy, check each endpoint against its own row width. Adapters must translate end-of-line sentinels to actual coordinates before calling C. A history row can be wider than the current grid. Copy intermediate rows at their original width.

For a size query pass NULL, zero and a valid needed pointer. Return OS9_OK and set needed to the exact allocation size including NUL. A non-null short buffer receives OS9_NO_SPACE and the same required size with no partial write. On success set needed and write the entire result. Avoid intervening mutations between query and copy.

## Input and transmission

**os9_key** takes a logical key, printable layout-resolved ASCII for CHARACTER and a mask of modifiers. Ignore ascii for other keys. Reject unknown modifier bits as OS9_INVALID. Return OS9_UNSUPPORTED for unknown keys, unmappable characters and the reserved Alt result 0x9B. A successful byte can be zero. Use [KeyMap.swift](../Sources/OS9Display/KeyMap.swift) for the exact modifier precedence. The controller handles local shortcuts and cancels a paste before sending interrupt or quit.

**os9_paste_begin** accepts adapter-normalised ASCII bytes with tab, CR and LF. Apply the filtering and splitting rules in [design section 4](design.md#4-behaviour-to-port). Discard non-ASCII bytes at this boundary. Reserve all pending storage before issuing the first piece. Never retain the caller's input. The table assumes valid pointers.

| Before | Call or condition | Output and next state |
| --- | --- | --- |
| Idle | begin with no usable input | OS9_EMPTY, idle |
| Idle | begin with usable input | OS9_OK and first piece. Wait only if more remain |
| Waiting | begin | OS9_BUSY, existing paste unchanged |
| Waiting | feed without a confirmed echo | OS9_OK, zero count, keep matching |
| Waiting | feed confirms echo or os9_paste_skip_echo | OS9_OK and next piece. Return to idle immediately after issuing the last one |
| Idle | os9_paste_skip_echo | OS9_EMPTY, zero count |
| Either | os9_paste_cancel | Free pending data, clear match state and return to idle. Repeated calls are safe |
| Either | os9_paste_status | OS9_OK. Write sent and total sanitised byte counts while waiting, both zero when idle |

The UI queues exactly count bytes in order. It owns timeout and blind-send scheduling. On a write failure, cancel the paste and handle the transport error. Never resubmit a previously issued piece on reconnect. An empty read cannot advance paste. Echo matching stops for the current read as soon as a piece is issued.

**Example.** Begin with 119 ASCII A bytes, CR and B. The first output has 120 bytes and status is 120 of 121. Feed the matching 119 characters and CR. Output contains B, status becomes zero of zero, and the UI stops its timer. No final echo is required.
