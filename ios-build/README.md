# Daytona USA — iPhone / iPad

The same recompiled game and native renderer as the Mac build, on iOS 26+ and
iPadOS 26+ (arm64): Vulkan over MoltenVK, SDL3's UIKit backend, and on-screen
touch controls. Like every bundle of this port, it is for people who own the
game; you supply the XBLA package.

## What you need

- An Apple Silicon Mac with Xcode (iOS SDK) and the Mac build's tools
  (Homebrew LLVM, CMake, Ninja — see [PORTS.md](../PORTS.md)).
- **MoltenVK for iOS**, as `MoltenVK.framework` for `iphoneos` and
  `iphonesimulator`, in `../deps/moltenvk-ios/<platform>/` beside this
  repository (or point `MOLTENVK_IOS` at it). Homebrew's MoltenVK is macOS-only;
  build MoltenVK's `ios` and `iossim` targets from
  [KhronosGroup/MoltenVK](https://github.com/KhronosGroup/MoltenVK) (1.4.2 is the
  version tested), or take the frameworks from a Vulkan SDK.
- The game extracted into `extracted/` (`python3 scripts/extract_game.py`) and
  codegen run (`scripts/regen.sh`), exactly as for the Mac build.

## Build

```sh
cmake --preset ios-sim-arm64-release                  # Simulator
cmake --build out/build/ios-sim-arm64-release --target daytona rexgpu-plume
ios-build/build_ios_app.sh sim                        # -> out/ios-sim/Daytona.app

cmake --preset ios-arm64-release                      # iPhone / iPad
cmake --build out/build/ios-arm64-release --target daytona rexgpu-plume
PROFILE=~/path/to/Daytona.mobileprovision ios-build/build_ios_app.sh device
                                                      # -> out/ios-device/Daytona.app
```

Install on the Simulator with `xcrun simctl install booted out/ios-sim/Daytona.app`,
on a device with `xcrun devicectl device install app --device <id> out/ios-device/Daytona.app`.

The SDK writes its iOS libraries to `thirdparty/rexglue-sdk/out/iossim-arm64` /
`out/ios-arm64`, never the Mac's `out/mac-arm64`.

### Device signing

`build_ios_app.sh device` signs with your first "Apple Development" identity
(or `SIGN_IDENTITY`) and embeds `PROFILE`. The guest memory is one 4.5 GB
virtual reservation, more than an iOS app may map by default, so the app is
signed with [`daytona.entitlements`](daytona.entitlements):
`com.apple.developer.kernel.extended-virtual-addressing` and
`increased-memory-limit`. The provisioning profile has to grant both (enable
"Extended Virtual Address Space" and "Increased Memory Limit" for the App ID
in the developer portal). Set `BUNDLE_ID` to your own App ID.

## Game data and saves

The app bundle is read-only, so everything the game writes —
`daytona.ini`, `cache/`, `logs/`, saves — goes to the app's **Documents**
folder, which shows in the Files app (On My iPhone ▸ Daytona USA) and in
Finder when the device is connected. The game is read from `Documents/game/`
if you copy the extracted game there, otherwise from the `assets/` bundled
into the app (`build_ios_app.sh` bundles `extracted/`; `SKIP_ASSETS=1` leaves
it out for a smaller app).

## Touch controls

Shown while no game controller is connected (Xbox, PlayStation, Switch Pro and
MFi controllers work and hide them). Modelled on the OutRun 2006 port's touch
controls, with the Xbox layout:

- **In a race** — steering arrows (left), brake and gas pedals (right; both at
  once for a drift), gear down / up (LB / RB) above the brake, change view
  (steps through the four D-pad cameras, V.R.1–4) and pause (START). Opaque at
  the start of a race, then translucent. A race is detected from what the
  renderer draws: the race HUD is on screen and the attract loop's blinking
  PRESS START BUTTON is not.
- **Everywhere else** — attract mode, menus, Mission Select, the pause menu: a
  joystick works as the D-pad (held: repeats), the face buttons sit in a
  diamond (Y top, B right, X left, A bottom) with a small START above it; a
  swipe elsewhere is a D-pad press and a tap is A.

On an iPhone the Taptic Engine plays the game's rumble while you play by touch,
and ticks when a control is pressed.

- `DT_IOS_TOUCH=0` turns the controls off; `DT_IOS_TOUCH=2` shows them even with
  a controller connected. The Simulator always reports one (it forwards the
  Mac's), so test there with
  `SIMCTL_CHILD_DT_IOS_TOUCH=2 xcrun simctl launch booted com.springah.daytona`.
- Touch diagnostics are always written to `Library/Caches/touch.log` in the
  app's container; `DT_TOUCH_TRACE=1` adds them to stderr along with the
  textures each screen binds (how the race / attract markers were found).
- No screen edge defers the system gestures: the OutRun port found that iOS
  could otherwise hold every later touch and freeze the controls.

## Port notes

- DXT / BC textures are decoded to RGBA8 on upload: Metal on the Simulator and
  on most iPhones cannot sample BC1–3, and MoltenVK aborts creating one.
- The swapchain has three drawables on iOS (two elsewhere). Core Animation
  holds a presented drawable for about two refreshes, so with two the game
  waited an extra refresh per frame for one and ran at 30 fps, half speed, on
  an iPhone. The Simulator composites differently and never showed it.
- The SDK's GPU plugin loader still `dlopen`s `librexgpu-plume.so` beside the
  executable, which iOS allows for a signed library inside the bundle.
- **Picture quality** (the Graphics page, every platform): `render_scale`
  draws the game at 0.75x to 2x its 1280 x 720 and scales it to the window
  (above 1 is supersampling), and `msaa` (off / 2x / 4x) smooths polygon edges.
  Both apply at the next launch. On an iPhone or iPad, 2x and 4x MSAA or a
  scale above 1 cost GPU time; with 3D on Apple Vision Pro both eyes pay it.
  `DT_MSAA=<n>` overrides the setting for a run.
- **Settings** are a native screen (F4, Start+Select on a controller, or the
  gear at the top left of the touch controls' menu layout): the settings of
  the SDK's ImGui overlay, from the same list, shown with the system's own
  switches, menus and sliders (`src/dt_settings.h`, `src/dt_settings_ui.swift`;
  the Mac has it too). Changes apply at once and are saved to `daytona.ini`
  when it closes. `DT_OVERLAY_OPEN=1` opens it at launch and
  `DT_SETTINGS_PAGE=<category>` (`Audio`, `Daytona`, `Input/Keybinds/Controller`
  ...) picks the page, for screenshots.

## Apple Vision Pro

A native visionOS app (not the iPad app in compatibility mode), visionOS 26+.
The same build as iOS: SDL3's UIKit backend, Vulkan over MoltenVK, the
Documents folder for saves and `game/`. What differs:

- **One window, 16:9.** The game plays in an ordinary visionOS window
  (1280 × 720 points to start). Move it with its bar and resize it from its
  corners; it keeps 16:9 (uniform resizing, 640 × 360 to 3840 × 2160 points).
  The swapchain follows the window at twice its point size. No immersive space.
- **A game controller is the input** (Xbox, PlayStation, MFi). There are no
  touch controls. The controller drives the window you are looking at; while you
  look at another window or system UI the game reads an untouched controller
  (visionOS freezes the values it would read there, a held throttle included),
  and back in the window the controller is claimed for it again. Rumble goes
  through SDL to the controller's haptics.
- **Stereoscopic 3D.** At launch a system alert asks whether to play in 3D
  or 2D (pinch to answer); the picture stays flat until you do, and the answer
  sets `vision_3d`. `vision_3d_ask = false` skips the question and keeps
  `vision_3d` as saved. The race sits behind the window's
  surface, the sky and distant backdrop at infinity, and the HUD on the
  surface. The renderer draws every frame a second time for the right eye
  with its projection moved by depth (`src/dt_plume.cpp`, the notes above
  `g_cmd_r`), and a RealityKit plane over the window shows each eye its half
  of the pair (`src/dt_vision_stereo.swift`, `ios-build/StereoMaterial.usda`).
  Settings (the 3D page of the settings screen, F4 / Start+Select, or
  `daytona.ini`): `vision_3d` on/off,
  `vision_3d_depth` 0..100 (default 40), `vision_3d_convergence` (the view
  depth on the window's surface, default 3).
  `DT_STEREO=1` renders the right eye on any platform; with `DT_CAPTURE_DIR`
  each captured frame gets a `frame_N_right.bmp` beside it, for checking depth
  without a headset.
- See `src/dt_vision.h` for how; `DAYTONA_VISIONOS` marks the code.

### MoltenVK for visionOS

Homebrew's and the iOS MoltenVK frameworks do not load on visionOS. Build
MoltenVK's visionOS targets (1.4.2, as for iOS) and put them beside the iOS
ones, in `../deps/moltenvk-ios/xros/` and `xrsimulator/`.

MoltenVK sets no visionOS deployment target, so by default it requires the
SDK's visionOS version and will not load on an older headset. Build it, and its
dependencies, for 26.0 (the game's minimum). `make` does not pass the setting
on, so call `xcodebuild` directly, and add it to `fetchDependencies`'s
`xcodebuild` call:

```sh
git clone --depth 1 --branch v1.4.2 https://github.com/KhronosGroup/MoltenVK.git
cd MoltenVK
sed -i '' 's|^\t\t${XC_BUILD_VERBOSITY}\t*\\$|&\n\t\tXROS_DEPLOYMENT_TARGET=26.0 \\|' fetchDependencies
./fetchDependencies --visionos --visionossim
for d in "xrOS" "xrOS Simulator"; do
  xcodebuild build -project MoltenVKPackaging.xcodeproj -scheme "MoltenVK Package (visionOS only)" \
    -destination "generic/platform=$d" XROS_DEPLOYMENT_TARGET=26.0 -quiet
done
F=Package/Release/MoltenVK/dynamic/MoltenVK.xcframework
ditto $F/xros-arm64/MoltenVK.framework                  ../../moltenvk-ios/xros/MoltenVK.framework
ditto $F/xros-arm64_x86_64-simulator/MoltenVK.framework ../../moltenvk-ios/xrsimulator/MoltenVK.framework
vtool -show-build ../../moltenvk-ios/xros/MoltenVK.framework/MoltenVK   # minos 26.0
```

(The paths assume the clone is in `../deps/src/`.)

### Build

```sh
cmake --preset visionos-sim-arm64-release            # visionOS Simulator
cmake --build out/build/visionos-sim-arm64-release --target daytona rexgpu-plume
ios-build/build_ios_app.sh vision-sim                # -> out/ios-vision-sim/Daytona.app
xcrun simctl install <device> out/ios-vision-sim/Daytona.app

cmake --preset visionos-arm64-release                # Apple Vision Pro
cmake --build out/build/visionos-arm64-release --target daytona rexgpu-plume
BUNDLE_ID=<your app id> PROFILE=~/path/to/visionOS.mobileprovision \
  ios-build/build_ios_app.sh vision-device           # -> out/ios-vision-device/Daytona.app
```

The SDK writes its visionOS libraries to `thirdparty/rexglue-sdk/out/xrossim-arm64`
/ `out/xros-arm64`. Device signing is as for iOS: the profile should grant
extended virtual addressing and the increased memory limit. The icon is a
two-layer visionOS image stack: the title screen's rainbow stripes behind, its
logo in front (`src/icon/icon_back.png` / `icon_front.png`, put together by
`ios-build/make_vision_icon.py` and compiled by `actool`).

## App icon

`scripts/capture_title.sh` makes every platform's icon from the title screen.
It runs the Mac build (`out/Daytona.app`) with no window, drawing each frame at
4x (5120 x 2880, `DT_CAPTURE_SCALE`), saves a few seconds of the title screen,
and keeps a frame where PRESS START BUTTON has blinked off:

- `out/title/title.png`: that frame, full size
- `src/icon/icon.png`: iPhone / iPad (square; the system rounds it)
- `src/icon/icon_mac.png`: the Mac (`mac-build/build_app.sh` uses it)
- `src/icon/icon_back.png`, `icon_front.png`: the Apple Vision Pro layers
- `src/daytona.ico`: Windows

The icon is the title screen's rainbow stripe, top and bottom, with the logo
on white between them (the checkered bands are left out). To change the design, edit
`scripts/title_icon.swift` and run the script again; `ICONS=0` makes only the
screenshot.
