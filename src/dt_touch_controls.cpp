// iPhone / iPad touch controls (dt_touch_controls.h). Port-only.
//
// Follows the OutRun 2006 port's touch controls (ios/source/touch_controls.cpp):
// the same race and menu layouts, sizes, tap / swipe / joystick rules and
// opacities, with Xbox buttons for PlayStation ones. Two differences of
// plumbing: the touches drive an SDL virtual gamepad (the SDK reads pads, not
// a pad sample the port fills), and the art is drawn with ImGui's vector
// primitives through the overlay the native renderer composites (no textures:
// uploading one inside the present pass is what the renderer avoids).
//
// Positions are in "screen heights": y runs 0..1 down the screen and x
// 0..aspect, so the controls keep their size and shape on every screen. The
// controls run once per present, on the render thread (OnDraw).
#include "dt_touch_controls.h"

#include "dt_plume.h"

#include <rex/logging.h>
#include <rex/ui/imgui_dialog.h>
#include <rex/ui/imgui_drawer.h>
#include <imgui.h>

#include <SDL3/SDL_events.h>
#include <SDL3/SDL_gamepad.h>
#include <SDL3/SDL_hints.h>
#include <SDL3/SDL_init.h>
#include <SDL3/SDL_joystick.h>
#include <SDL3/SDL_properties.h>
#include <SDL3/SDL_timer.h>
#include <SDL3/SDL_video.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <functional>
#include <initializer_list>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace dt_touch {
namespace {

enum Id : int {
    SteerL, SteerR, Gas, Brake, View, ShiftDown, ShiftUp, Pause,
    BA, BB, BX, BY, BStart, Gear, Stick, Knob, IdCount
};
enum class Layout { None, Race, Menu };
std::function<void()> g_settings_action;   // SetSettingsAction
enum class Target { None, Steer, Pedals, Button, Gesture, Stick };
struct Widget {
    float cx{}, cy{}, w{}, h{};
    bool round{}, shown{};
};
struct Finger {
    SDL_FingerID id{};
    float x0{}, y0{}, x{}, y{}, ax{}, ay{};   // start, now, swipe anchor
    Uint64 t0{};
    Target target{Target::None};
    int button{-1};
    bool moved{}, seen{};
};

// The pad bits a control sets (Xbox 360 pad, as the game reads it).
enum Pad : std::uint32_t {
    PadUp = 1u << 0, PadDown = 1u << 1, PadLeft = 1u << 2, PadRight = 1u << 3,
    PadA = 1u << 4, PadB = 1u << 5, PadX = 1u << 6, PadY = 1u << 7,
    PadStart = 1u << 8, PadBack = 1u << 9, PadLB = 1u << 10, PadRB = 1u << 11,
};
// The race buttons, from the game's own HELP & OPTIONS > Controls screen:
// LB / RB downshift / upshift, START is the pause menu, and the camera is on
// the D-pad -- Up / Down / Left / Right pick V.R.1 (front) / V.R.2 (inside) /
// V.R.3 (back) / V.R.4 (far). (X A Y B select gears 1-4 directly; the pad has
// no single "change view" button, so ours steps through the four views.)
constexpr std::uint32_t kShiftDownBits = PadLB, kShiftUpBits = PadRB, kPauseBits = PadStart;
constexpr std::uint32_t kViews[] = {PadUp, PadDown, PadLeft, PadRight};

// Tuning, in screen heights and milliseconds (OutRun's, which counts 60 Hz pad
// samples: 3 samples = 50 ms).
constexpr float TapSlop = 0.035f;      // a tap moves less than this
constexpr Uint64 TapMs = 400;          // and is shorter than this
constexpr float SwipeStep = 0.08f;     // a swipe (and each repeat of a long drag)
constexpr float RaceAlphaStart = 0.9f, RaceAlphaRacing = 0.35f, MenuAlpha = 0.45f;
// OutRun fades after the race clock's GO; Daytona's clock is not read here, so
// the race layout stays opaque through a countdown's worth of time, then fades.
constexpr Uint64 RaceOpaqueMs = 4500, FadeMs = 500;
// Menu joystick: a direction once the knob is this far out (of the base's
// radius), then repeats while held, like a held D-pad.
constexpr float StickDeadzone = 0.35f, StickTravel = 0.55f;
constexpr Uint64 StickDelayMs = 400, StickRepeatMs = 133, PressMs = 50;
// Taps and swipes are queued presses: 50 ms on, 33 ms off.
constexpr Uint64 QueueOnMs = 50, QueueCycleMs = 83;

struct RawFinger {
    SDL_FingerID id;
    float x, y;   // normalized 0..1
};

struct Shared {   // written by the SDL event watch, read by the render thread
    std::mutex mutex;
    std::vector<RawFinger> fingers;
    int controllers = 0;   // connected game controllers, not counting ours
} shared;

struct State {
    SDL_Joystick* pad{};
    bool controller{};
    float aspect{0};   // screen width / height (0: not known yet)
    struct { float left{}, right{}, top{}, bottom{}; } insets;
    Uint64 insets_at{};
    Layout layout{Layout::None};
    Uint64 layout_since{};
    std::array<Widget, IdCount> w{};
    float steer_split{}, steer_right{}, pedal_split{}, pedal_left{}, zone_top{};
    std::vector<Finger> fingers;
    std::array<bool, IdCount> pressed{};
    std::deque<std::uint32_t> queue;
    Uint64 queue_at{};
    float knob_dx{}, knob_dy{};   // menu joystick knob, from the base's centre
    std::uint32_t stick_dir{};
    Uint64 stick_since{};
    unsigned view{};   // the camera the view button last chose (kViews; V.R.1 at the start)
    // A race the player is driving (dt_plume::PlayerRaceOnScreen: the race HUD
    // is drawn), as opposed to the attract race, which keeps the Xbox controls;
    // and the pause menu over a race, which shows them too.
    bool in_race{}, paused{};
    bool was_racing{};   // the layout last changed during a race (the pause menu)
    std::uint32_t sent_bits{~0u};
    int sent_lx{-1}, sent_lt{-1}, sent_rt{-1};
} s;

bool trace() {
    static const bool on = std::getenv("DT_TOUCH_TRACE") != nullptr;
    return on;
}
int mode_env() {
    static const int v = [] {
        const char* e = std::getenv("DT_IOS_TOUCH");
        return (e && *e) ? *e - '0' : 1;
    }();
    return v;
}
bool enabled() { return mode_env() != 0; }
bool forced() { return mode_env() == 2; }
bool active() { return enabled() && (!s.controller || forced()); }

float screen_aspect() { return s.aspect > 0 ? s.aspect : 2.17f; }

void read_safe_area(Uint64 now) {
    if (s.insets_at != 0 && now - s.insets_at < 2000) return;   // about every 2 s
    s.insets_at = now;
    int count = 0;
    SDL_Window** windows = SDL_GetWindows(&count);
    if (windows == nullptr) return;
    if (count > 0) {
        SDL_Rect safe;
        int w = 0, h = 0;
        if (SDL_GetWindowSafeArea(windows[0], &safe) && SDL_GetWindowSize(windows[0], &w, &h) &&
            w > 0 && h > 0) {
            s.insets.left = float(safe.x) / float(w);
            s.insets.top = float(safe.y) / float(h);
            s.insets.right = float(w - safe.x - safe.w) / float(w);
            s.insets.bottom = float(h - safe.y - safe.h) / float(h);
        }
    }
    SDL_free(windows);
}

void build_layout() {
    for (auto& w : s.w) w = Widget{};
    const float A = screen_aspect();
    const float left = s.insets.left * A + 0.03f, right = A - s.insets.right * A - 0.03f;
    const float top = s.insets.top + 0.03f, bottom = 1.f - s.insets.bottom - 0.02f;
    auto put = [](Id id, float cx, float cy, float w, float h, bool round) {
        s.w[id] = {cx, cy, w, h, round, true};
    };
    if (s.layout == Layout::Race) {
        put(SteerL, left + 0.13f, 0.64f, 0.17f, 0.25f, false);
        put(SteerR, left + 0.40f, 0.64f, 0.17f, 0.25f, false);
        put(View, left + 0.07f, bottom - 0.07f, 0.11f, 0.11f, true);
        put(Gas, right - 0.08f, bottom - 0.05f - 0.19f, 0.14f, 0.38f, false);
        put(Brake, right - 0.30f, bottom - 0.05f - 0.11f, 0.22f, 0.22f, false);
        put(ShiftDown, right - 0.30f - 0.065f, bottom - 0.27f - 0.09f, 0.11f, 0.11f, true);
        put(ShiftUp, right - 0.30f + 0.065f, bottom - 0.27f - 0.09f, 0.11f, 0.11f, true);
        put(Pause, right - 0.06f, top + 0.06f, 0.10f, 0.10f, true);
        s.steer_split = (s.w[SteerL].cx + s.w[SteerR].cx) * 0.5f;
        s.steer_right = left + 0.62f;
        s.pedal_split = right - 0.17f;
        s.pedal_left = right - 0.30f - 0.17f;
        s.zone_top = 0.30f;
    } else if (s.layout == Layout::Menu) {
        // Joystick (left) for the D-pad; face buttons as a diamond (right), as on the pad.
        put(Stick, left + 0.17f, bottom - 0.17f, 0.30f, 0.30f, true);
        put(Knob, s.w[Stick].cx + s.knob_dx, s.w[Stick].cy + s.knob_dy, 0.13f, 0.13f, true);
        const float cx = right - 0.17f, cy = bottom - 0.17f, d = 0.11f, size = 0.105f;
        put(BY, cx, cy - d, size, size, true);
        put(BB, cx + d, cy, size, size, true);
        put(BX, cx - d, cy, size, size, true);
        put(BA, cx, cy + d, size, size, true);
        // Small, above the diamond, to its right: "PRESS START", and pause's exit.
        put(BStart, cx + 0.07f, cy - d - 0.14f, 0.08f, 0.08f, true);
        // Top left: the settings (dt_settings.h), when the app has them.
        if (g_settings_action) put(Gear, left + 0.05f, top + 0.05f, 0.08f, 0.08f, true);
    }
}

int hit_button(float x, float y) {
    // Buttons only (the steering arrows and pedals are zones).
    for (int id : {View, ShiftDown, ShiftUp, Pause, BA, BB, BX, BY, BStart, Gear}) {
        const auto& w = s.w[id];
        if (w.shown && std::hypot(x - w.cx, y - w.cy) <= w.w * 0.62f) return id;
    }
    return -1;
}

void classify(Finger& f) {
    f.target = Target::None;
    f.button = -1;
    if (s.layout == Layout::None) return;
    if (const int b = hit_button(f.x, f.y); b >= 0) {
        f.target = Target::Button;
        f.button = b;
        return;
    }
    if (const auto& st = s.w[Stick];
        st.shown && std::hypot(f.x - st.cx, f.y - st.cy) <= st.w * 0.75f) {
        f.target = Target::Stick;
        return;
    }
    if (s.layout == Layout::Race) {
        if (f.y >= s.zone_top && f.x <= s.steer_right) f.target = Target::Steer;
        else if (f.y >= s.zone_top && f.x >= s.pedal_left) f.target = Target::Pedals;
    } else {
        f.target = Target::Gesture;
    }
}

void press(std::uint32_t bits) {
    if (s.queue.size() < 3u) s.queue.push_back(bits);
}
const char* target_name(const Finger& f) {
    switch (f.target) {
        case Target::Steer: return "steer";
        case Target::Pedals: return "pedals";
        case Target::Button: return "button";
        case Target::Gesture: return "gesture";
        case Target::Stick: return "stick";
        default: return "none";
    }
}
const char* dir_name(std::uint32_t d) {
    return d == PadLeft ? "left" : d == PadRight ? "right" : d == PadUp ? "up" : "down";
}

void gesture_move(Finger& f) {
    if (std::hypot(f.x - f.x0, f.y - f.y0) > TapSlop) f.moved = true;
    const float dx = f.x - f.ax, dy = f.y - f.ay;
    if (std::max(std::fabs(dx), std::fabs(dy)) < SwipeStep) return;
    const std::uint32_t dir = std::fabs(dx) >= std::fabs(dy) ? (dx < 0 ? PadLeft : PadRight)
                                                             : (dy < 0 ? PadUp : PadDown);
    press(dir);
    HapticsTick();
    f.ax = f.x;
    f.ay = f.y;
    tlog("[touch] swipe %s\n", dir_name(dir));
}

// Push this tick's pad to the virtual gamepad (only what changed).
void publish(std::uint32_t bits, int lx, bool lt, bool rt) {
    if (s.pad == nullptr) return;
    static constexpr std::pair<std::uint32_t, SDL_GamepadButton> kMap[] = {
        {PadUp, SDL_GAMEPAD_BUTTON_DPAD_UP}, {PadDown, SDL_GAMEPAD_BUTTON_DPAD_DOWN},
        {PadLeft, SDL_GAMEPAD_BUTTON_DPAD_LEFT}, {PadRight, SDL_GAMEPAD_BUTTON_DPAD_RIGHT},
        {PadA, SDL_GAMEPAD_BUTTON_SOUTH}, {PadB, SDL_GAMEPAD_BUTTON_EAST},
        {PadX, SDL_GAMEPAD_BUTTON_WEST}, {PadY, SDL_GAMEPAD_BUTTON_NORTH},
        {PadStart, SDL_GAMEPAD_BUTTON_START}, {PadBack, SDL_GAMEPAD_BUTTON_BACK},
        {PadLB, SDL_GAMEPAD_BUTTON_LEFT_SHOULDER}, {PadRB, SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER},
    };
    if (bits != s.sent_bits) {
        for (const auto& [bit, button] : kMap) {
            if (s.sent_bits == ~0u || ((bits ^ s.sent_bits) & bit) != 0) {
                SDL_SetJoystickVirtualButton(s.pad, button, (bits & bit) != 0);
            }
        }
        s.sent_bits = bits;
    }
    if (lx != s.sent_lx) {
        SDL_SetJoystickVirtualAxis(s.pad, SDL_GAMEPAD_AXIS_LEFTX, Sint16(lx));
        s.sent_lx = lx;
    }
    const int lt_v = lt ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN;
    const int rt_v = rt ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN;
    if (lt_v != s.sent_lt) {
        SDL_SetJoystickVirtualAxis(s.pad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER, Sint16(lt_v));
        s.sent_lt = lt_v;
    }
    if (rt_v != s.sent_rt) {
        SDL_SetJoystickVirtualAxis(s.pad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER, Sint16(rt_v));
        s.sent_rt = rt_v;
    }
}

// Once per present: read the touches and set the pad (OutRun's sample()).
void tick() {
    const Uint64 now = SDL_GetTicks();
    {
        std::lock_guard<std::mutex> lock(shared.mutex);
        const bool connected = shared.controllers > 0;
        if (connected != s.controller) {
            tlog("[touch] controls %s\n",
                 connected ? "hidden (controller)" : "shown (no controller)");
        }
        s.controller = connected;
    }
    if (!active()) {
        s.fingers.clear();
        s.queue.clear();
        s.pressed = {};
        publish(0, 0, false, false);
        return;
    }
    const bool in_race = dt_plume::PlayerRaceOnScreen();
    if (in_race != s.in_race) {
        tlog("[touch] %s\n", in_race ? "race HUD on screen" : "race HUD gone");
        s.in_race = in_race;
        if (!in_race) s.paused = false;
    }
    const Layout layout = (s.in_race && !s.paused) ? Layout::Race : Layout::Menu;
    if (layout != s.layout) {
        tlog("[touch] layout %s\n", layout == Layout::Race ? "race" : "menu");
        // Back from the pause menu, the race controls stay translucent (as
        // OutRun's do); a new race starts opaque.
        const bool resumed = layout == Layout::Race && s.layout_since != 0 && s.was_racing;
        s.was_racing = s.in_race;
        s.layout = layout;
        s.layout_since = resumed ? now - RaceOpaqueMs - FadeMs : now;
        for (auto& f : s.fingers) {   // held fingers do nothing until lifted
            f.target = Target::None;
            f.button = -1;
        }
        s.queue.clear();
        s.queue_at = 0;
    }
    {   // diagnostics: the 3D-scene signal, every 2 s
        static Uint64 last = 0;
        if (now - last > 2000) {
            last = now;
            tlog("[touch] k_8_8 binds/frame %u (layout %s)\n", dt_plume::Scene3DBinds(),
                 s.layout == Layout::Race ? "race" : "menu");
            if (trace()) tlog("[touch] 2D:%s\n", dt_plume::TakeBound2D().c_str());
        }
    }
    read_safe_area(now);
    build_layout();
    const float A = screen_aspect();

    std::vector<RawFinger> raw;
    {
        std::lock_guard<std::mutex> lock(shared.mutex);
        raw = shared.fingers;
    }
    bool tapped_a = false;   // a tap elsewhere (= A) this tick
    for (auto& f : s.fingers) f.seen = false;
    for (const RawFinger& r : raw) {
        const float x = r.x * A, y = r.y;
        auto it = std::find_if(s.fingers.begin(), s.fingers.end(),
                               [&](const Finger& f) { return f.id == r.id; });
        if (it == s.fingers.end()) {
            Finger f;
            f.id = r.id;
            f.x0 = f.x = f.ax = x;
            f.y0 = f.y = f.ay = y;
            f.t0 = now;
            f.seen = true;
            classify(f);
            s.fingers.push_back(f);
            tlog("[touch] down #%lld %s %d at %.2f,%.2f (%zu held)\n", (long long)f.id,
                 target_name(f), f.button, x, y, s.fingers.size());
        } else {
            it->x = x;
            it->y = y;
            it->seen = true;
            if (it->target == Target::Gesture) gesture_move(*it);
        }
    }
    for (auto it = s.fingers.begin(); it != s.fingers.end();) {
        if (it->seen) {
            ++it;
            continue;
        }
        tlog("[touch] up #%lld %s after %u ms\n", (long long)it->id, target_name(*it),
             unsigned(now - it->t0));
        if (it->target == Target::Gesture && !it->moved && now - it->t0 < TapMs) {
            tapped_a = true;
            press(PadA);
            HapticsTick();
            tlog("[touch] tap\n");
        }
        it = s.fingers.erase(it);
    }

    const auto before = s.pressed;
    s.pressed = {};
    // Menu joystick: the first finger on it moves the knob.
    std::uint32_t dir = 0;
    s.knob_dx = s.knob_dy = 0;
    for (const auto& f : s.fingers) {
        if (f.target != Target::Stick) continue;
        const auto& st = s.w[Stick];
        const float r = st.w * 0.5f;
        float dx = f.x - st.cx, dy = f.y - st.cy;
        const float len = std::hypot(dx, dy);
        if (len >= StickDeadzone * r) {
            dir = std::fabs(dx) >= std::fabs(dy) ? (dx < 0 ? PadLeft : PadRight)
                                                 : (dy < 0 ? PadUp : PadDown);
        }
        const float cap = StickTravel * r;
        if (len > cap) {
            dx *= cap / len;
            dy *= cap / len;
        }
        s.knob_dx = dx;
        s.knob_dy = dy;
        s.pressed[Knob] = true;
        break;
    }
    if (dir != s.stick_dir) {
        if (dir) tlog("[touch] stick %s\n", dir_name(dir));
        s.stick_dir = dir;
        s.stick_since = now;
        if (dir) HapticsTick();
    }
    bool stick_on = false;
    if (dir) {
        const Uint64 t = now - s.stick_since;
        stick_on = t < PressMs || (t >= StickDelayMs && (t - StickDelayMs) % StickRepeatMs < PressMs);
    }
    for (const auto& f : s.fingers) {
        switch (f.target) {
            case Target::Steer: s.pressed[f.x < s.steer_split ? SteerL : SteerR] = true; break;
            case Target::Pedals: s.pressed[f.x >= s.pedal_split ? Gas : Brake] = true; break;
            case Target::Button: s.pressed[f.button] = true; break;
            default: break;
        }
    }
    // A light tick for each control pressed (not the steering arrows or the pedals: held).
    for (int id : {View, ShiftDown, ShiftUp, Pause, BA, BB, BX, BY, BStart, Gear}) {
        if (s.pressed[id] && !before[id]) HapticsTick();
    }
    // The gear opens the settings when it is let go (the press is not the pad's).
    if (!s.pressed[Gear] && before[Gear] && g_settings_action) {
        tlog("[touch] settings\n");
        g_settings_action();
    }
    // The pause button switches to the menu controls for the pause menu (the
    // HUD may stay drawn under it); A / B / START there returns to the race
    // controls, and leaving the race takes the HUD away.
    const bool a_edge = (s.pressed[BA] && !before[BA]) || (s.pressed[BStart] && !before[BStart]);
    if (s.layout == Layout::Menu && s.paused && (a_edge || tapped_a)) {
        s.paused = false;
        tlog("[touch] pause menu closed\n");
    }
    if (s.layout == Layout::Menu && s.paused && s.pressed[BB] && !before[BB]) {
        s.paused = false;
        tlog("[touch] pause menu closed (B)\n");
    }
    if (s.layout == Layout::Race && s.pressed[Pause] && !before[Pause]) {
        s.paused = true;
        tlog("[touch] paused: menu controls\n");
    }
    // Change view: each press steps to the next camera (one D-pad press).
    if (s.pressed[View] && !before[View]) {
        s.view = (s.view + 1u) % 4u;
        press(kViews[s.view]);
        tlog("[touch] view V.R.%u\n", s.view + 1u);
    }

    std::uint32_t b = 0;
    int lx = 0;
    if (s.pressed[SteerL] != s.pressed[SteerR]) {
        lx = s.pressed[SteerL] ? SDL_JOYSTICK_AXIS_MIN : SDL_JOYSTICK_AXIS_MAX;
    }
    if (s.pressed[ShiftDown]) b |= kShiftDownBits;
    if (s.pressed[ShiftUp]) b |= kShiftUpBits;
    if (s.pressed[Pause]) b |= kPauseBits;
    if (s.pressed[BA]) b |= PadA;
    if (s.pressed[BB]) b |= PadB;
    if (s.pressed[BX]) b |= PadX;
    if (s.pressed[BY]) b |= PadY;
    if (s.pressed[BStart]) b |= PadStart;
    if (stick_on) b |= dir;
    if (!s.queue.empty()) {
        if (s.queue_at == 0) s.queue_at = now;
        const Uint64 t = now - s.queue_at;
        if (t < QueueOnMs) b |= s.queue.front();
        if (t >= QueueCycleMs) {
            s.queue.pop_front();
            s.queue_at = s.queue.empty() ? 0 : now;
        }
    }
    publish(b, lx, s.pressed[Brake], s.pressed[Gas]);
}

// ---- art ----------------------------------------------------------------
// White glyph with a dark edge, over an optional dark fill: readable on the
// sky and on the road (OutRun's look). Glyph coordinates: -1..1 over the
// widget's height, x scaled alike.
struct Pen {
    ImDrawList* dl;
    ImVec2 c;
    float s;       // pixels per glyph unit
    float alpha;
    ImVec2 P(float x, float y) const { return ImVec2(c.x + x * s, c.y + y * s); }
    ImU32 white(float a = 1.f) const { return IM_COL32(255, 255, 255, int(255 * alpha * a)); }
    ImU32 dark(float a) const { return IM_COL32(0, 0, 0, int(255 * alpha * a)); }
    ImU32 tint(ImU32 rgb) const {
        return (rgb & ~IM_COL32_A_MASK) | (ImU32(255 * alpha) << IM_COL32_A_SHIFT);
    }
    // A stroke: the dark edge under it, then the line.
    void line(std::initializer_list<ImVec2> pts, float width, ImU32 colour = 0) const {
        std::vector<ImVec2> v;
        for (const ImVec2& p : pts) v.push_back(P(p.x, p.y));
        dl->AddPolyline(v.data(), int(v.size()), dark(0.55f), ImDrawFlags_None,
                        (width + 0.14f) * s);
        dl->AddPolyline(v.data(), int(v.size()), colour ? colour : white(), ImDrawFlags_None,
                        width * s);
    }
    void fill_poly(std::initializer_list<ImVec2> pts) const {
        std::vector<ImVec2> v;
        for (const ImVec2& p : pts) v.push_back(P(p.x, p.y));
        dl->AddPolyline(v.data(), int(v.size()), dark(0.55f), ImDrawFlags_Closed, 0.14f * s);
        dl->AddConvexPolyFilled(v.data(), int(v.size()), white());
    }
    void ring(float r, float width) const {
        dl->AddCircle(c, r * s, dark(0.55f), 64, (width + 0.14f) * s);
        dl->AddCircle(c, r * s, white(), 64, width * s);
    }
    void disc(float r, float a) const { dl->AddCircleFilled(c, r * s, dark(a), 64); }
    void rounded_box(float hx, float hy, float rad, float width) const {
        const ImVec2 a = P(-hx, -hy), b = P(hx, hy);
        dl->AddRect(a, b, dark(0.55f), rad * s, 0, (width + 0.14f) * s);
        dl->AddRect(a, b, white(), rad * s, 0, width * s);
    }
    void fill_box(float hx, float hy, float rad, float a) const {
        dl->AddRectFilled(P(-hx, -hy), P(hx, hy), dark(a), rad * s);
    }
    void box(float x0, float y0, float x1, float y1, float rad) const {
        dl->AddRect(P(x0, y0), P(x1, y1), dark(0.55f), rad * s, 0, 0.14f * s);
        dl->AddRectFilled(P(x0, y0), P(x1, y1), white(), rad * s);
    }
    // An arc of radius r from angle a0 to a1 (degrees, y down: -90 is the top).
    void arc(float cx, float cy, float r, float a0, float a1, float width, ImU32 colour) const {
        for (int pass = 0; pass < 2; ++pass) {
            dl->PathArcTo(P(cx, cy), r * s, a0 * 0.0174533f, a1 * 0.0174533f, 24);
            dl->PathStroke(pass == 0 ? dark(0.55f) : colour, ImDrawFlags_None,
                           pass == 0 ? (width + 0.14f) * s : width * s);
        }
    }
};

// Xbox 360 face-button colours.
constexpr ImU32 kGreen = IM_COL32(96, 200, 60, 255), kRed = IM_COL32(230, 60, 50, 255),
                kBlue = IM_COL32(60, 140, 240, 255), kYellow = IM_COL32(245, 200, 40, 255);

void draw_widget(ImDrawList* dl, Id id, const Widget& w, float h, float alpha) {
    const float scale = s.pressed[id] ? 0.92f : 1.f;
    Pen p{dl, ImVec2(w.cx * h, w.cy * h), w.h * h * 0.5f * scale, alpha};
    // Buttons: a dark disc and a ring, with the symbol in it.
    auto button = [&] {
        p.disc(0.92f, 0.38f);
        p.ring(0.86f, 0.08f);
    };
    const float lw = 0.14f;   // letter stroke width
    switch (id) {
        case SteerL:
        case SteerR: {
            const float d = id == SteerL ? 1.f : -1.f;
            p.line({{0.32f * d, -0.72f}, {-0.30f * d, 0.f}, {0.32f * d, 0.72f}}, 0.30f);
            break;
        }
        case Gas:
            p.fill_box(0.30f, 0.92f, 0.14f, 0.38f);
            p.rounded_box(0.27f, 0.88f, 0.12f, 0.07f);
            for (int i = 0; i < 7; ++i) {
                const float y = -0.66f + 0.22f * i;
                p.line({{-0.14f, y}, {0.14f, y}}, 0.10f);
            }
            break;
        case Brake:
            p.fill_box(0.90f, 0.90f, 0.18f, 0.38f);
            p.rounded_box(0.86f, 0.86f, 0.16f, 0.08f);
            for (int i = 0; i < 4; ++i) {
                const float y = -0.48f + 0.32f * i;
                p.line({{-0.55f, y}, {0.55f, y}}, 0.14f);
            }
            break;
        case View:   // a camera
            button();
            p.box(-0.47f, -0.24f, 0.13f, 0.24f, 0.06f);
            p.fill_poly({{0.08f, 0.f}, {0.45f, -0.24f}, {0.45f, 0.24f}});
            break;
        case ShiftUp:
            button();
            p.fill_poly({{0.f, -0.40f}, {0.40f, 0.28f}, {-0.40f, 0.28f}});
            break;
        case ShiftDown:
            button();
            p.fill_poly({{-0.40f, -0.28f}, {0.40f, -0.28f}, {0.f, 0.40f}});
            break;
        case Pause:
            button();
            p.box(-0.24f, -0.34f, -0.08f, 0.34f, 0.03f);
            p.box(0.08f, -0.34f, 0.24f, 0.34f, 0.03f);
            break;
        case BA: {   // the letters, drawn as strokes in the pad's colours
            button();
            const ImU32 c = p.tint(kGreen);
            p.line({{-0.30f, 0.40f}, {0.f, -0.40f}, {0.30f, 0.40f}}, lw, c);
            p.line({{-0.17f, 0.10f}, {0.17f, 0.10f}}, lw, c);
            break;
        }
        case BB: {
            button();
            const ImU32 c = p.tint(kRed);
            p.line({{0.04f, -0.40f}, {-0.22f, -0.40f}, {-0.22f, 0.40f}, {0.06f, 0.40f}}, lw, c);
            p.line({{-0.22f, 0.f}, {0.06f, 0.f}}, lw, c);
            p.arc(0.04f, -0.20f, 0.20f, -90.f, 90.f, lw, c);
            p.arc(0.06f, 0.20f, 0.20f, -90.f, 90.f, lw, c);
            break;
        }
        case BX: {
            button();
            const ImU32 c = p.tint(kBlue);
            p.line({{-0.30f, -0.38f}, {0.30f, 0.38f}}, lw, c);
            p.line({{-0.30f, 0.38f}, {0.30f, -0.38f}}, lw, c);
            break;
        }
        case BY: {
            button();
            const ImU32 c = p.tint(kYellow);
            p.line({{-0.30f, -0.40f}, {0.f, 0.f}, {0.30f, -0.40f}}, lw, c);
            p.line({{0.f, 0.f}, {0.f, 0.40f}}, lw, c);
            break;
        }
        case Gear: {   // a cog: eight teeth round a ring
            button();
            for (int i = 0; i < 8; ++i) {
                const float a = i * 0.785398f, ca = std::cos(a), sa = std::sin(a);
                const float r0 = 0.30f, r1 = 0.50f, hw = 0.09f;
                p.fill_poly({{ca * r0 - sa * hw, sa * r0 + ca * hw},
                             {ca * r1 - sa * hw, sa * r1 + ca * hw},
                             {ca * r1 + sa * hw, sa * r1 - ca * hw},
                             {ca * r0 + sa * hw, sa * r0 - ca * hw}});
            }
            p.ring(0.28f, 0.14f);
            break;
        }
        case BStart:   // the Xbox 360 START symbol
            button();
            p.fill_poly({{-0.22f, -0.36f}, {0.36f, 0.f}, {-0.22f, 0.36f}});
            break;
        case Stick:   // rim, and an arrow each way
            p.disc(0.95f, 0.38f);
            p.ring(0.90f, 0.05f);
            p.fill_poly({{0.f, -0.80f}, {0.13f, -0.64f}, {-0.13f, -0.64f}});
            p.fill_poly({{0.f, 0.80f}, {-0.13f, 0.64f}, {0.13f, 0.64f}});
            p.fill_poly({{-0.80f, 0.f}, {-0.64f, -0.13f}, {-0.64f, 0.13f}});
            p.fill_poly({{0.80f, 0.f}, {0.64f, 0.13f}, {0.64f, -0.13f}});
            break;
        case Knob:
            p.disc(0.90f, 0.38f);
            p.ring(0.80f, 0.16f);
            break;
        default:
            break;
    }
}

class TouchOverlay final : public rex::ui::ImGuiDialog {
 public:
    explicit TouchOverlay(rex::ui::ImGuiDrawer* drawer) : ImGuiDialog(drawer) {}

 protected:
    void OnDraw(ImGuiIO& io) override {
        const float W = io.DisplaySize.x, H = io.DisplaySize.y;
        if (W > 0 && H > 0) s.aspect = W / H;
        tick();
        if (!active() || s.layout == Layout::None || W <= 0 || H <= 0) return;
        float base = MenuAlpha;
        if (s.layout == Layout::Race) {
            const Uint64 since = SDL_GetTicks() - s.layout_since;
            const float t = since <= RaceOpaqueMs
                                ? 0.f
                                : std::min(1.f, float(since - RaceOpaqueMs) / float(FadeMs));
            base = RaceAlphaStart + (RaceAlphaRacing - RaceAlphaStart) * t;
        }
        ImDrawList* dl = ImGui::GetBackgroundDrawList();
        for (int id = 0; id < IdCount; ++id) {
            const auto& w = s.w[id];
            if (!w.shown) continue;
            const bool down = s.pressed[id];
            draw_widget(dl, Id(id), w, H, down ? std::max(0.9f, base) : base);
        }
    }
};

bool SDLCALL OnEvent(void*, SDL_Event* e) {
    switch (e->type) {
        case SDL_EVENT_GAMEPAD_ADDED:
        case SDL_EVENT_GAMEPAD_REMOVED: {
            if (SDL_IsJoystickVirtual(e->gdevice.which)) return true;
            std::lock_guard<std::mutex> lock(shared.mutex);
            shared.controllers = std::max(
                0, shared.controllers + (e->type == SDL_EVENT_GAMEPAD_ADDED ? 1 : -1));
            return true;
        }
        case SDL_EVENT_FINGER_DOWN:
        case SDL_EVENT_FINGER_MOTION: {
            std::lock_guard<std::mutex> lock(shared.mutex);
            auto it = std::find_if(shared.fingers.begin(), shared.fingers.end(),
                                   [&](const RawFinger& f) { return f.id == e->tfinger.fingerID; });
            if (it == shared.fingers.end()) {
                shared.fingers.push_back({e->tfinger.fingerID, e->tfinger.x, e->tfinger.y});
            } else {
                it->x = e->tfinger.x;
                it->y = e->tfinger.y;
            }
            return true;
        }
        case SDL_EVENT_FINGER_UP:
        case SDL_EVENT_FINGER_CANCELED: {
            std::lock_guard<std::mutex> lock(shared.mutex);
            std::erase_if(shared.fingers,
                          [&](const RawFinger& f) { return f.id == e->tfinger.fingerID; });
            return true;
        }
        default:
            return true;
    }
}

// The game's rumble, sent to our virtual pad: played on the Taptic Engine
// while the touch controls are what the player is holding.
bool SDLCALL OnRumble(void*, Uint16 low, Uint16 high) {
    if (active()) HapticsRumble(float(low) / 65535.f, float(high) / 65535.f);
    return true;
}

}  // namespace

void tlog(const char* fmt, ...) {
    char line[4096];
    va_list a;
    va_start(a, fmt);
    std::vsnprintf(line, sizeof line, fmt, a);
    va_end(a);
    if (trace()) std::fputs(line, stderr);
    // Always to <home>/Library/Caches/touch.log (about 512 KB, the previous one
    // kept as touch.old.log), so an intermittent problem met in ordinary play
    // can be read afterwards. Each line starts with SDL's ms since launch.
    static std::mutex m;
    std::lock_guard<std::mutex> lock(m);
    static std::FILE* f = nullptr;
    static long size = 0;
    static std::string path, old;
    if (path.empty()) {
        const char* home = std::getenv("HOME");
        if (!home) return;
        path = std::string(home) + "/Library/Caches/touch.log";
        old = std::string(home) + "/Library/Caches/touch.old.log";
    }
    if (f && size > 512 * 1024) {
        std::fclose(f);
        f = nullptr;
        std::rename(path.c_str(), old.c_str());
    }
    if (!f) {
        f = std::fopen(path.c_str(), "a");
        if (!f) return;
        std::fseek(f, 0, SEEK_END);
        size = std::ftell(f);
        size += std::fprintf(f, "---- %u launch or reopen\n", unsigned(SDL_GetTicks()));
    }
    size += std::fprintf(f, "%u %s", unsigned(SDL_GetTicks()), line);
    std::fflush(f);
}

void Init() {
    static bool done = false;
    if (done || !enabled()) return;
    done = true;

    // A touch must not also arrive as a mouse click: the keyboard/mouse driver
    // binds the left mouse button to the right trigger.
    SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
    // Defer no screen-edge system gestures. The OutRun port found that with the
    // edges deferred, iOS (iPhone, Dynamic Island, iOS 27) sometimes held every
    // later touch and the touch controls froze. "1" auto-hides the home
    // indicator, which SDL pairs with deferring no edge.
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "1");

    if (!SDL_InitSubSystem(SDL_INIT_GAMEPAD)) {
        tlog("[touch] SDL gamepad init failed: %s\n", SDL_GetError());
        return;
    }
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.naxes = SDL_GAMEPAD_AXIS_COUNT;
    desc.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
    desc.name = "Touch Controls";
    desc.Rumble = OnRumble;
    const SDL_JoystickID id = SDL_AttachVirtualJoystick(&desc);
    SDL_Joystick* pad = id != 0 ? SDL_OpenJoystick(id) : nullptr;
    if (pad == nullptr) {
        tlog("[touch] no virtual gamepad: %s\n", SDL_GetError());
        REXLOG_WARN("touch controls: could not create the virtual gamepad: {}", SDL_GetError());
        return;
    }
    s.pad = pad;
    // The SDK gives player 1 to a real controller over this virtual pad
    // (SDLInputDriver::RebalanceVirtualLocked), so connecting a controller
    // takes over from the touch controls. DT_IOS_TOUCH=2 keeps the touch
    // controls on top of a controller, so then this pad keeps player 1.
    if (forced()) {
        SDL_SetBooleanProperty(SDL_GetJoystickProperties(pad), "rex.input.virtual_keeps_player_one",
                               true);
    }
    publish(0, 0, false, false);   // triggers start released (axis minimum)
    {
        std::lock_guard<std::mutex> lock(shared.mutex);
        int count = 0;
        if (SDL_JoystickID* ids = SDL_GetGamepads(&count)) {
            for (int i = 0; i < count; ++i) {
                if (!SDL_IsJoystickVirtual(ids[i])) ++shared.controllers;
            }
            SDL_free(ids);
        }
    }
    SDL_AddEventWatch(OnEvent, nullptr);
    tlog("[touch] ready (DT_IOS_TOUCH=%d)\n", mode_env());
    REXLOG_WARN("touch controls: ready (shown while no game controller is connected)");
}

void SetSettingsAction(std::function<void()> action) { g_settings_action = std::move(action); }

std::unique_ptr<rex::ui::ImGuiDialog> CreateOverlay(rex::ui::ImGuiDrawer* drawer) {
    return std::make_unique<TouchOverlay>(drawer);
}

}  // namespace dt_touch
