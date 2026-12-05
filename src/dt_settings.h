// The native settings screen (Mac, iPhone / iPad, Apple Vision Pro): the same
// settings as the SDK's ImGui settings overlay (F4 / Start+Select), drawn with
// the platform's own controls in SwiftUI (src/dt_settings_ui.swift).
//
// The list is built here, from the cvar registry, by the overlay's own rules
// (rex/ui/overlay/settings_overlay.cpp): the player settings -- the Audio,
// Input and UI/Window categories, debug-only cvars left out -- or, with "Show
// advanced settings", every cvar; its Display section (resolution preset,
// fullscreen, vsync); keybind rows; reset, reset all, the restart notice and
// saving to daytona.ini. This port adds its own Daytona settings (the Apple
// Vision Pro 3D) to the player list, and leaves out the command-line-only ones.
// The SwiftUI side only decides how each row looks: a switch, a menu, a slider,
// a stepper or a text field, with a readable title and the cvar's description.
//
// Elsewhere (Windows, Linux) the ImGui overlay is used as before.
#pragma once

#include <functional>
#include <string>

namespace dt_settings {

struct Hooks {
    std::function<void()> save;                  // write daytona.ini
    std::function<void()> quit;                  // quit the game
    std::function<bool()> get_fullscreen;        // the window's state now
    std::function<void(bool)> set_fullscreen;    // change it
    std::string config_name;                     // "daytona.ini"
};

// Once, before the screen is first opened.
void Configure(Hooks hooks);

// Any thread: open the screen, or close it if it is open.
void Toggle();

// Any thread: the screen is open.
bool IsOpen();

}  // namespace dt_settings
