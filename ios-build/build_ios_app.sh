#!/usr/bin/env bash
# Assemble Daytona.app for iOS / iPadOS or visionOS from an ios-*-arm64-release
# or visionos-*-arm64-release build.
#
#   ios-build/build_ios_app.sh sim            # iOS Simulator     (out/ios-sim/Daytona.app)
#   ios-build/build_ios_app.sh device         # iPhone / iPad     (out/ios-device/Daytona.app)
#   ios-build/build_ios_app.sh vision-sim     # visionOS Simulator (out/ios-vision-sim/Daytona.app)
#   ios-build/build_ios_app.sh vision-device  # Apple Vision Pro  (out/ios-vision-device/Daytona.app)
#
# Environment overrides:
#   MOLTENVK_IOS   folder holding <platform>/MoltenVK.framework for iphoneos,
#                  iphonesimulator, xros and xrsimulator
#                  (default: ../deps/moltenvk-ios beside this repository)
#   ASSETS_SRC     extracted game folder to bundle (default: extracted/)
#   SKIP_ASSETS=1  leave the game out; the player copies it into the app's
#                  Documents/game folder with the Files app or Finder instead
#   SIGN_IDENTITY  device builds: codesign identity (default: first "Apple Development")
#   PROFILE        device builds: .mobileprovision to embed (needed to install)
#   BUNDLE_ID      default com.springah.daytona
#
# Layout: an iOS bundle is flat. The executable, librexruntime.dylib and the
# GPU plugin (librexgpu-plume.so -- the SDK loader dlopens that name next to
# the executable) sit at the root; MoltenVK goes in Frameworks/, where plume's
# volk fallback looks for it. The game is under assets/, like the Mac bundle.
set -euo pipefail

KIND="${1:-sim}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VISION=0
case "$KIND" in
  sim)    PRESET=ios-sim-arm64-release; PLATFORM=iphonesimulator; PLAT_NAME=iPhoneSimulator; SDK_PLAT=iossim-arm64 ;;
  device) PRESET=ios-arm64-release;     PLATFORM=iphoneos;        PLAT_NAME=iPhoneOS;        SDK_PLAT=ios-arm64 ;;
  vision-sim)    VISION=1; PRESET=visionos-sim-arm64-release; PLATFORM=xrsimulator; PLAT_NAME=XRSimulator; SDK_PLAT=xrossim-arm64 ;;
  vision-device) VISION=1; PRESET=visionos-arm64-release;     PLATFORM=xros;        PLAT_NAME=XROS;        SDK_PLAT=xros-arm64 ;;
  *) echo "usage: $0 sim|device|vision-sim|vision-device" >&2; exit 2 ;;
esac
SIM=0; case "$KIND" in *sim) SIM=1 ;; esac
BASE_PRESET=ios-base; [ "$VISION" = 1 ] && BASE_PRESET=visionos-base

BUILD="$ROOT/out/build/$PRESET"
SDK_OUT="$ROOT/thirdparty/rexglue-sdk/out"
MOLTENVK_IOS="${MOLTENVK_IOS:-$ROOT/../deps/moltenvk-ios}"
ASSETS_SRC="${ASSETS_SRC:-$ROOT/extracted}"
BUNDLE_ID="${BUNDLE_ID:-com.springah.daytona}"
VER="$(sed -n 's/^project(daytona VERSION \([0-9.]*\).*/\1/p' "$ROOT/CMakeLists.txt")"
MIN_OS="$(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print(next(c for c in p["configurePresets"] if c["name"]==sys.argv[2])["cacheVariables"]["CMAKE_OSX_DEPLOYMENT_TARGET"])' "$ROOT/CMakePresets.json" "$BASE_PRESET")"
OUT="$ROOT/out/ios-$KIND"
APP="$OUT/Daytona.app"

# First existing copy of a build product: the build dir, then the SDK's out dir.
find_product() {
  local name="$1" c
  # The SDK writes its libraries to out/<platform>/ (iossim-arm64, ios-arm64,
  # xrossim-arm64, xros-arm64).
  for c in "$BUILD/$name" "$SDK_OUT/$SDK_PLAT/$name"; do
    if [ -f "$c" ]; then echo "$c"; return 0; fi
  done
  echo "ERROR: $name not found under $BUILD or $SDK_OUT" >&2; return 1
}

echo "[1/7] fresh bundle ($KIND, $PLAT_NAME $MIN_OS+, v$VER)"
rm -rf "$APP"; mkdir -p "$APP/Frameworks"

echo "[2/7] executable, runtime, GPU plugin"
cp "$BUILD/daytona" "$APP/daytona"
cp "$(find_product librexruntime.dylib)" "$APP/"
cp "$(find_product librexgpu-plume.dylib)" "$APP/librexgpu-plume.so"
cp "$ROOT/daytona.ini" "$APP/daytona.ini"

echo "[3/7] MoltenVK ($PLATFORM)"
[ -d "$MOLTENVK_IOS/$PLATFORM/MoltenVK.framework" ] || {
  echo "  ERROR: no $MOLTENVK_IOS/$PLATFORM/MoltenVK.framework (see ios-build/README.md, MoltenVK)" >&2; exit 1; }
ditto "$MOLTENVK_IOS/$PLATFORM/MoltenVK.framework" "$APP/Frameworks/MoltenVK.framework"

echo "[4/7] game data"
if [ "${SKIP_ASSETS:-0}" = "1" ]; then
  echo "  skipped: copy the extracted game into the app's Documents/game folder"
else
  [ -f "$ASSETS_SRC/default.xex" ] || { echo "  ERROR: no default.xex in $ASSETS_SRC" >&2; exit 1; }
  ditto "$ASSETS_SRC" "$APP/assets"
fi

echo "[5/7] icon"
# src/icon/ holds the icons scripts/capture_title.sh makes from the title
# screen; without them, the small src/daytona.ico.
ICONS="$ROOT/src/icon"
WORK="$(mktemp -d)"
if [ "$VISION" = 1 ]; then
  # visionOS icons are layered image stacks compiled into Assets.car: the
  # bands as the back layer, the logo as the front one, which floats above it.
  STACK="$WORK/Assets.xcassets/AppIcon.solidimagestack"
  if [ -f "$ICONS/icon_back.png" ] && [ -f "$ICONS/icon_front.png" ]; then
    python3 -I "$ROOT/ios-build/make_vision_icon.py" "$WORK/Assets.xcassets" "$ICONS/icon_front.png"
    cp "$ICONS/icon_back.png" "$STACK/Back.solidimagestacklayer/Content.imageset/back.png"
  elif sips -s format png "$ROOT/src/daytona.ico" --out "$WORK/base.png" >/dev/null 2>&1; then
    python3 -I "$ROOT/ios-build/make_vision_icon.py" "$WORK/Assets.xcassets"
    sips -z 1024 1024 "$WORK/base.png" \
      --out "$STACK/Back.solidimagestacklayer/Content.imageset/back.png" >/dev/null
  fi
  if [ -d "$STACK" ]; then
    xcrun actool "$WORK/Assets.xcassets" --compile "$APP" --platform "$PLATFORM" \
      --minimum-deployment-target "$MIN_OS" --target-device vision --app-icon AppIcon \
      --output-partial-info-plist "$WORK/icon.plist" >/dev/null
  fi
elif [ -f "$ICONS/icon.png" ] && cp "$ICONS/icon.png" "$WORK/base.png" \
     || sips -s format png "$ROOT/src/daytona.ico" --out "$WORK/base.png" >/dev/null 2>&1; then
  sips -z 120 120 "$WORK/base.png" --out "$APP/AppIcon60x60@2x.png" >/dev/null
  sips -z 180 180 "$WORK/base.png" --out "$APP/AppIcon60x60@3x.png" >/dev/null
  sips -z 152 152 "$WORK/base.png" --out "$APP/AppIcon76x76@2x~ipad.png" >/dev/null
  sips -z 167 167 "$WORK/base.png" --out "$APP/AppIcon83.5x83.5@2x~ipad.png" >/dev/null
fi
rm -rf "$WORK"
# visionOS: the stereo picture's RealityKit material (src/dt_vision_stereo.swift
# loads it from the bundle's root).
[ "$VISION" = 1 ] && cp "$ROOT/ios-build/StereoMaterial.usda" "$APP/StereoMaterial.usda"

echo "[6/7] Info.plist"
if [ "$VISION" = 1 ]; then
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>Daytona USA</string>
    <key>CFBundleDisplayName</key>           <string>Daytona USA</string>
    <key>CFBundleIdentifier</key>            <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>            <string>daytona</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleShortVersionString</key>    <string>${VER}</string>
    <key>CFBundleVersion</key>               <string>${VER}</string>
    <key>CFBundleSupportedPlatforms</key>    <array><string>${PLAT_NAME}</string></array>
    <key>MinimumOSVersion</key>              <string>${MIN_OS}</string>
    <key>UIDeviceFamily</key>                <array><integer>7</integer></array>
    <key>UIRequiredDeviceCapabilities</key>  <array><string>arm64</string><string>metal</string></array>
    <key>CFBundleIcons</key>
    <dict><key>CFBundlePrimaryIcon</key><string>AppIcon</string></dict>
    <key>UILaunchScreen</key>                <dict/>
    <!-- One ordinary window (SDL's UIKit scene, 1280 x 720 points, kept 16:9
         by src/dt_vision.mm); no immersive space. -->
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key> <false/>
        <key>UIApplicationPreferredDefaultSceneSessionRole</key> <string>UIWindowSceneSessionRoleApplication</string>
    </dict>
    <!-- Documents/ (saves, daytona.ini, logs, and optionally game/) shows in the Files app. -->
    <key>UIFileSharingEnabled</key>          <true/>
    <key>LSSupportsOpeningDocumentsInPlace</key> <true/>
    <!-- Played with a game controller: its input goes to the game, not to pinches. -->
    <key>GCSupportsControllerUserInteraction</key> <true/>
    <key>GCSupportedGameControllers</key>
    <array><dict><key>ProfileName</key><string>ExtendedGamepad</string></dict></array>
    <key>GCSupportsGameMode</key>            <true/>
    <key>LSApplicationCategoryType</key>     <string>public.app-category.racing-games</string>
</dict>
</plist>
PLIST
else
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>Daytona USA</string>
    <key>CFBundleDisplayName</key>           <string>Daytona USA</string>
    <key>CFBundleIdentifier</key>            <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>            <string>daytona</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleShortVersionString</key>    <string>${VER}</string>
    <key>CFBundleVersion</key>               <string>${VER}</string>
    <key>CFBundleSupportedPlatforms</key>    <array><string>${PLAT_NAME}</string></array>
    <key>MinimumOSVersion</key>              <string>${MIN_OS}</string>
    <key>UIDeviceFamily</key>                <array><integer>1</integer><integer>2</integer></array>
    <key>UIRequiredDeviceCapabilities</key>  <array><string>arm64</string><string>metal</string></array>
    <key>CFBundleIcons</key>
    <dict><key>CFBundlePrimaryIcon</key><dict>
        <key>CFBundleIconFiles</key><array><string>AppIcon60x60</string></array>
    </dict></dict>
    <key>CFBundleIcons~ipad</key>
    <dict><key>CFBundlePrimaryIcon</key><dict>
        <key>CFBundleIconFiles</key><array><string>AppIcon60x60</string><string>AppIcon76x76</string><string>AppIcon83.5x83.5</string></array>
    </dict></dict>
    <key>UILaunchScreen</key>                <dict/>
    <key>UIRequiresFullScreen</key>          <true/>
    <key>UIStatusBarHidden</key>             <true/>
    <key>UIViewControllerBasedStatusBarAppearance</key> <false/>
    <key>UISupportedInterfaceOrientations</key>
    <array><string>UIInterfaceOrientationLandscapeRight</string><string>UIInterfaceOrientationLandscapeLeft</string></array>
    <key>UISupportedInterfaceOrientations~ipad</key>
    <array><string>UIInterfaceOrientationLandscapeRight</string><string>UIInterfaceOrientationLandscapeLeft</string></array>
    <!-- Documents/ (saves, daytona.ini, logs, and optionally game/) shows in the Files app. -->
    <key>UIFileSharingEnabled</key>          <true/>
    <key>LSSupportsOpeningDocumentsInPlace</key> <true/>
    <key>GCSupportsControllerUserInteraction</key> <true/>
    <key>GCSupportedGameControllers</key>
    <array><dict><key>ProfileName</key><string>ExtendedGamepad</string></dict></array>
    <key>LSApplicationCategoryType</key>     <string>public.app-category.racing-games</string>
</dict>
</plist>
PLIST
fi
plutil -lint "$APP/Info.plist" >/dev/null

echo "[7/7] code signature"
ENT="$ROOT/ios-build/daytona.entitlements"
if [ "$SIM" = 1 ]; then
  codesign --force --sign - "$APP/Frameworks/MoltenVK.framework"
  codesign --force --sign - "$APP/librexruntime.dylib" "$APP/librexgpu-plume.so"
  codesign --force --sign - "$APP"   # the Simulator runs on the Mac kernel: no VA limit to lift
else
  IDENT="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
  [ -n "$IDENT" ] || { echo "  ERROR: no Apple Development identity; set SIGN_IDENTITY" >&2; exit 1; }
  if [ -n "${PROFILE:-}" ]; then
    cp "$PROFILE" "$APP/embedded.mobileprovision"
    # A device signature carries the profile's own entitlements (application
    # identifier, team, get-task-allow, and the two kernel ones this app needs);
    # the keychain wildcard is the profile's allowance, not an entitlement.
    WORK_ENT="$(mktemp -d)"
    security cms -D -i "$PROFILE" > "$WORK_ENT/profile.plist"
    plutil -extract Entitlements xml1 -o "$WORK_ENT/ent.plist" "$WORK_ENT/profile.plist"
    plutil -remove keychain-access-groups "$WORK_ENT/ent.plist" 2>/dev/null || true
    for k in com.apple.developer.kernel.extended-virtual-addressing com.apple.developer.kernel.increased-memory-limit; do
      grep -q "<key>$k</key>" "$WORK_ENT/ent.plist" \
        || echo "  WARNING: the profile does not grant $k -- the guest memory may not fit"
    done
    app_id="$(plutil -extract application-identifier raw "$WORK_ENT/ent.plist")"
    [ "${app_id#*.}" = "$BUNDLE_ID" ] \
      || { echo "  ERROR: profile is for $app_id, BUNDLE_ID is $BUNDLE_ID" >&2; exit 1; }
    ENT="$WORK_ENT/ent.plist"
  else
    echo "  WARNING: no PROFILE given -- the app will not install on a device without one"
  fi
  codesign --force --sign "$IDENT" "$APP/Frameworks/MoltenVK.framework"
  codesign --force --sign "$IDENT" "$APP/librexruntime.dylib" "$APP/librexgpu-plume.so"
  codesign --force --sign "$IDENT" --entitlements "$ENT" "$APP"
fi
codesign --verify --deep --strict "$APP"

echo ""
echo "DONE -> $APP"
du -sh "$APP"
