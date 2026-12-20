#ifndef LUMEN_WINDOWS_AUDIO_H
#define LUMEN_WINDOWS_AUDIO_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Checks capture session state without activating a microphone or reading audio. */
bool lumen_windows_capture_is_active(void);

/* Best-effort read of the current user's camera-use indicator. */
bool lumen_windows_camera_is_active(void);

#ifdef __cplusplus
}
#endif

#endif
