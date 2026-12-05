#!/bin/bash
# Hi-res screenshot of the title screen without PRESS START BUTTON, and the app
# icons made from it. macOS only: runs the Mac build headless.
#
#   scripts/capture_title.sh
#
# 1. Runs the game with no window, drawing every frame at SCALE x 1280x720
#    (DT_CAPTURE_SCALE, see dt_plume.cpp), and saves COUNT frames of the
#    title screen, one every EVERY frames from frame FROM. The prompt blinks,
#    so some of them are without it.
# 2. scripts/title_icon.swift picks the frame without the prompt and draws
#    the icons from it.
# 3. Writes:
#      out/title/title.png   the screenshot (5120 x 2880 at the default SCALE)
#      src/icon/icon.png, icon_mac.png, icon_back.png, icon_front.png
#                            the icons the iOS / visionOS / Mac builds use
#      src/daytona.ico       the Windows icon, 256 x 256
#
# Settings (environment):
#   APP    the Mac app to run   (default out/Daytona.app, from mac-build/build_app.sh)
#   SCALE  1..8                 (default 4)
#   FROM / EVERY / COUNT        (default 1000 / 20 / 16: the title screen is up
#                               by frame ~800 and stays until the demo starts)
#   ICONS  0 = the screenshot only, no icons written into src/
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP:-$ROOT/out/Daytona.app}"
SCALE="${SCALE:-4}"
FROM="${FROM:-1000}"
EVERY="${EVERY:-20}"
COUNT="${COUNT:-16}"
ICONS="${ICONS:-1}"
EXE="$APP/Contents/MacOS/daytona"
[ -x "$EXE" ] || { echo "ERROR: no Mac build at $APP -- run mac-build/build_app.sh, or set APP" >&2; exit 1; }
grep -q DT_CAPTURE_SCALE "$EXE" \
  || { echo "ERROR: $EXE predates DT_CAPTURE_SCALE -- rebuild it" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/frames" "$WORK/out"

# Long enough to reach the last frame wanted at the game's 60 fps, with room
# for the boot and for the slower readback of a big frame.
SECONDS_NEEDED=$(( (FROM + EVERY * COUNT) / 60 + 20 ))
echo "[1/3] capturing $COUNT frames at ${SCALE}x, from frame $FROM (about ${SECONDS_NEEDED}s, no window)"
DT_PLUME_WINDOW=0 DT_QUIT_AFTER="$SECONDS_NEEDED" DT_CAPTURE_SCALE="$SCALE" \
  DT_CAPTURE_DIR="$WORK/frames" DT_CAPTURE_FROM="$FROM" DT_CAPTURE_EVERY="$EVERY" \
  DT_CAPTURE_COUNT="$COUNT" "$EXE" > "$WORK/run.log" 2>&1 || true
n=$(ls "$WORK/frames" | wc -l | tr -d ' ')
[ "$n" -gt 0 ] || { echo "ERROR: no frames captured; the run's output:" >&2; tail -20 "$WORK/run.log" >&2; exit 1; }
echo "  $n frames"

echo "[2/3] choosing the frame and drawing the icons"
xcrun swiftc -O "$ROOT/scripts/title_icon.swift" -o "$WORK/title_icon"
"$WORK/title_icon" "$WORK/frames" "$WORK/out"

echo "[3/3] writing"
mkdir -p "$ROOT/out/title"
cp "$WORK/out/title.png" "$ROOT/out/title/title.png"
echo "  out/title/title.png"
if [ "$ICONS" = 1 ]; then
  mkdir -p "$ROOT/src/icon"
  for f in icon icon_mac icon_back icon_front; do
    cp "$WORK/out/$f.png" "$ROOT/src/icon/$f.png"
    echo "  src/icon/$f.png"
  done
  sips -z 256 256 "$WORK/out/icon.png" --out "$WORK/icon256.png" >/dev/null
  sips -s format ico "$WORK/icon256.png" --out "$ROOT/src/daytona.ico" >/dev/null
  echo "  src/daytona.ico"
fi
