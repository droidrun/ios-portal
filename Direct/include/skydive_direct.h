// C interface of the skydive-direct Rust library (Direct/src/lib.rs).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SdSession SdSession;
typedef struct { uint16_t x; uint16_t y; uint32_t at_ms; } SdPoint;
typedef void (*SdNoteCallback)(void *ctx, const char *text);

/// `port`: the pairing service's, or 0 for the usual one.
/// `disk_image`: folder of the downloaded developer disk image, loaded when the phone has none, or NULL.
SdSession *sd_open(const char *host, uint16_t port, const char *pairing_path, const char *disk_image, void *ctx,
                   SdNoteCallback on_note);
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
/// Ends the connection now, from any thread: a call that waits fails at once. Close the session afterwards.
void sd_cancel(const SdSession *s);
void sd_close(SdSession *s);

// Pairing on the phone itself, from iOS 27 (Direct/src/pair.rs).
typedef struct SdPairing SdPairing;
SdPairing *sd_pair_new(const char *name, const char *identity);
uint16_t sd_pair_port(const SdPairing *p);
const char *sd_pair_service(const SdPairing *p);
/// One `key=value` per line.
const char *sd_pair_txt(const SdPairing *p);
/// Blocks until paired (0) or failed or cancelled (-1, reason in `err`). Each try calls `on_code` with the code
/// to type in Settings; a failed try calls `on_failed`.
int32_t sd_pair_wait(const SdPairing *p, const char *out_path, void *ctx, SdNoteCallback on_code,
                     SdNoteCallback on_failed, char *err, size_t err_len);
void sd_pair_cancel(const SdPairing *p);
void sd_pair_free(SdPairing *p);
