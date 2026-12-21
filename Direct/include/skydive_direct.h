// C interface of the skydive-direct Rust library (Direct/src/lib.rs).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SdSession SdSession;
typedef struct { uint16_t x; uint16_t y; uint32_t at_ms; } SdPoint;
typedef void (*SdNoteCallback)(void *ctx, const char *text);

SdSession *sd_open(const char *host, const char *pairing_path, void *ctx, SdNoteCallback on_note);
// The calls below return 0, or put the reason in `err` and return -1, or -2 when part of the request may
// have reached the phone, as after a timeout: sending it again could do that part twice.
int32_t sd_connect(SdSession *s, char *err, size_t err_len);
int32_t sd_touch(SdSession *s, bool touching, uint16_t x, uint16_t y, char *err, size_t err_len);
/// Puts UTF-8 `text` on the phone's clipboard in place of what was there.
int32_t sd_copy(SdSession *s, const char *text, char *err, size_t err_len);
int32_t sd_stroke(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
/// A stroke that leaves the finger down; sd_lift ends it.
int32_t sd_drag(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
/// Moves the finger that is down through `points` and lifts it. With no finger down it only lifts.
int32_t sd_lift(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
int32_t sd_key(SdSession *s, uint16_t usage, bool down, char *err, size_t err_len);
// Pressed and let go, `times` in a row.
int32_t sd_button(SdSession *s, uint16_t page, uint16_t usage, uint32_t times, char *err, size_t err_len);
void sd_close(SdSession *s);
