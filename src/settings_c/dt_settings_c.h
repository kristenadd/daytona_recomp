// The settings screen's C interface, for the native settings UI
// (src/dt_settings_ui.swift, which imports it as the DaytonaSettingsC module).
// Implemented in src/dt_settings.cpp; see src/dt_settings.h.
//
// Main thread. Settings are named by their cvar; values are the cvar's text
// ("true", "42", "1.5", "Space").
#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Everything the screen shows, as JSON (see dt_settings.cpp, Snapshot):
// the settings the SDK's settings overlay would list, in its order, with the
// values, defaults, ranges and choices to draw them by. Free with
// dt_settings_free.
char* dt_settings_snapshot(void);
void dt_settings_free(char* text);

// Change, reset or run a setting. false: the value was refused.
bool dt_settings_set(const char* name, const char* value);
void dt_settings_reset(const char* name);
void dt_settings_reset_all(void);
void dt_settings_run(const char* name);

// The screen opened / closed. Closing saves daytona.ini if anything changed.
void dt_settings_opened(void);
void dt_settings_closed(void);

// Quit the game (the Mac's "Quit" button).
void dt_settings_quit(void);

#ifdef __cplusplus
}
#endif
