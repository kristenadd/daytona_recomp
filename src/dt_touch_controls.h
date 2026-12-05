// iPhone / iPad touch controls (port-only). Shown while no game controller is
// connected. Modelled on the OutRun 2006 port's touch controls, with the Xbox
// layout in place of the PlayStation one.
//
// The touches drive an SDL *virtual gamepad*, so the SDK's ordinary SDL
// gamepad driver -- and the game -- see an ordinary Xbox 360 pad:
//  - race (a race the player is driving: the renderer sees the race HUD drawn;
//    the attract race -- blinking PRESS START BUTTON, no HUD -- keeps the menu
//    controls, and so does the pause menu):
//    steering arrows (left), brake and gas pedals (right; both at once for a
//    drift), gear down / up above the brake (LB / RB), change view (steps
//    through the four D-pad cameras) and START (pause).
//    Opaque for the first seconds of a race, then fading to translucent;
//  - everywhere else (menus, results): a joystick (left) works as the D-pad
//    (held: repeats), the face buttons sit in a diamond (right: Y top, B right,
//    X left, A bottom) with a small START above it; elsewhere on the screen a
//    swipe is a D-pad press and a tap is A.
// Played by touch, an iPhone's Taptic Engine takes the game's rumble and ticks
// when a control is pressed (dt_touch_haptics.mm).
//
// Game controllers (Xbox, PlayStation, Switch Pro, MFi -- SDL's GameController
// backend) work alongside: a real controller takes player 1 from this virtual
// pad (SDLInputDriver::RebalanceVirtualLocked) and hides the touch controls;
// disconnecting it brings them back.
//
// DT_IOS_TOUCH=0 turns them off; DT_IOS_TOUCH=2 shows them even with a
// controller, and keeps player 1 on the touch pad (testing: the Simulator
// always has a controller, forwarded from the Mac).
// Touch diagnostics go to Library/Caches/touch.log in the app's container.
#pragma once

#include <functional>
#include <memory>

namespace rex::ui {
class ImGuiDialog;
class ImGuiDrawer;
}  // namespace rex::ui

namespace dt_touch {

// Attach the virtual gamepad and start listening for touches. Call once, after
// SDL is up (OnPostSetup).
void Init();

// The overlay that runs the controls and draws them, once per present. Create
// it on the render thread (the overlay pre-draw hook); destroy it before the
// drawer.
std::unique_ptr<rex::ui::ImGuiDialog> CreateOverlay(rex::ui::ImGuiDrawer* drawer);

// Show a gear in the menu controls (top left) that calls `action` when tapped:
// the settings screen. Render thread. Call before the overlay is created.
void SetSettingsAction(std::function<void()> action);

// Haptics (dt_touch_haptics.mm; iPhone only, iPads have no Taptic Engine): the
// pad's two rumble motors 0..1, and a light tick for a pressed touch control.
void HapticsRumble(float heavy, float light);
void HapticsTick();

// Touch diagnostics line (printf format, ends with \n): always to
// Library/Caches/touch.log, and stderr under DT_TOUCH_TRACE.
void tlog(const char* fmt, ...) __attribute__((format(printf, 1, 2)));

}  // namespace dt_touch
