// Touch play's haptics (iPhone; iPads have no Taptic Engine, so nothing there):
// the game's rumble as one looping continuous Core Haptics event whose
// intensity / sharpness follow the pad's two motors, and a light tick when a
// touch control is pressed. From the OutRun 2006 port (touch_haptics.mm).
// Built with ARC (CMakeLists.txt).
#include "dt_touch_controls.h"

#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <mutex>

namespace dt_touch {
namespace {
// The game's rumble arrives on SDL's joystick thread, the ticks on the render
// thread: one lock around the engine.
std::recursive_mutex g_mutex;   // the engine may call its handlers from inside a call
CHHapticEngine* engine = nil;
id<CHHapticAdvancedPatternPlayer> rumble = nil;
CHHapticPattern* tick_pattern = nil;
bool supported = false, checked = false, running = false, playing = false;
float sent_intensity = -1.0f, sent_sharpness = -2.0f;

void drop() {
    rumble = nil;
    running = false;
    playing = false;
    sent_intensity = -1.0f;
    sent_sharpness = -2.0f;
}

bool ready() {
    if (!checked) {
        checked = true;
        supported = CHHapticEngine.capabilitiesForHardware.supportsHaptics;
        tlog("[touch] haptics %s\n", supported ? "supported" : "not supported (no Taptic Engine)");
    }
    if (!supported) return false;
    NSError* error = nil;
    if (!engine) {
        engine = [[CHHapticEngine alloc] initAndReturnError:&error];
        if (!engine) {
            tlog("[touch] haptic engine: %s\n", error.localizedDescription.UTF8String);
            supported = false;
            return false;
        }
        engine.playsHapticsOnly = YES;
        engine.autoShutdownEnabled = NO;
        // The system stops the engine in the background and may reset it: start again on the next use.
        engine.stoppedHandler = ^(CHHapticEngineStoppedReason r) {
          tlog("[touch] haptic engine stopped (reason %ld)\n", (long)r);
          std::lock_guard<std::recursive_mutex> lock(g_mutex);
          drop();
        };
        engine.resetHandler = ^{
          tlog("[touch] haptic engine reset\n");
          std::lock_guard<std::recursive_mutex> lock(g_mutex);
          drop();
        };
        CHHapticEvent* e = [[CHHapticEvent alloc]
            initWithEventType:CHHapticEventTypeHapticTransient
                   parameters:@[
                       [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:0.45f],
                       [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:0.6f]
                   ]
                 relativeTime:0];
        tick_pattern = [[CHHapticPattern alloc] initWithEvents:@[ e ] parameters:@[] error:&error];
    }
    if (!running) {
        const auto t0 = std::chrono::steady_clock::now();
        const bool ok = [engine startAndReturnError:&error];
        const double ms =
            std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        tlog("[touch] haptic engine start %s in %.1f ms\n", ok ? "ok" : "failed", ms);
        if (!ok) return false;
        running = true;
    }
    if (!rumble) {
        CHHapticEvent* e = [[CHHapticEvent alloc]
            initWithEventType:CHHapticEventTypeHapticContinuous
                   parameters:@[
                       [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:1.0f],
                       [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:0.5f]
                   ]
                 relativeTime:0
                     duration:1.0];
        CHHapticPattern* p = [[CHHapticPattern alloc] initWithEvents:@[ e ] parameters:@[] error:&error];
        rumble = p ? [engine createAdvancedPlayerWithPattern:p error:&error] : nil;
        if (!rumble) return false;
        rumble.loopEnabled = YES;
        rumble.loopEnd = 1.0;
    }
    return true;
}
}  // namespace

void HapticsRumble(float heavy, float light) {
    std::lock_guard<std::recursive_mutex> lock(g_mutex);
    heavy = std::clamp(heavy, 0.0f, 1.0f);
    light = std::clamp(light, 0.0f, 1.0f);
    const float intensity = std::max(heavy, light);
    if (intensity < 0.02f) {
        if (playing && rumble) {
            [rumble stopAtTime:CHHapticTimeImmediate error:nil];
            playing = false;
        }
        return;
    }
    if (!ready()) return;
    // Heavy motor (impacts): dull; light motor (road): crisper.
    const float sharpness = heavy >= light ? -0.3f : 0.1f;
    NSError* error = nil;
    if (std::fabs(intensity - sent_intensity) > 0.01f || sharpness != sent_sharpness || !playing) {
        [rumble sendParameters:@[
            [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:intensity relativeTime:0],
            [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticSharpnessControl value:sharpness relativeTime:0]
        ]
                        atTime:CHHapticTimeImmediate
                         error:&error];
        sent_intensity = intensity;
        sent_sharpness = sharpness;
    }
    if (!playing) {
        if ([rumble startAtTime:CHHapticTimeImmediate error:&error]) {
            playing = true;
        } else {
            drop();
        }
    }
}

void HapticsTick() {
    std::lock_guard<std::recursive_mutex> lock(g_mutex);
    if (!ready() || !tick_pattern) return;
    NSError* error = nil;
    id<CHHapticPatternPlayer> p = [engine createPlayerWithPattern:tick_pattern error:&error];
    [p startAtTime:CHHapticTimeImmediate error:&error];
}

}  // namespace dt_touch
