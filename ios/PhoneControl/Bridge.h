// The Rust library in ios/Native, as Swift sees it.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct RRDevice RRDevice;
typedef struct SkyWatch SkyWatch;
#include "Pair.h"
#include "Reach.h"
#include "Image.h"
#include "Context.h"
void rr_device_close(RRDevice *);
void rr_device_bare_inputs(RRDevice *, bool);
void rr_device_stop_at(RRDevice *, const uint8_t *);
void rr_flag_raise(uint8_t *);
void rr_string_free(char *);
char *rr_device_tap(RRDevice *, double, double);
char *rr_device_activate(RRDevice *, const char *);
char *rr_device_swipe(RRDevice *, double, double, double, double, uint32_t ms);
char *rr_device_type(RRDevice *, const char *);
char *rr_device_paste(RRDevice *, const char *);
char *rr_device_button(RRDevice *, const char *);
uint8_t *rr_device_screenshot(RRDevice *, size_t *length, char **error);
void rr_bytes_free(uint8_t *, size_t);
SkyWatch *sky_watch_open(const RRDevice *);
int32_t sky_watch_read(SkyWatch *, void *, bool (*)(void *, const uint8_t *, size_t, uint32_t));
void sky_watch_close(SkyWatch *);
bool sky_stream_end(const RRDevice *);
