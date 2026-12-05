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

// Stereoscopic 3D (dt_vision_stereo.swift). A window shows one flat image, so
// the stereo picture is a RealityKit plane laid over the game's window whose
// material gives each eye its half of a side-by-side frame.
//
// Render thread: show `mtl_texture` (an id<MTLTexture>, BGRA8 sRGB, `width` x
// `height`, left eye in the left half) as stereo over the window. The GPU must
// have finished writing it; it is copied before this returns.
void PresentStereo(void* mtl_texture, unsigned width, unsigned height);

// Render thread: hide the stereo layer, uncovering the flat picture.
void HideStereo();

// Any thread, once: ask the player, in a system alert over the game's window
// (shown as soon as the window is on screen), whether to play in 3D or 2D.
void AskStereo();

// Any thread: the answer -- 1 for 3D, 0 for 2D, -1 while the alert is open
// (or AskStereo has not been called).
int StereoChoice();

}  // namespace dt_vision
