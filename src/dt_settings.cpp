// The native settings screen's model. See dt_settings.h.
#include "dt_settings.h"

#include "settings_c/dt_settings_c.h"

#include <rex/cvar.h>
#include <rex/ui/keybinds.h>
#include <rex/ui/virtual_key.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <set>
#include <string>
#include <string_view>
#include <vector>

// dt_settings_ui.swift
extern "C" void dt_settings_ui_toggle(void);

namespace dt_settings {
namespace {

Hooks g_hooks;
std::atomic<bool> g_open{false};
bool g_changed = false;   // since the screen opened: save when it closes
// Settings already waiting for a restart when the screen opened (set on the
// command line or in daytona.ini): the notice counts only the screen's own.
std::set<std::string> g_pending_at_open;

size_t PendingRestart() {
    size_t count = 0;
    for (const std::string& name : rex::cvar::GetPendingRestartFlags()) {
        if (g_pending_at_open.count(name) == 0) ++count;
    }
    return count;
}

// --- The overlay's rules (rex/ui/overlay/settings_overlay.cpp) -------------

bool InCategory(const std::string& cat, std::string_view prefix) {
    return cat == prefix ||
           (cat.size() > prefix.size() && cat.compare(0, prefix.size(), prefix) == 0 &&
            cat[prefix.size()] == '/');
}

bool IsKeybindCategory(const std::string& cat) { return InCategory(cat, "Input/Keybinds"); }

// The overlay's player-facing categories, and this port's own (the 3D, and
// the picture quality: dt_plume.cpp's render_scale and msaa).
bool IsUserFacingCategory(const std::string& cat) {
    for (std::string_view allow : {"Audio", "Input", "UI/Window", "Daytona", "Graphics"}) {
        if (InCategory(cat, allow)) return true;
    }
    return false;
}

bool IsVisible(const rex::cvar::FlagEntry& entry, bool advanced) {
    // The overlay draws these as its own controls (the advanced switch) or
    // they only size its ImGui window.
    if (entry.name == "settings_show_advanced" || entry.name == "overlay_scale") return false;
    // This port's command-line switches: what to unpack, where the data lives.
    for (std::string_view cli : {"data_root", "prepare", "game", "update"}) {
        if (entry.name == cli) return false;
    }
    if (advanced) return true;
    if (entry.is_debug_only) return false;
    return IsUserFacingCategory(entry.category);
}

// The overlay's resolution presets ("" is the default).
constexpr const char* kResolutionPresets[] = {"",          "1280x720",  "1600x900",
                                              "1920x1080", "2560x1440", "3840x2160"};

// --- JSON -----------------------------------------------------------------

void Quote(std::string& out, std::string_view text) {
    out += '"';
    for (char c : text) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (static_cast<unsigned char>(c) < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out += c;
                }
        }
    }
    out += '"';
}

void Key(std::string& out, const char* key) {
    if (out.back() != '{' && out.back() != '[') out += ',';
    Quote(out, key);
    out += ':';
}

void Number(std::string& out, double value) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%.17g", value);
    out += buf;
}

const char* TypeName(rex::cvar::FlagType type) {
    using T = rex::cvar::FlagType;
    switch (type) {
        case T::Boolean: return "bool";
        case T::Int32:
        case T::Int64:
        case T::Uint32:
        case T::Uint64: return "int";
        case T::Double: return "double";
        case T::String: return "string";
        case T::Command: return "command";
    }
    return "string";
}

const char* LifecycleName(rex::cvar::Lifecycle lifecycle) {
    switch (lifecycle) {
        case rex::cvar::Lifecycle::kInitOnly: return "init";
        case rex::cvar::Lifecycle::kRequiresRestart: return "restart";
        case rex::cvar::Lifecycle::kHotReload: return "live";
    }
    return "live";
}

void WriteEntry(std::string& out, const rex::cvar::FlagEntry& entry,
                const std::vector<std::string>* allowed_override = nullptr,
                const std::string* value_override = nullptr) {
    const bool command = entry.type == rex::cvar::FlagType::Command;
    out += '{';
    Key(out, "name"), Quote(out, entry.name);
    Key(out, "type"), Quote(out, TypeName(entry.type));
    Key(out, "category"), Quote(out, entry.category);
    Key(out, "description"), Quote(out, entry.description);
    Key(out, "lifecycle"), Quote(out, LifecycleName(entry.lifecycle));
    Key(out, "value"), Quote(out, value_override ? *value_override
                                                 : (command ? std::string() : entry.getter()));
    Key(out, "defaultValue"), Quote(out, entry.default_value);
    Key(out, "modified"), out += (!command && rex::cvar::HasNonDefaultValue(entry.name))
                                     ? "true" : "false";
    Key(out, "keybind"), out += IsKeybindCategory(entry.category) ? "true" : "false";
    if (entry.constraints.min) Key(out, "min"), Number(out, *entry.constraints.min);
    if (entry.constraints.max) Key(out, "max"), Number(out, *entry.constraints.max);
    Key(out, "allowed");
    out += '[';
    for (const std::string& v : allowed_override ? *allowed_override
                                                 : entry.constraints.allowed_values) {
        if (out.back() != '[') out += ',';
        Quote(out, v);
    }
    out += ']';
    out += '}';
}

std::string Snapshot() {
    const bool advanced = rex::cvar::Query<bool>("settings_show_advanced");
    std::string out = "{";
    Key(out, "config"), Quote(out, g_hooks.config_name);
    Key(out, "advanced"), out += advanced ? "true" : "false";
    Key(out, "pendingRestart"), Number(out, double(PendingRestart()));
    Key(out, "canQuit"), out += g_hooks.quit ? "true" : "false";

    // The overlay's Display section.
    Key(out, "display");
    out += '[';
    if (const auto* res = rex::cvar::GetFlagInfo("resolution")) {
        const std::vector<std::string> presets(std::begin(kResolutionPresets),
                                               std::end(kResolutionPresets));
        WriteEntry(out, *res, &presets);
    }
    if (const auto* fs = rex::cvar::GetFlagInfo("fullscreen")) {
        if (out.back() != '[') out += ',';
        std::string now = g_hooks.get_fullscreen ? (g_hooks.get_fullscreen() ? "true" : "false")
                                                 : fs->getter();
        WriteEntry(out, *fs, nullptr, &now);
    }
    if (const auto* vsync = rex::cvar::GetFlagInfo("vsync")) {
        if (out.back() != '[') out += ',';
        WriteEntry(out, *vsync);
    }
    out += ']';

    // The list, in the registry's order, as the overlay draws it.
    Key(out, "entries");
    out += '[';
    for (const rex::cvar::FlagEntry& entry : rex::cvar::GetRegistry()) {
        if (!IsVisible(entry, advanced)) continue;
        if (out.back() != '[') out += ',';
        WriteEntry(out, entry);
    }
    out += ']';

    // Every key name a keybind can take, for the keybind menus.
    Key(out, "keys");
    out += '[';
    std::set<std::string> seen;
    for (unsigned code = 1; code < 0x100; ++code) {
        std::string name = rex::ui::VirtualKeyToString(static_cast<rex::ui::VirtualKey>(code));
        if (name.empty() || !seen.insert(name).second) continue;
        if (out.back() != '[') out += ',';
        Quote(out, name);
    }
    out += ']';
    out += '}';
    return out;
}

}  // namespace

void Configure(Hooks hooks) { g_hooks = std::move(hooks); }

void Toggle() { dt_settings_ui_toggle(); }

bool IsOpen() { return g_open.load(std::memory_order_relaxed); }

}  // namespace dt_settings

using namespace dt_settings;

extern "C" char* dt_settings_snapshot(void) {
    const std::string text = Snapshot();
    char* copy = static_cast<char*>(std::malloc(text.size() + 1));
    std::memcpy(copy, text.c_str(), text.size() + 1);
    return copy;
}

extern "C" void dt_settings_free(char* text) { std::free(text); }

extern "C" bool dt_settings_set(const char* name, const char* value) {
    const std::string_view n(name);
    // As the overlay does: fullscreen changes the window now, and the cvar so
    // that it is saved.
    if (n == "fullscreen" && g_hooks.set_fullscreen) {
        g_hooks.set_fullscreen(std::string_view(value) == "true");
    }
    const bool ok = rex::cvar::SetFlagByName(n, value);
    g_changed = g_changed || ok;
    return ok;
}

extern "C" void dt_settings_reset(const char* name) {
    rex::cvar::ResetToDefault(name);
    g_changed = true;
}

extern "C" void dt_settings_reset_all(void) {
    rex::cvar::ResetAllToDefaults();
    g_changed = true;
}

extern "C" void dt_settings_run(const char* name) { rex::cvar::InvokeCommand(name, ""); }

extern "C" void dt_settings_opened(void) {
    g_changed = false;
    static bool first = true;
    if (first) {   // what this run started with, not what an earlier visit changed
        first = false;
        const auto pending = rex::cvar::GetPendingRestartFlags();
        g_pending_at_open.insert(pending.begin(), pending.end());
    }
    g_open = true;
}

extern "C" void dt_settings_closed(void) {
    g_open = false;
    if (g_changed && g_hooks.save) g_hooks.save();
    g_changed = false;
}

extern "C" void dt_settings_quit(void) {
    if (g_hooks.quit) g_hooks.quit();
}
