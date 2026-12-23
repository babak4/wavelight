#!/bin/sh
# Measures live playback in the release app: 1920x1080 pixels of picture for 5 minutes, volume 0.
#
#     scripts/measure-live.sh <folder for temporary files> [seconds]
#
# A Wavelight window opens and plays a generated song. Leave it in front, with the Mac unlocked, until it closes.
# The app's own remembered settings are put back afterwards.
set -eu

folder=$(cd "$1" && pwd)
seconds=${2:-300}
root=$(cd "$(dirname "$0")/.." && pwd)
app="$root/build/Build/Products/Release/Wavelight.app/Contents/MacOS/Wavelight"
domain=local.wavelight.app

if pgrep -x Wavelight >/dev/null; then
    echo "Quit Wavelight first." >&2
    exit 1
fi
make -C "$root" build
clang -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 -Wall -Werror \
    -framework AppKit -framework AVFoundation -framework QuartzCore -framework Metal \
    -o "$folder/frame-times.dylib" "$root/scripts/measure-live/frame-times.m"
# Long enough for the run, whatever is asked for up to 6 minutes.
WAVELIGHT_LIVE_SONG="$folder/live-song.wav" swift test --package-path "$root/WaveKit" -c release \
    -Xswiftc -enable-testing --filter writesASongForLivePlayback

had_settings=no
if defaults export $domain "$folder/settings.plist" >/dev/null 2>&1 && defaults read $domain >/dev/null 2>&1; then
    had_settings=yes
fi
restore() {
    defaults delete $domain >/dev/null 2>&1 || true
    if [ $had_settings = yes ]; then defaults import $domain "$folder/settings.plist"; fi
    rm -f "$folder/live-song.wav" "$folder/frame-times.dylib" "$folder/settings.plist"
}
trap restore EXIT

rm -f "$folder/live.txt"
DYLD_INSERT_LIBRARIES="$folder/frame-times.dylib" \
    WAVELIGHT_MEASURE_SONG="$folder/live-song.wav" \
    WAVELIGHT_MEASURE_SECONDS="$seconds" \
    WAVELIGHT_MEASURE_OUT="$folder/live.txt" \
    "$app" -volume '<real>0</real>'
cat "$folder/live.txt"
echo
