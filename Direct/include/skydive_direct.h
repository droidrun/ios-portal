// C interface of the skydive-direct Rust library (Direct/src/lib.rs).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SdSession SdSession;
typedef struct { uint16_t x; uint16_t y; uint32_t at_ms; } SdPoint;
typedef void (*SdNoteCallback)(void *ctx, const char *text);

SdSession *sd_open(const char *host, const char *pairing_path, void *ctx, SdNoteCallback on_note);
int32_t sd_connect(SdSession *s, char *err, size_t err_len);
int32_t sd_touch(SdSession *s, bool touching, uint16_t x, uint16_t y, char *err, size_t err_len);
/// Puts UTF-8 `text` on the phone's clipboard in place of what was there.
int32_t sd_copy(SdSession *s, const char *text, char *err, size_t err_len);
int32_t sd_stroke(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
/// A stroke that leaves the finger down; sd_touch with touching false lifts it.
int32_t sd_drag(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
int32_t sd_key(SdSession *s, uint16_t usage, bool down, char *err, size_t err_len);
// Pressed and let go, `times` in a row.
int32_t sd_button(SdSession *s, uint16_t page, uint16_t usage, uint32_t times, char *err, size_t err_len);
void sd_close(SdSession *s);
typedef struct SdRunner SdRunner;
/// Starts the installed control runner `bundle_id` from the phone itself and returns once its test is running;
/// null with the reason in `err` otherwise. `env` is its extra environment as KEY=VALUE lines. Blocks for up
/// to a minute. The runner lives until sd_runner_stop.
SdRunner *sd_runner_start(const char *host, const char *pairing_path, const char *bundle_id, const char *env,
                          uint8_t ios_major, char *err, size_t err_len);
void sd_runner_stop(SdRunner *r);
