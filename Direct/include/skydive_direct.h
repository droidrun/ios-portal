// C interface of the skydive-direct Rust library (Direct/src/lib.rs).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SdSession SdSession;
typedef struct { uint16_t x; uint16_t y; uint32_t at_ms; } SdPoint;
typedef void (*SdFrameCallback)(void *ctx, const uint8_t *data, size_t len);
typedef void (*SdNoteCallback)(void *ctx, const char *text);

SdSession *sd_open(const char *host, const char *pairing_path, void *ctx, SdFrameCallback on_frame, SdNoteCallback on_note);
int32_t sd_connect(SdSession *s, char *err, size_t err_len);
int32_t sd_refresh(SdSession *s, char *err, size_t err_len);
int32_t sd_touch(SdSession *s, bool touching, uint16_t x, uint16_t y, char *err, size_t err_len);
int32_t sd_stroke(SdSession *s, const SdPoint *points, size_t count, char *err, size_t err_len);
int32_t sd_key(SdSession *s, uint16_t usage, bool down, char *err, size_t err_len);
int32_t sd_button(SdSession *s, uint16_t page, uint16_t usage, char *err, size_t err_len);
void sd_close(SdSession *s);
