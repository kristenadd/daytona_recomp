// Apple Vision Pro (visionOS): the game in one ordinary window, played with a
// game controller. SDL3's UIKit backend makes the window (a 1280 x 720 point
// scene) and plume presents into its CAMetalLayer through MoltenVK, as on
// iOS; this file adds what visionOS needs on top:
//
//  - The window keeps 16:9 while the player resizes it from its corners
//    (UIWindowSceneGeometryPreferencesVision, uniform resizing). The swapchain
//    follows the new size like a resized Mac window.
//  - The controller drives the game only while its window is the active scene.
//    visionOS sends a controller's presses to the window the player looks at;
//    while that is another window (or system UI) the values the game would read
//    stay frozen, a held throttle included. Meanwhile the game reads an untouched
//    controller, as the SDK does for a window behind an open dialog.
//  - Back in the window, the controller is claimed for it again: a fresh
//    GCEventInteraction, so visionOS hands its input to the Game Controller
//    framework (SDL's MFi driver) instead of turning presses into pinches. The
//    OutRun 2006 port found the claim could stay with whatever had input meanwhile.
#pragma once

namespace dt_vision {

// Main thread, once the SDL window exists: `ui_window` is its UIWindow*.
// Sets the 16:9 resizing and starts following the scene's activation.
// Later calls do nothing.
void ConfigureWindow(void* ui_window);

// Any thread: the game window is the active scene (it receives the
// controller's input). True until ConfigureWindow has run.
bool SceneActive();

}  // namespace dt_vision
