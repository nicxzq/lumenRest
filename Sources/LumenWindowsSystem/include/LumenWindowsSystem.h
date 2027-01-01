#ifndef LUMEN_WINDOWS_SYSTEM_H
#define LUMEN_WINDOWS_SYSTEM_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Call on the message-loop thread. Output must hold nine UTF-16 code units. */
bool lumen_windows_prompt_pin(void *owner, const uint16_t *title, const uint16_t *prompt,
                              uint16_t *output, bool chinese);
void lumen_windows_cancel_pin(void);
bool lumen_windows_pin_smoke(void *owner);
bool lumen_windows_is_window_cloaked(void *window);
bool lumen_windows_set_crash_restart(bool enabled);

#ifdef __cplusplus
}
#endif

#endif
