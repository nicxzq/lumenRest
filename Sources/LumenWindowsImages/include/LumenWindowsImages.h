#ifndef LUMEN_WINDOWS_IMAGES_H
#define LUMEN_WINDOWS_IMAGES_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns an HBITMAP owned by the caller, or NULL. */
void *lumen_windows_load_backdrop(const uint16_t *path);

/* Returns a caller-owned HICON. Negative progress draws the app icon. */
void *lumen_windows_create_tray_icon(double progress);

#ifdef __cplusplus
}
#endif

#endif
