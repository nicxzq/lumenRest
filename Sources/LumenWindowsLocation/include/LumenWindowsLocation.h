#ifndef LUMEN_WINDOWS_LOCATION_H
#define LUMEN_WINDOWS_LOCATION_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LumenWindowsLocation LumenWindowsLocation;

/* Use all three functions on the owning Win32 message-loop thread.
   Start only after opt-in, with the app in the foreground if consent is needed. */
LumenWindowsLocation *lumen_windows_location_start(void);
void lumen_windows_location_stop(LumenWindowsLocation *location);

/* Advances pending work without waiting for a fix. Outputs are set on success. */
bool lumen_windows_location_read(LumenWindowsLocation *location, double *latitude, double *longitude);

/* Worker-thread HTTPS lookup. Returns bytes written, 0 on failure, or -1
   when proxy configuration prevents a direct lookup. */
int32_t lumen_windows_ip_location(uint8_t *bytes, uint32_t capacity);

#ifdef __cplusplus
}
#endif

#endif
