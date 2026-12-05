// Apple Vision Pro window and controller claim. See dt_vision.h.
#include "dt_vision.h"

#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

#include <atomic>
#include <cstdio>

// dt_vision_stereo.swift
extern "C" void dt_vision_stereo_attach(void* window);
extern "C" void dt_vision_stereo_present(void* texture, uint32_t width, uint32_t height);
extern "C" void dt_vision_stereo_hide();
extern "C" void dt_vision_stereo_ask();
extern "C" int32_t dt_vision_stereo_choice();

namespace dt_vision {
namespace {

std::atomic<bool> g_active{true};
UIWindow* g_window = nil;  // the game window (main thread)

// The game's picture is 16:9; the window starts at SDL's 1280 x 720 points.
constexpr CGFloat kAspect = 16.0 / 9.0;
constexpr CGFloat kStartHeight = 720.0;
constexpr CGFloat kMinHeight = 360.0;
constexpr CGFloat kMaxHeight = 2160.0;

void Log(NSString* text) {
    // stderr reaches `xcrun devicectl ... --console` and `simctl launch --console`.
    std::fprintf(stderr, "[visionos] %s\n", text.UTF8String);
}

void RequestGeometry(UIWindowScene* scene) {
    UIWindowSceneGeometryPreferencesVision* prefs = [[UIWindowSceneGeometryPreferencesVision alloc]
        initWithSize:CGSizeMake(kStartHeight * kAspect, kStartHeight)];
    prefs.minimumSize = CGSizeMake(kMinHeight * kAspect, kMinHeight);
    prefs.maximumSize = CGSizeMake(kMaxHeight * kAspect, kMaxHeight);
    prefs.resizingRestrictions = UIWindowSceneResizingRestrictionsUniform;
    [scene requestGeometryUpdateWithPreferences:prefs
                                   errorHandler:^(NSError* error) {
                                       Log([NSString stringWithFormat:@"window geometry refused: %@",
                                                                      error.localizedDescription]);
                                   }];
}

// One gamepad claim, on the window. SDL adds its own to the window when a
// controller opens and to its view at creation; they are replaced by one fresh
// interaction, so the claim is registered anew with the system.
void ClaimController() {
    if (g_window == nil) return;
    NSMutableArray<UIView*>* views = [NSMutableArray arrayWithObject:g_window];
    if (UIView* root = g_window.rootViewController.view) [views addObject:root];
    for (UIView* view in views) {
        for (id<UIInteraction> entry in [view.interactions copy]) {
            if ([entry isKindOfClass:[GCEventInteraction class]] &&
                (((GCEventInteraction*)entry).handledEventTypes & GCUIEventTypeGamepad)) {
                [view removeInteraction:entry];
            }
        }
    }
    GCEventInteraction* claim = [[GCEventInteraction alloc] init];
    claim.handledEventTypes = GCUIEventTypeGamepad;
    [g_window addInteraction:claim];
}

void SetActive(bool active) {
    if (g_active.exchange(active) != active) {
        Log(active ? @"window active: controller claimed"
                   : @"window not active: controller reads released");
    }
    if (active) ClaimController();
}

}  // namespace

void ConfigureWindow(void* ui_window) {
    if (g_window != nil || ui_window == nullptr) return;
    g_window = (__bridge UIWindow*)ui_window;
    dt_vision_stereo_attach((__bridge void*)g_window);
    UIWindowScene* scene = g_window.windowScene;
    if (scene == nil) {
        Log(@"the game window has no scene: free resizing, controller always read");
        return;
    }
    RequestGeometry(scene);

    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    NSOperationQueue* main = NSOperationQueue.mainQueue;
    [center addObserverForName:UISceneDidActivateNotification
                        object:scene
                         queue:main
                    usingBlock:^(NSNotification*) { SetActive(true); }];
    for (NSNotificationName name in @[ UISceneWillDeactivateNotification,
                                       UISceneDidEnterBackgroundNotification ]) {
        [center addObserverForName:name
                            object:scene
                             queue:main
                        usingBlock:^(NSNotification*) { SetActive(false); }];
    }
    SetActive(scene.activationState == UISceneActivationStateForegroundActive);
}

bool SceneActive() { return g_active.load(std::memory_order_relaxed); }

void PresentStereo(void* mtl_texture, unsigned width, unsigned height) {
    dt_vision_stereo_present(mtl_texture, width, height);
}

void HideStereo() { dt_vision_stereo_hide(); }

void AskStereo() { dt_vision_stereo_ask(); }

int StereoChoice() { return dt_vision_stereo_choice(); }

}  // namespace dt_vision
