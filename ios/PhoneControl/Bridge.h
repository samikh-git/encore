// The Rust library in ios/Native, as Swift sees it.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct RRDevice RRDevice;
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
